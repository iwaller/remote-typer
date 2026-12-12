import AppKit
import RemoteTyperCore
import SwiftUI

/// 设置面板：输入方式、远程中英文切换与自动校准、窗口透明度。从主窗口右上角弹出。
/// 用系统的分组表单（与「系统设置」相同的样式），校准等操作仍由本控制器处理。
final class SettingsViewController: NSViewController {
    private unowned let host: MainWindowController
    private let regionPicker = RegionPicker()
    private let model = SettingsModel()

    init(host: MainWindowController) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        model.onTypingOptionsChange = { [weak host] in host?.typingOptionsDidChange() }
        model.onOpacityChange = { [weak host] in host?.setOpacity($0) }
        model.onFloatingChange = { [weak host] in host?.applyUndockedWindowLevel() }
        let actions = SettingsActions(
            calibrate: { [weak self] in self?.calibrate() },
            calibrateManually: { [weak self] in self?.calibrate(manually: true) },
            choose: { [weak self] in self?.choose(currentIsEnglish: $0) },
            swap: { [weak self] in self?.swap() })
        let hosting = NSHostingView(rootView: SettingsView(model: model, actions: actions))
        hosting.sizingOptions = [.intrinsicContentSize]
        // 不按弹出框的安全区缩进，表单铺满
        hosting.safeAreaRegions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        // 弹出框在 macOS 26 是半透明玻璃，表单之外（上下边缘）会透出背后的内容；底板铺满整个弹出框
        let background = OpaqueBackground()
        background.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.topAnchor.constraint(equalTo: background.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            hosting.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: background.trailingAnchor),
        ])
        self.hosting = hosting
        view = background
        preferredContentSize = hosting.fittingSize
        refreshCalibration()
    }

    private var hosting: NSView?

    /// 「代码页」一行按需显示，高度会变；弹出框跟着内容调整大小。
    override func viewDidLayout() {
        super.viewDidLayout()
        guard let size = hosting?.fittingSize else { return }
        if size != preferredContentSize { preferredContentSize = size }
    }

    // MARK: - 校准

    /// 校准中找到图标、等使用者指认哪张是英文时的结果。
    private var pending: (found: AutoCalibration.Found, target: MainWindowController.CalibrationTarget)?
    private var calibrationTask: Task<Void, Never>?

    private func say(_ text: String) {
        model.calibrationStatus = text
    }

    /// 按当前目标和窗口大小显示已保存的校准结果。打开设置面板、换目标 App 时调用。
    func refreshCalibration() {
        guard calibrationTask == nil else { return }
        pending = nil
        model.choice = nil
        let saved = host.savedCalibration()
        model.englishThumbnail = saved?.english.image
        model.chineseThumbnail = saved?.chinese.image
        say(saved == nil ? SettingsModel.calibrationHint : SettingsModel.calibratedHint)
    }

    /// - Parameter manually: 先让使用者框出图标的大概位置，再在框里自动校准；否则在整个窗口里找。
    private func calibrate(manually: Bool = false) {
        guard calibrationTask == nil else { return }
        guard AXIsProcessTrusted() else {
            say(String(localized: "Accessibility permission is needed to press the switch key."))
            host.onNeedAccessibility?()
            return
        }
        guard host.captureWindow(report: say) != nil, let target = host.calibrationTarget() else { return }
        pending = nil
        model.choice = nil
        model.isCalibrating = true
        say(
            String(
                localized:
                    "Calibrating… The switch key is pressed twice, and the remote ends up as it was. Press Esc to cancel."
            ))
        calibrationTask = Task {
            defer {
                calibrationTask = nil
                model.isCalibrating = false
            }
            if manually {
                say(String(localized: "Drag a box around the 中/英 indicator; a rough box is fine."))
                guard let area = await pickArea(target) else {
                    say(String(localized: "Calibration canceled."))
                    return
                }
                say(
                    String(
                        localized:
                            "Calibrating… The switch key is pressed twice, and the remote ends up as it was. Press Esc to cancel."
                    ))
                await run(target, area: area, usesWholeArea: true)
            } else {
                await run(target, area: CGRect(origin: .zero, size: target.windowSize), usesWholeArea: false)
            }
        }
    }

    private func run(_ target: MainWindowController.CalibrationTarget, area: CGRect, usesWholeArea: Bool) async {
        guard await host.typerActivateTarget() else {
            say(String(localized: "Couldn't bring the target app to the front."))
            return
        }
        try? await Task.sleep(for: .milliseconds(300))
        do {
            let found = try await AutoCalibration.run(
                windowID: target.windowID, area: area, usesWholeArea: usesWholeArea, toggleKey: Preferences.toggleKey,
                settle: .milliseconds(Preferences.settleMilliseconds),
                isTargetFrontmost: { [host] in host.typerIsTargetFrontmost() })
            NSApp.activate()
            let isEnglish = await Task.detached {
                IndicatorReader.isEnglish(current: found.current, other: found.other)
            }.value
            if let isEnglish {
                finish(found, target: target, currentIsEnglish: isEnglish, recognized: true)
            } else {
                pending = (found, target)
                model.choice = (found.current.image, found.other.image)
                say(String(localized: "Found the indicator. Click the one that shows English."))
            }
        } catch AutoCalibration.Failure.notFound where !usesWholeArea {
            say(
                String(
                    localized: "Couldn't find the indicator. Drag a box around the 中/英 indicator; a rough box is fine.")
            )
            guard let area = await pickArea(target) else {
                say(String(localized: "Calibration canceled."))
                return
            }
            say(
                String(
                    localized:
                        "Calibrating… The switch key is pressed twice, and the remote ends up as it was. Press Esc to cancel."
                ))
            await run(target, area: area, usesWholeArea: true)
        } catch {
            NSApp.activate()
            say(Self.message(for: error))
        }
    }

    /// 让使用者在目标窗口上框出大概位置。取消时返回 nil。
    private func pickArea(_ target: MainWindowController.CalibrationTarget) async -> CGRect? {
        guard let frame = try? await ScreenCapture.frame(of: target.windowID) else { return nil }
        return await withCheckedContinuation { continuation in
            regionPicker.pick(over: frame) { continuation.resume(returning: $0) }
        }
    }

    private func choose(currentIsEnglish: Bool) {
        guard let (found, target) = pending else { return }
        finish(found, target: target, currentIsEnglish: currentIsEnglish, recognized: false)
    }

    private func finish(
        _ found: AutoCalibration.Found, target: MainWindowController.CalibrationTarget, currentIsEnglish: Bool,
        recognized: Bool
    ) {
        pending = nil
        model.choice = nil
        let calibration = Calibration(
            region: found.region, english: currentIsEnglish ? found.current : found.other,
            chinese: currentIsEnglish ? found.other : found.current)
        CalibrationStore.save(calibration, app: target.app, windowSize: target.windowSize, scale: target.scale)
        model.englishThumbnail = calibration.english.image
        model.chineseThumbnail = calibration.chinese.image
        host.calibrationDidComplete()
        say(
            recognized
                ? String(
                    localized:
                        "Calibrated and saved, and Remote input is now Auto. If the EN and 中 thumbnails are the wrong way round, click Swap."
                )
                : String(localized: "Calibrated and saved, and Remote input is now Auto."))
    }

    /// 自动认错了英文和中文时对调。
    private func swap() {
        guard let saved = host.savedCalibration(), let target = host.calibrationTarget() else { return }
        let swapped = Calibration(region: saved.region, english: saved.chinese, chinese: saved.english)
        CalibrationStore.save(swapped, app: target.app, windowSize: target.windowSize, scale: target.scale)
        model.englishThumbnail = swapped.english.image
        model.chineseThumbnail = swapped.chinese.image
        say(String(localized: "Swapped EN and 中."))
    }

    private static func message(for error: any Error) -> String {
        switch error {
        case AutoCalibration.Failure.cancelled:
            String(localized: "Calibration canceled.")
        case AutoCalibration.Failure.focusLost:
            String(localized: "The target app left the front, so calibration stopped.")
        case AutoCalibration.Failure.notFound:
            String(
                localized: "Couldn't find the indicator in the box. Check the switch key and the wait after switching.")
        case AutoCalibration.Failure.unchanged:
            String(
                localized:
                    "The indicator didn't change after pressing the switch key. Check the switch key and the wait after switching."
            )
        case AutoCalibration.Failure.unstable:
            String(localized: "The indicator kept changing. Try again, or wait longer after switching.")
        default:
            String(localized: "Screenshot failed: \(error.localizedDescription)")
        }
    }

    /// 显示识别结果和两个差值，方便判断阈值是否合适。
    func show(_ result: InputModeReference.Result) {
        let mode =
            switch result.mode {
            case .english: "EN"
            case .chinese: "中"
            case .unknown: String(localized: "Unknown")
            }
        let english = result.englishDifference.map { String(format: "%.1f", $0) } ?? "–"
        let chinese = result.chineseDifference.map { String(format: "%.1f", $0) } ?? "–"
        say(String(localized: "Detected: \(mode) (difference from EN \(english), from 中 \(chinese))"))
    }
}

/// 设置面板的状态。改动立即写入 `Preferences`。
@Observable
final class SettingsModel {
    static let calibrationHint = String(
        localized:
            "Click Calibrate. RemoteTyper finds the remote's 中/EN indicator, then checks and switches it before typing."
    )
    static let calibratedHint = String(
        localized: "Calibrated for this window size. After resizing the window, calibrate again.")

    @ObservationIgnored var onTypingOptionsChange: () -> Void = {}
    @ObservationIgnored var onOpacityChange: (Double) -> Void = { _ in }
    @ObservationIgnored var onFloatingChange: () -> Void = {}

    var asciiMethod = Preferences.asciiMethod {
        didSet { Preferences.asciiMethod = asciiMethod; onTypingOptionsChange() }
    }
    var codePage = Preferences.codePage {
        didSet { Preferences.codePage = codePage; onTypingOptionsChange() }
    }
    var charactersPerSecond = Preferences.charactersPerSecond {
        didSet { Preferences.charactersPerSecond = charactersPerSecond }
    }
    var sendsReturn = Preferences.sendsReturn {
        didSet { Preferences.sendsReturn = sendsReturn; onTypingOptionsChange() }
    }
    var switchesMacInputSource = Preferences.switchesMacInputSource {
        didSet { Preferences.switchesMacInputSource = switchesMacInputSource }
    }
    var keepsWindowFloating = Preferences.keepsWindowFloating {
        didSet { Preferences.keepsWindowFloating = keepsWindowFloating; onFloatingChange() }
    }
    var fillsFromClipboardWhenSessionAppears = Preferences.fillsFromClipboardWhenSessionAppears {
        didSet { Preferences.fillsFromClipboardWhenSessionAppears = fillsFromClipboardWhenSessionAppears }
    }
    var toggleKey = Preferences.toggleKey {
        didSet { Preferences.toggleKey = toggleKey }
    }
    var settleMilliseconds = Preferences.settleMilliseconds {
        didSet { Preferences.settleMilliseconds = settleMilliseconds }
    }
    var windowOpacity = Preferences.windowOpacity {
        didSet { Preferences.windowOpacity = windowOpacity; onOpacityChange(windowOpacity) }
    }

    var englishThumbnail: NSImage?
    var chineseThumbnail: NSImage?
    /// 等使用者指认英文：现在的状态和另一种状态的图标。
    var choice: (current: NSImage?, other: NSImage?)?
    var isCalibrating = false
    var calibrationStatus = SettingsModel.calibrationHint
}

struct SettingsActions {
    let calibrate: () -> Void
    /// 先框选图标的大概位置再校准，自动找错或找不到时用。
    let calibrateManually: () -> Void
    /// 参数：现在的状态是否为英文。
    let choose: (_ currentIsEnglish: Bool) -> Void
    let swap: () -> Void
}

/// 界面文字都用 String 的 localized 初始化方法取得：界面文字检查脚本只认这种写法，不认 SwiftUI 的 LocalizedStringKey。
struct SettingsView: View {
    @Bindable var model: SettingsModel
    let actions: SettingsActions

    var body: some View {
        Form {
            Section {
                Picker(String(localized: "Letters and symbols"), selection: $model.asciiMethod) {
                    Text(String(localized: "A  Key codes")).tag(AsciiMethod.keyCode)
                    Text(String(localized: "C  Option + keypad")).tag(AsciiMethod.altCode)
                }
                // 中文的发送方式在主窗口切换。代码页只对 Alt 编码有用
                if model.asciiMethod == .altCode {
                    Picker(String(localized: "Code page"), selection: $model.codePage) {
                        Text(String(localized: "936 Simplified")).tag(CodePage.simplifiedChinese)
                        Text(String(localized: "950 Traditional")).tag(CodePage.traditionalChinese)
                    }
                }
                Picker(String(localized: "Speed"), selection: $model.charactersPerSecond) {
                    ForEach(Preferences.speedChoices, id: \.self) { value in
                        Text(String(localized: "\(value) chars/s")).tag(value)
                    }
                }
            }
            Section {
                Toggle(String(localized: "Press Return at line breaks (runs each line)"), isOn: $model.sendsReturn)
                Toggle(
                    String(localized: "Switch the Mac to an English keyboard while typing"),
                    isOn: $model.switchesMacInputSource)
                Toggle(
                    String(localized: "Keep the window above others when not docked"),
                    isOn: $model.keepsWindowFloating)
                Toggle(
                    String(localized: "Fill an empty draft from the clipboard when the remote session appears"),
                    isOn: $model.fillsFromClipboardWhenSessionAppears)
                LabeledContent(String(localized: "Opacity")) {
                    Slider(value: $model.windowOpacity, in: 0.3...1)
                        .frame(width: 140)
                }
            }
            Section {
                Picker(String(localized: "Switch key"), selection: $model.toggleKey) {
                    Text("Shift").tag(ToggleKey.shift)
                    Text("Ctrl+Space").tag(ToggleKey.controlSpace)
                }
                Picker(String(localized: "Wait after switching"), selection: $model.settleMilliseconds) {
                    ForEach(Preferences.settleChoices, id: \.self) { value in
                        Text(String(localized: "\(value) ms")).tag(value)
                    }
                }
                LabeledContent(String(localized: "Auto-detect")) {
                    if let choice = model.choice {
                        Text(String(localized: "Which is EN?")).foregroundStyle(.secondary)
                        Button {
                            actions.choose(true)
                        } label: {
                            Thumbnail(image: choice.current)
                        }
                        .buttonStyle(.plain)
                        Button {
                            actions.choose(false)
                        } label: {
                            Thumbnail(image: choice.other)
                        }
                        .buttonStyle(.plain)
                    } else {
                        if model.englishThumbnail != nil {
                            Text("EN").foregroundStyle(.secondary)
                            Thumbnail(image: model.englishThumbnail)
                            Text("中").foregroundStyle(.secondary)
                            Thumbnail(image: model.chineseThumbnail)
                            Button(String(localized: "Swap"), action: actions.swap)
                                .disabled(model.isCalibrating)
                        }
                        // 点按钮自动校准；点箭头可改为先框选图标位置
                        Menu {
                            Button(String(localized: "Select the Indicator Area…"), action: actions.calibrateManually)
                        } label: {
                            Text(
                                model.englishThumbnail == nil
                                    ? String(localized: "Calibrate") : String(localized: "Recalibrate"))
                        } primaryAction: {
                            actions.calibrate()
                        }
                        .menuStyle(.button)
                        .fixedSize()
                        .disabled(model.isCalibrating)
                    }
                }
            } header: {
                Text(String(localized: "Remote 中/EN"))
            } footer: {
                Text(model.calibrationStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .controlSize(.small)
        .scrollDisabled(true)
        // 弹出框在 macOS 26 是半透明玻璃，透出背后的内容；表单用不透明的标准背景
        .scrollContentBackground(.hidden)
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 不透明的窗口底色，深浅色切换时更新。
private final class OpaqueBackground: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
}

/// 参考图缩略图，没有图时显示空框。
private struct Thumbnail: View {
    let image: NSImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .strokeBorder(.separator)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFit().padding(1)
                }
            }
            .frame(width: 44, height: 26)
    }
}

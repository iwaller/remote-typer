import AppKit
import RemoteTyperCore

/// 主窗口：目标 App、文本框、远程输入法和发送按钮。其他选项在设置面板里。
final class MainWindowController: NSObject, NSWindowDelegate, NSMenuDelegate, NSTextViewDelegate, TyperDelegate {
    let window: NSWindow
    /// 缺少辅助功能或屏幕录制权限时调用，由 App 显示权限引导。
    var onNeedAccessibility: (() -> Void)?
    var onNeedScreenRecording: (() -> Void)?
    /// 正在更新时不能发送：更新完成后 App 会重启。
    var isUpdating: () -> Bool = { false }
    var isTyping: Bool { typingTask != nil }

    private let targetPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let textView = PlaceholderTextView()
    private let remoteMode = NSSegmentedControl(
        labels: [String(localized: "Auto"), String(localized: "EN"), "中"], trackingMode: .selectOne, target: nil,
        action: nil)
    /// 中文的发送方式。按目标换：Linux 命令行用 bash 转义，Windows 程序用 PowerShell。
    private let chineseMode = NSSegmentedControl(
        labels: ["Bash", "PowerShell"], trackingMode: .selectOne, target: nil, action: nil)
    private let sendButton = NSButton()
    /// 中文改写成转义后实际输入的文字，发送前给用户核对。没有改写时隐藏。
    private let preview = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let popover = NSPopover()
    private lazy var settings = SettingsViewController(host: self)

    private var targetPID: pid_t = 0
    private var typingTask: Task<Void, Never>?
    /// 本次发送是否在换行处按回车，用于结束时的提示。
    private var sentWithReturn = false
    /// 发送中使用者拖动过本窗口。拖动会把本程序切到前台，松手后要切回目标继续。
    private var windowMovedWhileTyping = false
    private let macInput = MacInputSource()
    /// 不贴边 / 左 / 右 / 上 / 下。贴边后顶栏只留这一项和发送按钮。
    private let dockPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let settingsButton = NSButton()
    private let remoteLabel = NSTextField(labelWithString: "")
    private let chineseLabel = NSTextField(labelWithString: "")
    private let rootStack = NSStackView()
    private let topBar = NSStackView()
    /// 输入框所在的一行。上下贴边时发送按钮也放在这一行。
    private let editorRow = NSStackView()
    private let bottomBar = NSStackView()
    /// 发送按钮是否和输入框同一行。左右贴边和不贴边时它在最下面单独一行。
    private var sendBesideField = false
    /// 贴边后把远程输入法和中文方式竖着排，不带标题。
    private let dockedModes = NSStackView()
    private let topSpacer = NSView()
    private let bottomSpacer = NSView()
    private var rootTop: NSLayoutConstraint?
    private var rootLeading: NSLayoutConstraint?
    private var rootTrailing: NSLayoutConstraint?
    private var rootBottom: NSLayoutConstraint?
    /// 贴边时把内容钉成固定尺寸，避免自动布局把窗口缩到屏幕边缘。
    private var rootSizeConstraints: [NSLayoutConstraint] = []
    private var followTimer: Timer?
    private var isDocked = false
    /// 已经填进输入框的那一次剪贴板。没新复制过就不再覆盖。
    private var appliedClipboardChangeCount = NSPasteboard.general.changeCount
    /// 上一拍远程桌面是不是在最前面。切过来的那一下才读剪贴板。
    private var remoteSessionWasFront = false
    /// 贴边前的窗口位置。取消贴边或目标窗口消失时恢复。
    private var undockedFrame: CGRect?
    /// 跟随目标窗口改位置时，不算使用者在拖本窗口。
    private var adjustingDockFrame = false
    /// 挪动贴边菜单时会触发它的 action，忽略这一下，避免刚选的边被清成「不贴边」。
    private var ignoreDockEdgeChange = false

    override init() {
        window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 680, height: 360),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init()
        window.title = "RemoteTyper"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.minSize = CGSize(width: 660, height: 260)
        window.alphaValue = Preferences.windowOpacity
        window.delegate = self
        buildContent()
        applyUndockedWindowLevel()
        refreshTargets(selectingPreferred: true)
        rememberTarget()
        selectRemoteModeForCalibration()
        window.center()
        window.setFrameAutosaveName("MainWindow")
        syncDockPopup()
        if let key = targetAppKey(), Preferences.dockEdge(for: key) != nil {
            startDockTimer()
            syncDock()
        }
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
    }

    // MARK: - 布局

    private func buildContent() {
        // 用标准窗口背景。半透明材质（behindWindow）会让控件变成 vibrant 外观，颜色随背后内容变化，
        // 按 HIG 只用于侧边栏、弹出框等，不用于主窗口
        let background = NSView()
        window.contentView = background

        targetPopUp.menu?.delegate = self
        targetPopUp.target = self
        targetPopUp.action = #selector(targetChanged)
        targetPopUp.toolTip = String(localized: "The app that receives the keystrokes")

        let settingsImage =
            NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: String(localized: "Settings"))?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) ?? NSImage()
        settingsButton.image = settingsImage
        settingsButton.target = self
        settingsButton.action = #selector(toggleSettings(_:))
        settingsButton.isBordered = false
        settingsButton.contentTintColor = .secondaryLabelColor
        settingsButton.toolTip = String(localized: "Settings")

        textView.placeholder = String(localized: "Type or paste the text to send")
        textView.delegate = self
        let card = makeEditorCard()

        preview.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        preview.textColor = .secondaryLabelColor
        preview.isSelectable = true
        // 命令中没有空格可断行，按字符折行，最多 3 行
        preview.maximumNumberOfLines = 3
        preview.lineBreakMode = .byCharWrapping
        preview.cell?.truncatesLastVisibleLine = true
        preview.isHidden = true
        editorRow.setViews([card], in: .leading)
        editorRow.orientation = .horizontal
        editorRow.alignment = .centerY
        editorRow.spacing = 8
        editorRow.setContentHuggingPriority(.defaultLow, for: .vertical)
        editorRow.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        card.setContentHuggingPriority(.defaultLow, for: .horizontal)
        card.setContentHuggingPriority(.defaultLow, for: .vertical)
        card.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let editorStack = NSStackView(views: [editorRow, preview])
        editorStack.orientation = .vertical
        editorStack.alignment = .leading
        editorStack.spacing = 6
        NSLayoutConstraint.activate([
            editorRow.widthAnchor.constraint(equalTo: editorStack.widthAnchor),
            card.topAnchor.constraint(equalTo: editorRow.topAnchor),
            card.bottomAnchor.constraint(equalTo: editorRow.bottomAnchor),
            preview.widthAnchor.constraint(equalTo: editorStack.widthAnchor),
        ])

        remoteMode.selectedSegment = RemoteInputMode.english.rawValue
        remoteMode.target = self
        remoteMode.action = #selector(remoteModeChanged)
        remoteMode.toolTip = String(
            localized: """
                Auto: take a screenshot and detect 中/EN (calibrate in Settings first)
                EN: the remote is already in English; just type
                中: press the switch key once, then type, then switch this back to EN
                """)

        chineseMode.selectedSegment = Preferences.chineseMethod == .powerShell ? 1 : 0
        chineseMode.target = self
        chineseMode.action = #selector(chineseModeChanged)
        chineseMode.toolTip = String(
            localized: """
                Bash: type into a Linux command line. Chinese is typed as bash escapes that the shell turns back into Chinese.
                PowerShell: type into a PowerShell window, not into Notepad or other programs. Press Return there, then paste the text where you need it.
                """)

        sendButton.title = String(localized: "Send")
        sendButton.target = self
        sendButton.action = #selector(sendOrStop)
        sendButton.bezelStyle = .push
        // 与「系统设置」中「完成」一类的主按钮相同：大尺寸、强调色，宽度按文字加系统默认内边距，不拉宽
        sendButton.controlSize = .large
        sendButton.bezelColor = .controlAccentColor
        sendButton.keyEquivalent = "\r"
        sendButton.keyEquivalentModifierMask = [.command]
        sendButton.toolTip = String(localized: "⌘↩ to send, Esc to stop")

        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.stringValue = defaultStatus()

        configureDockPopUp()

        // 顶栏：发给谁、远程输入法、中文方式、贴边；底部是状态和发送按钮。
        // 贴边后藏起目标选择和设置，输入法、中文方式只留选择控件，不留标题。
        remoteLabel.stringValue = String(localized: "Remote input")
        chineseLabel.stringValue = String(localized: "Chinese to")
        remoteLabel.textColor = .secondaryLabelColor
        chineseLabel.textColor = .secondaryLabelColor
        targetPopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        targetPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true
        dockPopUp.setContentCompressionResistancePriority(.required, for: .horizontal)
        dockPopUp.setContentHuggingPriority(.required, for: .horizontal)
        sendButton.setContentHuggingPriority(.required, for: .horizontal)
        sendButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        topSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bottomSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        editorStack.setContentHuggingPriority(.defaultLow, for: .vertical)
        editorStack.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        topBar.setViews(
            [targetPopUp, remoteLabel, remoteMode, chineseLabel, chineseMode, topSpacer, dockPopUp, settingsButton],
            in: .leading)
        topBar.orientation = .horizontal
        topBar.alignment = .centerY
        topBar.spacing = 8
        topBar.setContentHuggingPriority(.required, for: .vertical)

        dockedModes.orientation = .horizontal
        dockedModes.alignment = .centerY
        dockedModes.spacing = 8
        dockedModes.isHidden = true
        dockedModes.setContentHuggingPriority(.required, for: .vertical)

        bottomBar.setViews([status, bottomSpacer, sendButton], in: .leading)
        bottomBar.orientation = .horizontal
        bottomBar.alignment = .centerY
        bottomBar.spacing = 12
        bottomBar.setContentHuggingPriority(.required, for: .vertical)

        rootStack.setViews([topBar, dockedModes, editorStack, bottomBar], in: .leading)
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 12
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(rootStack)
        let top = rootStack.topAnchor.constraint(equalTo: background.topAnchor, constant: 32)
        let leading = rootStack.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 20)
        let trailing = rootStack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -20)
        let bottom = rootStack.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -16)
        rootTop = top
        rootLeading = leading
        rootTrailing = trailing
        rootBottom = bottom
        NSLayoutConstraint.activate([
            top, leading, trailing, bottom,
            topBar.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            dockedModes.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            editorStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            bottomBar.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
        ])
        // 按钮的布局高度不含边框外溢，下限要加上这段，才和看到的按钮一样高。
        let buttonChrome = sendButton.alignmentRectInsets.top + sendButton.alignmentRectInsets.bottom
        card.heightAnchor.constraint(greaterThanOrEqualTo: sendButton.heightAnchor, constant: buttonChrome).isActive =
            true

        popover.contentViewController = settings
        // 切到 UU 远程切换输入法时不关闭
        popover.behavior = .semitransient
    }

    /// 圆角卡片中的文本框。
    private func makeEditorCard() -> NSView {
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textContainerInset = CGSize(width: 6, height: 8)
        // 关掉自动替换，避免引号、破折号被改成全角
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.drawsBackground = false

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let card = EditorCard()
        card.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 2),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -2),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 2),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -2),
        ])
        return card
    }

    /// 多行标签要知道可用宽度才能算出行数。
    func windowDidResize(_ notification: Notification) {
        updatePreviewWidth()
        // 贴边跟随改位置时不要把厚度写回偏好；使用者拖边改厚度时才记。
        guard isDocked, !adjustingDockFrame, let edge = Preferences.dockEdge(for: targetAppKey() ?? ""),
            let key = targetAppKey()
        else { return }
        Preferences.setDockThickness(WindowDock.thickness(of: window.frame.size, for: edge), for: edge, appID: key)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard isDocked, let key = targetAppKey(), let edge = Preferences.dockEdge(for: key) else { return }
        Preferences.setDockThickness(WindowDock.thickness(of: window.frame.size, for: edge), for: edge, appID: key)
        syncDock()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard isDocked, !isTyping else { return }
        focusDockedEditor()
    }

    private func updatePreviewWidth() {
        window.contentView?.layoutSubtreeIfNeeded()
        preview.preferredMaxLayoutWidth = preview.frame.width
    }

    func windowWillMove(_ notification: Notification) {
        if typingTask != nil, !adjustingDockFrame { windowMovedWhileTyping = true }
    }

    func windowWillClose(_ notification: Notification) {
        typingTask?.cancel()
        stopDockTimer()
    }

    @objc private func toggleSettings(_ sender: NSButton) {
        if popover.isShown {
            popover.close()
        } else {
            // 用普通外观而不是弹出框默认的 vibrant 外观，按钮等控件不随背后的内容变色
            let name = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
            popover.appearance = NSAppearance(named: name)
            settings.refreshCalibration()
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        }
    }

    // MARK: - 转义预览

    func textDidChange(_ notification: Notification) {
        updatePreview()
    }

    /// 设置中的发送方式改变时由设置面板调用。
    func typingOptionsDidChange() {
        updatePreview()
    }

    /// 调试截图用：填入文字并更新预览。
    func setText(_ text: String) {
        textView.string = text
        updatePreview()
    }

    private func updatePreview() {
        let options = Preferences.typingOptions
        let text = textView.string
        let rewrites =
            switch options.chineseMethod {
            case .shellEscape: ShellEscape.needsEscaping(text)
            case .powerShell: PowerShellEscape.needsWrapping(text)
            case .altCode, .none: false
            }
        guard rewrites, let plan = try? TypingPlan(text: text, options: options) else {
            preview.isHidden = true
            return
        }
        preview.toolTip =
            options.chineseMethod == .powerShell
            ? String(
                localized:
                    "Type this into a PowerShell window on the remote and press Return. It shows the text and copies it to the Windows clipboard, so you can paste it into any Windows program."
            )
            : String(
                localized:
                    "Chinese is rewritten as bash escapes ($'…'), and the server's shell turns them back into Chinese. This only works at a bash 4.2+ or zsh prompt, not in vi or other programs."
            )
        preview.stringValue = String(localized: "Will type: \(plan.typedText)")
        preview.isHidden = false
        updatePreviewWidth()
    }

    func setOpacity(_ value: Double) {
        window.alphaValue = value
    }

    private func say(_ text: String) {
        status.stringValue = text
        // 贴边时平时藏起说明文字；出错或发送进度仍要能看见。
        if isDocked { status.isHidden = text.isEmpty }
    }

    private func defaultStatus() -> String {
        String(localized: "⌘↩ to send, Esc to stop. If the remote isn't showing EN, choose 中 first.")
    }

    // MARK: - 目标 App

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshTargets(selectingPreferred: false)
    }

    private func refreshTargets(selectingPreferred: Bool) {
        let apps = TargetApp.candidates()
        if selectingPreferred, targetPID == 0 {
            if let id = Preferences.lastTargetAppID,
                let remembered = apps.first(where: { Self.appKey($0) == id })
            {
                targetPID = remembered.processIdentifier
            } else if let preferred = TargetApp.preferred(in: apps) {
                targetPID = preferred.processIdentifier
            }
        }
        targetPopUp.removeAllItems()
        targetPopUp.addItem(withTitle: String(localized: "Choose the Target App"))
        targetPopUp.lastItem?.tag = 0
        for app in apps {
            targetPopUp.addItem(withTitle: app.localizedName ?? "pid \(app.processIdentifier)")
            guard let item = targetPopUp.lastItem else { continue }
            item.tag = Int(app.processIdentifier)
            if let icon = app.icon?.copy() as? NSImage {
                icon.size = CGSize(width: 16, height: 16)
                item.image = icon
            }
        }
        if !targetPopUp.selectItem(withTag: Int(targetPID)) {
            targetPID = 0
            targetPopUp.selectItem(at: 0)
        }
    }

    /// 调试用：按标识选目标 App，见 `SelfTest`。
    /// - Returns: 选中的进程号和弹出菜单的状态，写进自检日志。
    func selectTarget(bundleID: String) -> String {
        // 同一个 App 可能有多个进程（如 Citrix Viewer），选有窗口的那个
        refreshTargets(selectingPreferred: false)
        let listed = Set(targetPopUp.itemArray.map(\.tag))
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { listed.contains(Int($0.processIdentifier)) }
        guard let app = apps.first(where: { WindowList.mainWindow(of: $0.processIdentifier) != nil }) ?? apps.first
        else {
            return "no app"
        }
        let selected = targetPopUp.selectItem(withTag: Int(app.processIdentifier))
        targetChanged()
        return
            "pid \(app.processIdentifier) selected \(selected) items \(targetPopUp.itemArray.map(\.tag)) target \(targetPID)"
    }

    @objc private func targetChanged() {
        let pid = pid_t(targetPopUp.selectedTag())
        guard pid != targetPID else { return }
        targetPID = pid
        // 换了 App：用它保存的校准结果，没有就改为手动。贴边参数也按这个 App 自己的记录来。
        rememberTarget()
        settings.refreshCalibration()
        selectRemoteModeForCalibration()
        syncDockPopup()
        if let key = targetAppKey(), Preferences.dockEdge(for: key) != nil {
            startDockTimer()
            syncDock()
        } else if isDocked {
            leaveDock()
            stopDockTimer()
        }
    }

    /// 用包标识区分远程应用；没有标识时用名称。
    private static func appKey(_ app: NSRunningApplication) -> String? {
        if let id = app.bundleIdentifier, !id.isEmpty { return id }
        if let name = app.localizedName, !name.isEmpty { return name }
        return nil
    }

    private func targetAppKey() -> String? {
        guard let app = NSRunningApplication(processIdentifier: targetPID) else { return nil }
        return Self.appKey(app)
    }

    private func rememberTarget() {
        guard let key = targetAppKey() else { return }
        Preferences.lastTargetAppID = key
    }

    /// 当前目标不在了，但上次那个远程应用又开着，就切回去，好按它的贴边记录贴上。
    private func restoreRememberedTargetIfNeeded() {
        guard !TargetApp.isRunning(targetPID), let id = Preferences.lastTargetAppID else { return }
        guard let match = TargetApp.candidates().first(where: { Self.appKey($0) == id }) else { return }
        targetPID = match.processIdentifier
        if !targetPopUp.selectItem(withTag: Int(targetPID)) {
            refreshTargets(selectingPreferred: false)
            targetPopUp.selectItem(withTag: Int(targetPID))
        }
    }

    /// 校准结果按目标 App 和窗口大小保存。
    struct CalibrationTarget {
        let app: String
        let windowID: CGWindowID
        let windowSize: CGSize
        /// 窗口所在屏幕每个点的像素数。
        let scale: Int
    }

    func calibrationTarget() -> CalibrationTarget? {
        guard let app = NSRunningApplication(processIdentifier: targetPID),
            let name = app.bundleIdentifier ?? app.localizedName, let window = WindowList.sessionWindow(of: targetPID)
        else {
            return nil
        }
        return CalibrationTarget(
            app: name, windowID: window.id, windowSize: window.frame.size,
            scale: WindowList.pixelScale(of: window.frame))
    }

    /// 当前目标在当前窗口大小下保存的校准结果。
    func savedCalibration() -> Calibration? {
        guard let target = calibrationTarget() else { return nil }
        return CalibrationStore.load(app: target.app, windowSize: target.windowSize, scale: target.scale)
    }

    /// 有校准结果时默认自动识别，没有时不能用自动。
    private func selectRemoteModeForCalibration() {
        if savedCalibration() != nil {
            remoteMode.selectedSegment = RemoteInputMode.auto.rawValue
        } else if remoteMode.selectedSegment == RemoteInputMode.auto.rawValue {
            remoteMode.selectedSegment = RemoteInputMode.english.rawValue
        }
    }

    private func checkTarget() -> Bool {
        guard TargetApp.isRunning(targetPID) else {
            say(String(localized: "Choose the target app at the top left first."))
            return false
        }
        return true
    }

    /// 截图用的目标窗口。缺少条件时返回 nil，并在 `report` 中说明原因。
    func captureWindow(report: (String) -> Void) -> CGWindowID? {
        guard TargetApp.isRunning(targetPID) else {
            report(String(localized: "Choose the target app at the top left first."))
            return nil
        }
        guard CGPreflightScreenCaptureAccess() else {
            report(String(localized: "Screen Recording permission is needed."))
            onNeedScreenRecording?()
            return nil
        }
        guard let window = WindowList.sessionWindow(of: targetPID) else {
            report(String(localized: "Can't find the target window. Make sure it isn't minimized."))
            return nil
        }
        return window.id
    }

    // MARK: - 贴边

    private func configureDockPopUp() {
        let choices: [(String, Int)] = [
            (String(localized: "Off"), -1),
            (String(localized: "Left"), DockEdge.left.rawValue),
            (String(localized: "Right"), DockEdge.right.rawValue),
            (String(localized: "Top"), DockEdge.top.rawValue),
            (String(localized: "Bottom"), DockEdge.bottom.rawValue),
        ]
        for (title, tag) in choices {
            dockPopUp.addItem(withTitle: title)
            dockPopUp.lastItem?.tag = tag
        }
        dockPopUp.target = self
        dockPopUp.action = #selector(dockEdgeChanged)
        dockPopUp.toolTip = String(
            localized: "Attach beside the target window, or leave this window where you put it")
    }

    private func syncDockPopup() {
        let edge = targetAppKey().flatMap { Preferences.dockEdge(for: $0) }
        dockPopUp.selectItem(withTag: edge?.rawValue ?? -1)
    }

    @objc private func dockEdgeChanged() {
        guard !ignoreDockEdgeChange else { return }
        guard let key = targetAppKey() else {
            say(String(localized: "Choose the target app at the top left first."))
            syncDockPopup()
            return
        }
        guard let edge = DockEdge(rawValue: dockPopUp.selectedTag()) else {
            Preferences.setDockEdge(nil, for: key)
            leaveDock()
            stopDockTimer()
            return
        }
        guard WindowList.sessionWindow(of: targetPID) != nil else {
            say(String(localized: "Can't find the target window. Make sure it isn't minimized."))
            syncDockPopup()
            return
        }
        rememberTarget()
        Preferences.setDockEdge(edge, for: key)
        startDockTimer()
        syncDock()
    }

    /// 目标窗口还在就贴上去并跟着移动；关掉、最小化或找不到窗口时回到原来的大小和位置。
    private func syncDock() {
        restoreRememberedTargetIfNeeded()
        guard let key = targetAppKey(), let edge = Preferences.dockEdge(for: key) else {
            let waiting = Preferences.lastTargetAppID.flatMap { Preferences.dockEdge(for: $0) } != nil
            if isDocked { leaveDock() }
            if !waiting { stopDockTimer() }
            return
        }
        // 拖边改宽度时先别抢 setFrame，松手后再贴回去。
        if window.inLiveResize { return }
        guard TargetApp.isRunning(targetPID), let session = WindowList.sessionWindow(of: targetPID) else {
            if isDocked {
                leaveDock()
                say(String(localized: "The target window isn't available, so RemoteTyper is no longer attached."))
            }
            return
        }
        // 这一拍只查一次远程桌面窗口，后面复用。
        let frame = dockFrame(for: edge, session: session)
        enterDock(frame)
        refreshDockedControlRow()
        // 紧贴目标窗口正上方，中间不能再插进别的窗口。
        stickBesideTarget(windowID: session.id)
        takeClipboardWhenSessionAppears(session: session)
    }

    /// 复制之后切到远程桌面，输入窗口跟着出现时，把剪贴板文字放进空的输入框。开着开关才做，且不覆盖草稿。
    private func takeClipboardWhenSessionAppears(session: WindowList.Window) {
        let front = remoteSessionIsFront(session: session)
        let appeared = front && !remoteSessionWasFront
        remoteSessionWasFront = front
        guard appeared, isDocked, !isTyping, Preferences.fillsFromClipboardWhenSessionAppears else { return }
        guard textView.string.isEmpty else { return }
        let board = NSPasteboard.general
        let changeCount = board.changeCount
        guard changeCount != appliedClipboardChangeCount else { return }
        appliedClipboardChangeCount = changeCount
        guard let text = board.string(forType: .string), !text.isEmpty else { return }
        setText(text)
    }

    /// 最前面的是远程桌面，不是这个 App 的主界面。
    private func remoteSessionIsFront(session: WindowList.Window) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else { return false }
        guard let frontWindow = WindowList.mainWindow(of: targetPID) else { return false }
        return frontWindow.id == session.id
    }

    private func dockFrame(for edge: DockEdge, session: WindowList.Window) -> CGRect {
        let cocoa = WindowList.cocoaRect(session.frame)
        let size = resolvedDockSize(for: edge, target: session.frame)
        return WindowDock.frame(target: cocoa, edge: edge, size: size)
    }

    /// 沿会话的长度始终跟会话走；厚度用记住的，没有就用默认。
    private func resolvedDockSize(for edge: DockEdge, target: CGRect) -> CGSize {
        let thickness = targetAppKey().flatMap { Preferences.savedDockThickness(for: edge, appID: $0) }
        return WindowDock.size(for: edge, target: target, thickness: thickness)
    }

    private func enterDock(_ frame: CGRect) {
        guard let key = targetAppKey(), let edge = Preferences.dockEdge(for: key) else { return }
        if !isDocked {
            undockedFrame = window.frame
            window.setFrameAutosaveName("")
            isDocked = true
            applyChrome(docked: true)
        }
        let minimum = WindowDock.minSize(for: edge)
        if window.minSize != minimum {
            window.minSize = minimum
            window.maxSize = CGSize(width: 20_000, height: 20_000)
        }
        guard !nearlyEqual(window.frame, frame) else { return }
        adjustingDockFrame = true
        window.setFrame(frame, display: true)
        adjustingDockFrame = false
    }

    private func leaveDock() {
        guard isDocked else { return }
        let restore = undockedFrame
        isDocked = false
        applyChrome(docked: false)
        NSLayoutConstraint.deactivate(rootSizeConstraints)
        rootSizeConstraints = []
        window.minSize = CGSize(width: 660, height: 260)
        window.maxSize = CGSize(width: 20_000, height: 20_000)
        window.setFrameAutosaveName("MainWindow")
        if let restore {
            adjustingDockFrame = true
            window.setFrame(restore, display: true)
            adjustingDockFrame = false
        }
        undockedFrame = nil
        remoteSessionWasFront = false
        dockedControlEdge = nil
    }

    /// 贴边后跟目标同一普通层级，并紧挨目标窗口。
    /// 本窗口正在用或正在发送时抬到最前；其它程序在前台时只贴在目标正上方，不抢激活，免得键跑进远程。
    private func stickBesideTarget(windowID: CGWindowID) {
        window.level = .normal
        window.collectionBehavior = [.canJoinAllSpaces]
        window.ignoresMouseEvents = false
        window.hasShadow = true
        if window.alphaValue == 0 { window.alphaValue = Preferences.windowOpacity }
        if isTyping || NSApp.isActive || window.isKeyWindow {
            // 只 orderFront：若再 order 到目标上方，目标还在监视器下面时会把自己也拖下去。
            window.orderFront(nil)
        } else {
            window.order(.above, relativeTo: Int(windowID))
        }
    }

    /// 点贴边窗口后，本程序要成为当前应用，输入框拿到焦点。
    private func focusDockedEditor() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
    }

    /// 贴边后藏起目标选择和设置。输入法、中文方式只留选择控件。
    private func applyChrome(docked: Bool) {
        targetPopUp.isHidden = docked
        remoteLabel.isHidden = docked
        chineseLabel.isHidden = docked
        settingsButton.isHidden = docked
        topSpacer.isHidden = docked
        bottomSpacer.isHidden = docked
        placeModeControls(docked: docked)
        dockedModes.isHidden = !docked
        topBar.isHidden = docked
        setWindowButtonsHidden(docked)
        let besideField = docked && targetAppKey().flatMap { Preferences.dockEdge(for: $0) }?.isVertical == false
        placeSendButton(besideField: besideField)
        // 贴边时也要能看见状态和错误，不能藏起来。
        status.isHidden = false
        if docked {
            popover.close()
            // 三个窗口按钮已隐藏，选择控件贴到它们原来的那一行。左右边距跟上边距一样。
            rootTop?.constant = 6
            rootLeading?.constant = 6
            rootTrailing?.constant = -6
            rootBottom?.constant = -12
            rootStack.spacing = 8
            // 贴边后仍可拖边改宽高，只是不能整窗拖走。
            window.isMovable = false
            window.styleMask.insert(.resizable)
            window.level = .normal
            window.collectionBehavior = [.canJoinAllSpaces]
        } else {
            if status.stringValue.isEmpty { status.stringValue = defaultStatus() }
            rootTop?.constant = 32
            rootLeading?.constant = 20
            rootTrailing?.constant = -20
            rootBottom?.constant = -16
            rootStack.spacing = 12
            window.isMovable = true
            window.styleMask.insert(.resizable)
            applyUndockedWindowLevel()
        }
    }

    /// 不贴边时按设置决定是否浮在其他窗口上面；贴边时始终跟远程桌面同一普通层级。
    func applyUndockedWindowLevel() {
        guard !isDocked else { return }
        if Preferences.keepsWindowFloating {
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            window.level = .normal
            window.collectionBehavior = []
        }
    }

    /// 贴边后不需要关闭、最小化和缩放。取消贴边再显示。
    private func setWindowButtonsHidden(_ hidden: Bool) {
        for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = hidden
        }
    }

    /// 上下贴边是横条，贴边选择、输入法、中文方式排成一行。左右贴边窄，仍各自占一行。
    private var dockedControlEdge: DockEdge?

    private func refreshDockedControlRow() {
        guard isDocked, let key = targetAppKey(), let edge = Preferences.dockEdge(for: key) else { return }
        guard dockedControlEdge != edge else { return }
        dockedControlEdge = edge
        placeModeControls(docked: true)
        placeSendButton(besideField: !edge.isVertical)
    }

    /// 上下贴边时发送按钮和输入框同一行；状态仍留在底部，错误提示看得见。
    /// 左右贴边或不贴边时，发送按钮回到底部单独一行。
    private func placeSendButton(besideField: Bool) {
        if besideField != sendBesideField {
            sendBesideField = besideField
            if besideField {
                editorRow.addArrangedSubview(sendButton)
            } else {
                bottomBar.addArrangedSubview(sendButton)
            }
        }
        bottomBar.isHidden = false
        let stretch = !besideField && isDocked
        sendButton.setContentHuggingPriority(stretch ? .defaultLow : .required, for: .horizontal)
    }

    /// 贴边时把选择控件放到贴边栏里；取消贴边时放回顶栏原来的位置。
    private func placeModeControls(docked: Bool) {
        ignoreDockEdgeChange = true
        defer {
            ignoreDockEdgeChange = false
            syncDockPopup()
        }
        if docked {
            let edge = targetAppKey().flatMap { Preferences.dockEdge(for: $0) }
            let horizontal = edge?.isVertical == false
            dockedControlEdge = edge
            dockedModes.orientation = horizontal ? .horizontal : .vertical
            dockedModes.alignment = horizontal ? .centerY : .leading
            dockedModes.spacing = horizontal ? 8 : 6
            for (index, control) in [dockPopUp, remoteMode, chineseMode].enumerated() {
                dockedModes.insertArrangedSubview(control, at: min(index, dockedModes.arrangedSubviews.count))
            }
            remoteMode.controlSize = .small
            chineseMode.controlSize = .small
            let priority: NSLayoutConstraint.Priority = horizontal ? .defaultHigh : .defaultLow
            remoteMode.setContentCompressionResistancePriority(priority, for: .horizontal)
            chineseMode.setContentCompressionResistancePriority(priority, for: .horizontal)
        } else {
            dockedControlEdge = nil
            if remoteMode.superview !== topBar {
                topBar.insertArrangedSubview(remoteMode, at: min(2, topBar.arrangedSubviews.count))
            }
            if chineseMode.superview !== topBar {
                topBar.insertArrangedSubview(chineseMode, at: min(4, topBar.arrangedSubviews.count))
            }
            if dockPopUp.superview !== topBar {
                let index =
                    topBar.arrangedSubviews.firstIndex { $0 === settingsButton } ?? topBar.arrangedSubviews.count
                topBar.insertArrangedSubview(dockPopUp, at: index)
            }
            remoteMode.controlSize = .regular
            chineseMode.controlSize = .regular
            remoteMode.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            chineseMode.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        }
    }

    private func startDockTimer() {
        guard followTimer == nil else { return }
        // 200 ms 足够跟着拖动，也少查几次窗口列表和辅助功能树。
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncDock()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        followTimer = timer
    }

    private func stopDockTimer() {
        followTimer?.invalidate()
        followTimer = nil
    }

    private func nearlyEqual(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 0.5 && abs(lhs.minY - rhs.minY) < 0.5 && abs(lhs.width - rhs.width) < 0.5
            && abs(lhs.height - rhs.height) < 0.5
    }

    // MARK: - 远程输入法

    @objc private func remoteModeChanged() {
        switch RemoteInputMode(rawValue: remoteMode.selectedSegment) ?? .english {
        case .auto:
            say(
                savedCalibration() != nil
                    ? String(
                        localized:
                            "Auto: detects 中/EN before typing. If it can't tell, it stops and asks you to choose.")
                    : String(
                        localized:
                            "Auto-detect isn't calibrated for this window size. Calibrate in Settings, or choose EN or 中 by hand."
                    ))
        case .english:
            say(String(localized: "The remote is in English. Text is typed as is."))
        case .chinese:
            say(String(localized: "The remote is in Chinese. The switch key is pressed once before typing."))
        }
    }

    @objc private func chineseModeChanged() {
        Preferences.chineseMethod = chineseMode.selectedSegment == 1 ? .powerShell : .shellEscape
        updatePreview()
    }

    /// 校准完成后改为自动识别。
    func calibrationDidComplete() {
        remoteMode.selectedSegment = RemoteInputMode.auto.rawValue
    }

    // MARK: - 发送

    @objc private func sendOrStop() {
        if let typingTask {
            typingTask.cancel()
            return
        }
        send()
    }

    /// - Parameter confirmedReturn: 使用者已确认本次在换行处按回车（未打开「换行时按回车」时逐次确认）。
    private func send(confirmedReturn: Bool = false) {
        guard !isUpdating() else {
            say(String(localized: "Updating RemoteTyper. Send after the update finishes."))
            return
        }
        guard checkTarget() else { return }
        guard AXIsProcessTrusted() else {
            say(String(localized: "Accessibility permission is needed to type."))
            onNeedAccessibility?()
            return
        }
        var options = Preferences.typingOptions
        if confirmedReturn { options.sendsReturn = true }
        let plan: TypingPlan
        do {
            plan = try TypingPlan(text: textView.string, options: options)
        } catch TypingPlanError.containsNewline {
            confirmReturn()
            return
        } catch {
            say(Self.message(for: error))
            return
        }
        sentWithReturn = options.sendsReturn
        windowMovedWhileTyping = false
        popover.close()
        // 交出键窗口，但不要 orderOut：唯一窗口被藏起时 App 会直接退出。
        window.resignKey()
        let mode = RemoteInputMode(rawValue: remoteMode.selectedSegment) ?? .english
        let calibration = mode == .auto ? savedCalibration() : nil
        let remote = Typer.RemoteSetup(
            mode: mode,
            toggleKey: Preferences.toggleKey,
            settle: .milliseconds(Preferences.settleMilliseconds),
            calibration: calibration,
            windowID: mode == .auto ? WindowList.sessionWindow(of: targetPID)?.id : nil)
        let typer = Typer(
            plan: plan, charactersPerSecond: Preferences.charactersPerSecond,
            switchesMacInputSource: Preferences.switchesMacInputSource, remote: remote, delegate: self)
        setTyping(true)
        say(String(localized: "Typing… Press Esc to stop."))
        typingTask = Task.detached { [weak self] in
            let outcome = await typer.run()
            await self?.typingDidEnd(outcome)
        }
    }

    /// 文字有换行而设置里没打开「换行时按回车」：问一次。编辑器中回车只是换行，终端中会逐行执行。
    private func confirmReturn() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Press Return at each line break?")
        alert.informativeText = String(
            localized:
                "In an editor, Return only starts a new line. In a terminal, each line runs as soon as Return is pressed."
        )
        alert.addButton(withTitle: String(localized: "Send with Return"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.send(confirmedReturn: true) }
        }
    }

    private func typingDidEnd(_ outcome: Typer.Outcome) {
        typingTask = nil
        setTyping(false)
        switch outcome {
        case .finished(let total):
            say(
                sentWithReturn
                    ? String(localized: "Typed \(total) characters. Check the result.")
                    : String(localized: "Typed \(total) characters. Check them, then press Return yourself."))
        case .stopped(let typed, let total):
            say(String(localized: "Stopped after \(typed) of \(total) characters."))
        case .focusLost(let typed, let total):
            say(String(localized: "The target app lost focus. Stopped after \(typed) of \(total) characters."))
        case .failed(let message):
            say(message)
        }
        // 发送结束后把焦点收回来，避免贴边窗口还在上面、键却继续进远程。
        if isDocked { focusDockedEditor() }
    }

    private func setTyping(_ typing: Bool) {
        sendButton.title = typing ? String(localized: "Stop") : String(localized: "Send")
        sendButton.bezelColor = typing ? .systemRed : .controlAccentColor
    }

    private static func message(for error: TypingPlanError) -> String {
        switch error {
        case .empty:
            String(localized: "There's nothing to send.")
        case .containsNewline:
            String(
                localized:
                    "The text has line breaks. To run it line by line, turn on “Press Return at line breaks” in Settings."
            )
        case .unsupported(let characters):
            String(
                localized:
                    "Not sent. These characters can't be typed with the current settings: \(Self.list(characters))")
        }
    }

    private static func list(_ characters: [Character]) -> String {
        characters.map(String.init).joined(separator: " ")
    }

    // MARK: - TyperDelegate

    func typerActivateTarget() async -> Bool {
        await TargetApp.activate(targetPID)
    }

    func typerIsTargetFrontmost() -> Bool {
        TargetApp.isFrontmost(targetPID)
    }

    func typerResumeAfterWindowDrag() async -> Bool {
        // 只处理拖本窗口：点了其他 App 或本窗口里的控件仍然停止
        guard NSApp.isActive else { return false }
        // 按下标题栏时窗口还没动，等松手再看是否拖过
        while NSEvent.pressedMouseButtons & 1 != 0 {
            if Task.isCancelled || KeySender.isEscapePressed { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard windowMovedWhileTyping else { return false }
        windowMovedWhileTyping = false
        say(String(localized: "Typing… Press Esc to stop."))
        return await TargetApp.activate(targetPID)
    }

    func typerSwitchMacInputSource() async {
        await macInput.switchToASCII()
    }

    func typerRestoreMacInputSource() {
        macInput.restore()
    }

    func typer(didType count: Int, of total: Int) {
        say(String(localized: "Typing \(count) of \(total)… Press Esc to stop."))
    }

    func typer(didDetect result: InputModeReference.Result) {
        settings.show(result)
    }

    func typerDidSwitchRemoteToEnglish() {
        remoteMode.selectedSegment = RemoteInputMode.english.rawValue
    }
}

/// 文本框的圆角底板，深浅色切换时更新颜色。
private final class EditorCard: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

/// 没有文字时显示提示语的文本框。
final class PlaceholderTextView: NSTextView {
    var placeholder = ""

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, let font else { return }
        (placeholder as NSString).draw(
            at: CGPoint(x: textContainerInset.width + 5, y: textContainerInset.height),
            withAttributes: [.font: font, .foregroundColor: NSColor.placeholderTextColor])
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

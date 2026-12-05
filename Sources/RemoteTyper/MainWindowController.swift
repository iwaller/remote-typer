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

    override init() {
        window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 600, height: 340),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init()
        window.title = "RemoteTyper"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        // 浮在 UU 远程上面，UU 全屏时也能显示
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.minSize = CGSize(width: 580, height: 260)
        window.alphaValue = Preferences.windowOpacity
        window.delegate = self
        buildContent()
        refreshTargets(selectingPreferred: true)
        selectRemoteModeForCalibration()
        window.center()
        window.setFrameAutosaveName("MainWindow")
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
        let settingsButton = NSButton(image: settingsImage, target: self, action: #selector(toggleSettings(_:)))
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
        let editorStack = NSStackView(views: [card, preview])
        editorStack.orientation = .vertical
        editorStack.alignment = .leading
        editorStack.spacing = 6
        card.setContentHuggingPriority(.defaultLow, for: .vertical)
        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalTo: editorStack.widthAnchor),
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
        status.stringValue = String(
            localized: "⌘↩ to send, Esc to stop. If the remote isn't showing EN, choose 中 first.")

        // 顶栏：发给谁、远程输入法、中文方式，发送前一眼确认；底部只有状态和发送按钮
        // 每组按钮前都有文字说明作用
        let remoteLabel = NSTextField(labelWithString: String(localized: "Remote input"))
        let chineseLabel = NSTextField(labelWithString: String(localized: "Chinese to"))
        for label in [remoteLabel, chineseLabel] { label.textColor = .secondaryLabelColor }
        let views: [NSView] = [
            targetPopUp, remoteLabel, remoteMode, chineseLabel, chineseMode, settingsButton, editorStack, status,
            sendButton,
        ]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(view)
        }
        targetPopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            targetPopUp.topAnchor.constraint(equalTo: background.topAnchor, constant: 32),
            targetPopUp.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 20),
            targetPopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 130),
            remoteLabel.leadingAnchor.constraint(equalTo: targetPopUp.trailingAnchor, constant: 16),
            remoteLabel.centerYAnchor.constraint(equalTo: targetPopUp.centerYAnchor),
            remoteMode.leadingAnchor.constraint(equalTo: remoteLabel.trailingAnchor, constant: 6),
            remoteMode.centerYAnchor.constraint(equalTo: targetPopUp.centerYAnchor),
            chineseLabel.leadingAnchor.constraint(equalTo: remoteMode.trailingAnchor, constant: 16),
            chineseLabel.centerYAnchor.constraint(equalTo: targetPopUp.centerYAnchor),
            chineseMode.leadingAnchor.constraint(equalTo: chineseLabel.trailingAnchor, constant: 6),
            chineseMode.centerYAnchor.constraint(equalTo: targetPopUp.centerYAnchor),
            chineseMode.trailingAnchor.constraint(lessThanOrEqualTo: settingsButton.leadingAnchor, constant: -12),
            settingsButton.centerYAnchor.constraint(equalTo: targetPopUp.centerYAnchor),
            settingsButton.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -20),

            editorStack.topAnchor.constraint(equalTo: targetPopUp.bottomAnchor, constant: 12),
            editorStack.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 20),
            editorStack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -20),

            sendButton.topAnchor.constraint(equalTo: editorStack.bottomAnchor, constant: 14),
            sendButton.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            sendButton.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -16),
            status.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            status.trailingAnchor.constraint(lessThanOrEqualTo: sendButton.leadingAnchor, constant: -12),
            status.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
        ])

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
    }

    private func updatePreviewWidth() {
        window.contentView?.layoutSubtreeIfNeeded()
        preview.preferredMaxLayoutWidth = preview.frame.width
    }

    func windowWillMove(_ notification: Notification) {
        if typingTask != nil { windowMovedWhileTyping = true }
    }

    func windowWillClose(_ notification: Notification) {
        typingTask?.cancel()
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
    }

    // MARK: - 目标 App

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshTargets(selectingPreferred: false)
    }

    private func refreshTargets(selectingPreferred: Bool) {
        let apps = TargetApp.candidates()
        if selectingPreferred, targetPID == 0, let preferred = TargetApp.preferred(in: apps) {
            targetPID = preferred.processIdentifier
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
        // 换了 App：用它保存的校准结果，没有就改为手动
        settings.refreshCalibration()
        selectRemoteModeForCalibration()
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
            let name = app.bundleIdentifier ?? app.localizedName, let window = WindowList.mainWindow(of: targetPID)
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
        guard let window = WindowList.mainWindow(of: targetPID) else {
            report(String(localized: "Can't find the target window. Make sure it isn't minimized."))
            return nil
        }
        return window.id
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
            windowID: mode == .auto ? WindowList.mainWindow(of: targetPID)?.id : nil)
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

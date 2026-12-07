import AppKit
import ApplicationServices

/// 接收按键的 App，一般是 UU 远程。
enum TargetApp {
    /// 可选的 App：有界面的普通 App，不含本程序，按名称排列。
    static func candidates() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }

    /// 首次打开时默认选中的 App：名称或标识里带 UU 的。
    static func preferred(in apps: [NSRunningApplication]) -> NSRunningApplication? {
        apps.first { app in
            [app.localizedName, app.bundleIdentifier].contains { $0?.lowercased().contains("uu") == true }
        }
    }

    static func isRunning(_ pid: pid_t) -> Bool {
        pid != 0 && NSRunningApplication(processIdentifier: pid) != nil
    }

    static func isFrontmost(_ pid: pid_t) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    /// 把目标 App 切到前台，并保证鼠标停在它的窗口里。
    ///
    /// UU 远程只有在鼠标位于远程画面内时才把键盘送给远程桌面。不要点击画面中央：
    /// 点击会打在远程里别的地方，把使用者正在用的输入框弄失焦。
    @MainActor
    static func activate(_ pid: pid_t) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        var parked = false
        for attempt in 0..<40 {
            if isFrontmost(pid), !NSApp.isActive, parked { return true }
            NSApp.yieldActivation(to: app)
            app.unhide()
            app.activate()
            raiseAndFocus(pid)
            if attempt >= 4, !parked, isFrontmost(pid) {
                parked = true
                parkMouseInWindow(of: pid)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return isFrontmost(pid)
    }

    /// 把目标的主窗口提到前面并设为键窗口（本机侧），不点击远程画面。
    private static func raiseAndFocus(_ pid: pid_t) {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        var value: CFTypeRef?
        let attribute = kAXMainWindowAttribute as CFString
        var result = AXUIElementCopyAttributeValue(appElement, attribute, &value)
        if result != .success || value == nil {
            result = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value)
        }
        guard result == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return }
        let window = unsafeDowncast(value, to: AXUIElement.self)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    /// 若鼠标已在目标窗口内则不动；否则移到窗口中央。只移动，不按下。
    private static func parkMouseInWindow(of pid: pid_t) {
        guard let frame = WindowList.sessionWindow(of: pid)?.frame else { return }
        let screenHeight = NSScreen.screens.map(\.frame.maxY).max() ?? 0
        let cocoa = NSEvent.mouseLocation
        let mouse = CGPoint(x: cocoa.x, y: screenHeight - cocoa.y)
        if frame.insetBy(dx: 4, dy: 4).contains(mouse) { return }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard
            let move = CGEvent(
                mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)
        else { return }
        move.post(tap: .cghidEventTap)
    }
}

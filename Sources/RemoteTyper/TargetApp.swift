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

    /// 把目标 App 切到前台。不移动、不点击鼠标。
    @MainActor
    static func activate(_ pid: pid_t) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        for _ in 0..<40 {
            if isFrontmost(pid), !NSApp.isActive { return true }
            NSApp.yieldActivation(to: app)
            app.unhide()
            app.activate()
            raiseAndFocus(pid)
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
}

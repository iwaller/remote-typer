import AppKit
import ApplicationServices

/// 查询窗口服务器中的窗口。
nonisolated enum WindowList {
    struct Window: Sendable {
        let id: CGWindowID
        let ownerPID: pid_t
        let layer: Int
        /// 全局坐标，左上角为原点。
        let frame: CGRect
    }

    /// 屏幕上的窗口，从前到后排列。
    static func onScreenWindows() -> [Window] {
        guard
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else {
            return []
        }
        return list.compactMap { info in
            guard
                let id = info[kCGWindowNumber as String] as? CGWindowID,
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let frame = frame(from: info)
            else {
                return nil
            }
            return Window(id: id, ownerPID: pid, layer: info[kCGWindowLayer as String] as? Int ?? 0, frame: frame)
        }
    }

    /// 单个窗口的位置（全局坐标，左上角为原点）。窗口已关闭时返回 nil。
    static func frame(of windowID: CGWindowID) -> CGRect? {
        // 数组元素须直接是窗口号数值，而不是 CFNumber 对象
        var values = [UnsafeRawPointer(bitPattern: UInt(windowID))]
        guard
            let array = CFArrayCreate(nil, &values, 1, nil),
            let list = CGWindowListCreateDescriptionFromArray(array) as? [[String: Any]],
            let info = list.first
        else {
            return nil
        }
        return frame(from: info)
    }

    /// 某个 App 最前面的普通窗口，忽略工具条等小窗口。
    static func mainWindow(of pid: pid_t) -> Window? {
        sizableWindows(of: pid).first
    }

    /// 贴边和发送要跟着远程桌面，而不是这个 App 的主界面。
    ///
    /// UU 远程的主界面带工具栏和分栏；远程桌面窗口没有。主界面被点到最前面时，仍然贴在远程桌面窗口上。
    /// Horizon 等客户端的会话窗口也可能带工具栏，筛空时退回最前面的大窗口，别的远程软件还能贴边。
    static func sessionWindow(of pid: pid_t) -> Window? {
        let candidates = sizableWindows(of: pid)
        guard !candidates.isEmpty else { return nil }
        guard let shells = shellFrames(of: pid), !shells.isEmpty else { return candidates.first }
        if let session = candidates.first(where: { candidate in
            !shells.contains { framesMatch($0, candidate.frame) }
        }) {
            return session
        }
        // 筛空时选面积最大的，远程桌面通常比选择器窗口大。
        return candidates.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private static func sizableWindows(of pid: pid_t) -> [Window] {
        onScreenWindows().filter {
            $0.ownerPID == pid && $0.layer == 0 && $0.frame.width > 200 && $0.frame.height > 150
        }
    }

    /// 主界面窗口的位置。辅助功能不可用时返回 nil，调用方改用最前面的窗口。
    private static func shellFrames(of pid: pid_t) -> [CGRect]? {
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
            let elements = value as? [AXUIElement]
        else { return nil }
        return elements.compactMap { element in
            guard isShell(element) else { return nil }
            return axFrame(of: element)
        }
    }

    /// 主界面有工具栏或分栏。远程桌面窗口只有画面和标题按钮。
    private static func isShell(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
            let children = value as? [AXUIElement]
        else { return false }
        return children.contains { child in
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &role)
            let name = role as? String ?? ""
            return name == "AXToolbar" || name == "AXSplitGroup"
        }
    }

    private static func axFrame(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
            AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
            let positionValue, let sizeValue
        else { return nil }
        guard CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        let positionAX = unsafeDowncast(positionValue, to: AXValue.self)
        let sizeAX = unsafeDowncast(sizeValue, to: AXValue.self)
        guard AXValueGetValue(positionAX, .cgPoint, &position), AXValueGetValue(sizeAX, .cgSize, &size)
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    private static func framesMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 4 && abs(lhs.minY - rhs.minY) < 4 && abs(lhs.width - rhs.width) < 4
            && abs(lhs.height - rhs.height) < 4
    }

    /// 窗口所在屏幕每个点的像素数（Retina 屏为 2），按窗口中心所在的屏幕算。
    @MainActor
    static func pixelScale(of frame: CGRect) -> Int {
        let cocoa = cocoaRect(frame)
        let center = CGPoint(x: cocoa.midX, y: cocoa.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
        return max(1, Int((screen?.backingScaleFactor ?? 1).rounded()))
    }

    /// 全局坐标（左上角为原点）转为 Cocoa 屏幕坐标（左下角为原点）。
    static func cocoaRect(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func frame(from info: [String: Any]) -> CGRect? {
        guard let bounds = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }
}

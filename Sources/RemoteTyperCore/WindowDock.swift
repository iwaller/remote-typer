import CoreGraphics

/// 贴在目标窗口的哪一边。
public enum DockEdge: Int, Sendable {
    case left
    case right
    case top
    case bottom

    /// 左右是竖条，上下是横条。
    public var isVertical: Bool { self == .left || self == .right }
}

/// 计算贴合后的窗口位置。坐标与 Cocoa 相同：原点在左下，y 向上。
///
/// 始终贴在使用者选的那一边外侧：空位不够也伸出屏幕，不改贴对边，也不把另一边拉到屏幕边缘。
/// 尺寸由调用方传入；左右默认窄竖条，上下默认矮横条，可再拖边改。
public enum WindowDock {
    /// 左右贴边时的默认宽度。
    public static let sideWidth: CGFloat = 300
    /// 左右贴边时的默认高度。
    public static let sideHeight: CGFloat = 400
    /// 上下贴边时的默认宽度。
    public static let barWidth: CGFloat = 520
    /// 上下贴边时的默认高度。
    public static let barHeight: CGFloat = 220

    public static let sideMinWidth: CGFloat = 140
    public static let sideMinHeight: CGFloat = 170
    public static let barMinWidth: CGFloat = 200
    /// 上下贴边时，输入框可以缩到和发送按钮一样高，窗口下限按这个高度留出控件和边距。
    public static let barMinHeight: CGFloat = 86

    public static func defaultSize(for edge: DockEdge) -> CGSize {
        edge.isVertical
            ? CGSize(width: sideWidth, height: sideHeight)
            : CGSize(width: barWidth, height: barHeight)
    }

    public static func minSize(for edge: DockEdge) -> CGSize {
        edge.isVertical
            ? CGSize(width: sideMinWidth, height: sideMinHeight)
            : CGSize(width: barMinWidth, height: barMinHeight)
    }

    /// 用给定尺寸贴在所选边外侧。四周都可以伸出屏幕，不把窗口拉回屏幕里面。
    public static func frame(target: CGRect, edge: DockEdge, size: CGSize) -> CGRect {
        place(target: target, edge: edge, size: clamp(size, for: edge))
    }

    /// 这个应用还没在这条边上调整过时的尺寸。左右：最窄，高度跟目标窗口一样。上下：最矮，宽度跟目标窗口一样。
    public static func fittingSize(for edge: DockEdge, target: CGRect) -> CGSize {
        size(for: edge, target: target, thickness: nil)
    }

    /// 沿会话窗口的长度始终跟会话走；只有厚度可以记住。左右记宽度，上下记高度。
    public static func size(for edge: DockEdge, target: CGRect, thickness: CGFloat?) -> CGSize {
        let raw: CGSize
        if edge.isVertical {
            raw = CGSize(width: thickness ?? sideMinWidth, height: target.height)
        } else {
            raw = CGSize(width: target.width, height: thickness ?? barMinHeight)
        }
        return clamp(raw, for: edge)
    }

    /// 左右取宽度，上下取高度。
    public static func thickness(of size: CGSize, for edge: DockEdge) -> CGFloat {
        edge.isVertical ? size.width : size.height
    }

    public static func clamp(_ size: CGSize, for edge: DockEdge) -> CGSize {
        let minimum = minSize(for: edge)
        return CGSize(width: max(size.width, minimum.width), height: max(size.height, minimum.height))
    }

    public static func clampThickness(_ thickness: CGFloat, for edge: DockEdge) -> CGFloat {
        let minimum = minSize(for: edge)
        return max(thickness, edge.isVertical ? minimum.width : minimum.height)
    }

    private static func place(target: CGRect, edge: DockEdge, size: CGSize) -> CGRect {
        let origin: CGPoint
        switch edge {
        case .left:
            origin = CGPoint(x: target.minX - size.width, y: target.maxY - size.height)
        case .right:
            origin = CGPoint(x: target.maxX, y: target.maxY - size.height)
        case .top:
            origin = CGPoint(x: target.minX, y: target.maxY)
        case .bottom:
            origin = CGPoint(x: target.minX, y: target.minY - size.height)
        }
        return CGRect(origin: origin, size: size)
    }
}

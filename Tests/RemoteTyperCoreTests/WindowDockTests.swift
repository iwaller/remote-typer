import CoreGraphics
import Testing

@testable import RemoteTyperCore

@Suite("贴合远程窗口")
struct WindowDockTests {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let target = CGRect(x: 400, y: 200, width: 700, height: 480)
    let side = WindowDock.defaultSize(for: .left)
    let bar = WindowDock.defaultSize(for: .top)

    @Test("左边空位再大也不拉宽，外缘不贴屏幕")
    func leftKeepsGivenWidth() {
        let frame = WindowDock.frame(target: target, edge: .left, size: side)
        #expect(frame.width == side.width)
        #expect(frame.height == side.height)
        #expect(abs(frame.maxX - target.minX) < 0.5)
        #expect(frame.minX > visible.minX + 1)
        expectOutside(frame, of: target)
    }

    @Test("左边没位置也不改贴右边，允许伸出屏幕")
    func leftStaysLeftWhenOffscreen() {
        let target = CGRect(x: 80, y: 200, width: 700, height: 400)
        let frame = WindowDock.frame(target: target, edge: .left, size: side)
        #expect(frame.width == side.width)
        #expect(abs(frame.maxX - target.minX) < 0.5)
        #expect(frame.minX < visible.minX)
        expectOutside(frame, of: target)
    }

    @Test("右边贴合时左缘贴着目标右缘，宽度按传入值")
    func rightKeepsGivenWidth() {
        let frame = WindowDock.frame(target: target, edge: .right, size: side)
        #expect(frame.width == side.width)
        #expect(abs(frame.minX - target.maxX) < 0.5)
        expectOutside(frame, of: target)
    }

    @Test("上边贴合时宽高按传入值，不拉到目标那么宽")
    func topKeepsGivenSize() {
        let target = CGRect(x: 100, y: 100, width: 900, height: 400)
        let frame = WindowDock.frame(target: target, edge: .top, size: bar)
        #expect(frame.width == bar.width)
        #expect(frame.height == bar.height)
        #expect(abs(frame.minY - target.maxY) < 0.5)
        #expect(frame.maxX < target.maxX)
        expectOutside(frame, of: target)
    }

    @Test("下边贴合时上缘贴着目标下缘")
    func bottomKeepsGivenSize() {
        let target = CGRect(x: 100, y: 400, width: 900, height: 300)
        let frame = WindowDock.frame(target: target, edge: .bottom, size: bar)
        #expect(abs(frame.maxY - target.minY) < 0.5)
        #expect(frame.height == bar.height)
        expectOutside(frame, of: target)
    }

    @Test("下边没位置也不改贴上边，允许伸出屏幕")
    func bottomStaysBottomWhenOffscreen() {
        let target = CGRect(x: 100, y: 40, width: 600, height: 300)
        let frame = WindowDock.frame(target: target, edge: .bottom, size: bar)
        #expect(frame.height == bar.height)
        #expect(abs(frame.maxY - target.minY) < 0.5)
        #expect(frame.minY < visible.minY)
        expectOutside(frame, of: target)
    }

    @Test("传入更宽的尺寸时仍贴所选边")
    func usesCustomWidth() {
        let size = CGSize(width: 420, height: 360)
        let frame = WindowDock.frame(target: target, edge: .left, size: size)
        #expect(frame.width == 420)
        #expect(frame.height == 360)
        #expect(abs(frame.maxX - target.minX) < 0.5)
    }

    @Test("小于下限时抬到最小尺寸")
    func clampsBelowMinimum() {
        let size = CGSize(width: 40, height: 40)
        let frame = WindowDock.frame(target: target, edge: .right, size: size)
        #expect(frame.width == WindowDock.sideMinWidth)
        #expect(frame.height == WindowDock.sideMinHeight)
        #expect(abs(frame.minX - target.maxX) < 0.5)
    }

    @Test("左右贴边时可以伸出屏幕上下，不拉回屏幕里")
    func sideMayLeaveVertically() {
        let target = CGRect(x: 400, y: 20, width: 400, height: 200)
        let size = CGSize(width: 300, height: 400)
        let frame = WindowDock.frame(target: target, edge: .right, size: size)
        #expect(abs(frame.minX - target.maxX) < 0.5)
        #expect(frame.minY < 0)
        #expect(abs(frame.maxY - target.maxY) < 0.5)
    }

    @Test("没调整过时，左右用最小宽度并跟目标一样高，上下用最小高度并跟目标一样宽")
    func fittingSizeFollowsTarget() {
        let target = CGRect(x: 10, y: 10, width: 800, height: 600)
        let side = WindowDock.fittingSize(for: .left, target: target)
        #expect(side.width == WindowDock.sideMinWidth)
        #expect(side.height == 600)
        let bar = WindowDock.fittingSize(for: .top, target: target)
        #expect(bar.width == 800)
        #expect(bar.height == WindowDock.barMinHeight)
    }

    @Test("记住厚度后，沿会话的长度仍跟着会话窗口变")
    func rememberedThicknessFollowsSessionLength() {
        let wide = CGRect(x: 10, y: 10, width: 1419, height: 800)
        let narrow = CGRect(x: 10, y: 10, width: 1138, height: 700)
        let bar = WindowDock.size(for: .top, target: narrow, thickness: 94)
        #expect(bar.width == 1138)
        #expect(bar.height == 94)
        let side = WindowDock.size(for: .left, target: wide, thickness: 160)
        #expect(side.width == 160)
        #expect(side.height == 800)
    }

    private func expectOutside(_ frame: CGRect, of target: CGRect) {
        let overlap = frame.intersection(target)
        #expect(overlap.isNull || overlap.isEmpty || overlap.width * overlap.height < 1)
    }
}

import AppKit

/// 在 `screencapture -i` 期间记下鼠标按下/松开的位置，用来把贴图放回原处。
///
/// screencapture 只交出图片文件，不返回选区坐标。全局鼠标事件监听（addGlobalMonitorForEvents）
/// 实测在系统截图层上收不到任何事件，所以改成轮询鼠标按键状态——读的是硬件状态，
/// 不经事件分发，截图层吞不掉，也不需要辅助功能权限。
final class SelectionTracker {
    struct Result {
        var down: NSPoint?
        var up: NSPoint?
    }

    private var timer: Timer?
    private var wasDown = false
    private var result = Result()

    /// 必须在主线程调用（计时器挂在主 RunLoop 上）
    func start() {
        // 从菜单栏点进来时按键可能还没松开，以当前状态为起点，避免把那次松开当成选区终点
        wasDown = Self.isLeftButtonDown
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() -> Result {
        timer?.invalidate()
        timer = nil
        // 轮询没赶上松开那一下（理论上 screencapture 写文件比这慢得多），就用当前位置兜底
        if result.down != nil, result.up == nil { result.up = NSEvent.mouseLocation }
        return result
    }

    private func poll() {
        let isDown = Self.isLeftButtonDown
        guard isDown != wasDown else { return }
        wasDown = isDown
        let location = NSEvent.mouseLocation
        if isDown {
            result = Result(down: location, up: nil)
        } else {
            result.up = location
        }
    }

    private static var isLeftButtonDown: Bool { NSEvent.pressedMouseButtons & 1 != 0 }
}

enum PinPlacement {
    /// 按下到松开移动不到这么多，视为点击（窗口截图模式），不是拖框
    static let dragThreshold: CGFloat = 4

    /// 算贴图窗口的位置。坐标都是全局 Cocoa 坐标（左下原点）。
    ///
    /// 拖框时以**松开点**为锚、用截图尺寸反推另一角，而不直接用按下点：
    /// 框选中按住空格可以平移选区，那时按下点已经不是选区的角了，松开点永远是。
    /// 截图尺寸以图片为准——系统会把选区取整到像素，和鼠标坐标差 1～2 点。
    ///
    /// 拿不到拖框（点选窗口、或没记到鼠标）时，以 fallback 为中心摆放并收进屏幕内。
    static func frame(
        imageSize: NSSize, down: NSPoint?, up: NSPoint?, fallback: NSPoint, screenFrame: NSRect?
    ) -> NSRect {
        let w = imageSize.width, h = imageSize.height

        if let down, let up,
           abs(up.x - down.x) >= dragThreshold || abs(up.y - down.y) >= dragThreshold {
            let x = up.x >= down.x ? up.x - w : up.x
            let y = up.y >= down.y ? up.y - h : up.y
            return NSRect(x: x, y: y, width: w, height: h)
        }

        let center = up ?? fallback
        var rect = NSRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        if let screen = screenFrame {
            rect.origin.x = clamp(rect.minX, screen.minX, screen.maxX - w)
            rect.origin.y = clamp(rect.minY, screen.minY, screen.maxY - h)
        }
        return rect
    }

    /// 比屏幕还大时贴左/下边，保证至少左下角可见
    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        max(low, min(value, high))
    }
}

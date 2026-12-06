import CoreGraphics

/// 截图选区的 8 个调节手柄（四角 + 四边中点，Cocoa 坐标 y 朝上）
enum SelectionHandle: CaseIterable, Equatable {
    case topLeft, top, topRight
    case left, right
    case bottomLeft, bottom, bottomRight

    static let corners: [SelectionHandle] = [.topLeft, .topRight, .bottomLeft, .bottomRight]
    static let edges: [SelectionHandle] = [.top, .bottom, .left, .right]

    func point(of rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .top: return CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.minY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
        }
    }

    var affectsLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    var affectsRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    var affectsTop: Bool { self == .topLeft || self == .top || self == .topRight }
    var affectsBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
}

/// 鼠标在选区上的命中部位
enum SelectionHitZone: Equatable {
    case handle(SelectionHandle)
    case inside
    case outside
}

/// 截图选区的纯几何逻辑（创建、命中、8 方向缩放、平移、微调、像素裁切），不依赖视图状态，便于单测。
enum CaptureSelection {
    /// 首次拖框小于此尺寸视为误点，不形成选区
    static let minimumCreateSize: CGFloat = 4
    /// 调节大小时允许缩到的最小边长，保证始终可点击、可裁切
    static let minimumResizeSize: CGFloat = 10

    /// 从起点和终点规整并限制在屏幕边界内（整点对齐，描边清晰）
    static func make(from a: CGPoint, to b: CGPoint, in bounds: CGRect) -> CGRect {
        let ax = clamp(a.x, bounds.minX, bounds.maxX)
        let ay = clamp(a.y, bounds.minY, bounds.maxY)
        let bx = clamp(b.x, bounds.minX, bounds.maxX)
        let by = clamp(b.y, bounds.minY, bounds.maxY)
        let minX = min(ax, bx).rounded()
        let maxX = max(ax, bx).rounded()
        let minY = min(ay, by).rounded()
        let maxY = max(ay, by).rounded()
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 选区是否达到有效尺寸
    static func isValid(_ rect: CGRect) -> Bool {
        rect.width >= minimumCreateSize && rect.height >= minimumCreateSize
    }

    /// 命中测试：四角手柄优先 → 四边（整条边线都可拖） → 选区内部 → 外部
    static func hitTest(
        _ rect: CGRect, at point: CGPoint, handleReach: CGFloat = 7, edgeBand: CGFloat = 5
    ) -> SelectionHitZone {
        for corner in SelectionHandle.corners {
            let c = corner.point(of: rect)
            if abs(point.x - c.x) <= handleReach && abs(point.y - c.y) <= handleReach {
                return .handle(corner)
            }
        }
        // 四条边线上任意位置都能拖，比只能瞄准中点小方块省力得多
        if point.y >= rect.minY - edgeBand && point.y <= rect.maxY + edgeBand {
            if abs(point.x - rect.minX) <= edgeBand { return .handle(.left) }
            if abs(point.x - rect.maxX) <= edgeBand { return .handle(.right) }
        }
        if point.x >= rect.minX - edgeBand && point.x <= rect.maxX + edgeBand {
            if abs(point.y - rect.maxY) <= edgeBand { return .handle(.top) }
            if abs(point.y - rect.minY) <= edgeBand { return .handle(.bottom) }
        }
        if rect.contains(point) { return .inside }
        return .outside
    }

    /// 拖动某个手柄/边调节选区大小。用位移 delta 而非绝对坐标，避免按在边线偏移处时跳动。
    static func resized(
        from initial: CGRect, handle: SelectionHandle, delta: CGVector, in bounds: CGRect
    ) -> CGRect {
        let minSize = min(minimumResizeSize, bounds.width, bounds.height)
        var left = initial.minX
        var right = initial.maxX
        var bottom = initial.minY
        var top = initial.maxY

        if handle.affectsLeft {
            left = clamp((initial.minX + delta.dx).rounded(), bounds.minX, right - minSize)
        }
        if handle.affectsRight {
            right = clamp((initial.maxX + delta.dx).rounded(), left + minSize, bounds.maxX)
        }
        if handle.affectsBottom {
            bottom = clamp((initial.minY + delta.dy).rounded(), bounds.minY, top - minSize)
        }
        if handle.affectsTop {
            top = clamp((initial.maxY + delta.dy).rounded(), bottom + minSize, bounds.maxY)
        }

        return CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
    }

    /// 整体平移选区，尺寸不变，限制在屏幕边界内
    static func moved(from initial: CGRect, delta: CGVector, in bounds: CGRect) -> CGRect {
        let maxX = max(bounds.minX, bounds.maxX - initial.width)
        let maxY = max(bounds.minY, bounds.maxY - initial.height)
        let x = clamp((initial.minX + delta.dx).rounded(), bounds.minX, maxX)
        let y = clamp((initial.minY + delta.dy).rounded(), bounds.minY, maxY)
        return CGRect(x: x, y: y, width: initial.width, height: initial.height)
    }

    /// 把选区（Cocoa 坐标，左下原点、点单位）换算成 CGImage.cropping(to:) 的像素矩形（左上原点）
    static func pixelCropRect(
        selection: CGRect, screenSize: CGSize, imageWidth: Int, imageHeight: Int
    ) -> CGRect {
        guard screenSize.width > 0, screenSize.height > 0, imageWidth > 0, imageHeight > 0 else {
            return .zero
        }
        let scaleX = CGFloat(imageWidth) / screenSize.width
        let scaleY = CGFloat(imageHeight) / screenSize.height
        let x = (selection.minX * scaleX).rounded()
        let y = ((screenSize.height - selection.maxY) * scaleY).rounded()
        let width = (selection.width * scaleX).rounded()
        let height = (selection.height * scaleY).rounded()
        let imageBounds = CGRect(x: 0, y: 0, width: CGFloat(imageWidth), height: CGFloat(imageHeight))
        return CGRect(x: x, y: y, width: width, height: height).intersection(imageBounds)
    }

    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        max(low, min(value, high))
    }
}

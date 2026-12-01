import AppKit

/// 第一版固定样式：红色、固定线宽和字号。
enum AnnotationStyle {
    static let color = NSColor.systemRed
    static let lineWidth: CGFloat = 3
    static let fontSize: CGFloat = 18

    static func font(scale: CGFloat = 1) -> NSFont {
        .systemFont(ofSize: fontSize * scale, weight: .semibold)
    }

    static var textAttributes: [NSAttributedString.Key: Any] {
        [.font: font(), .foregroundColor: color]
    }
}

enum AnnotationRenderer {
    /// 画到当前 NSGraphicsContext。调用方负责把坐标系换成图像点坐标。
    static func draw(_ items: [Annotation]) {
        items.forEach(draw)
    }

    static func draw(_ annotation: Annotation) {
        AnnotationStyle.color.setStroke()
        AnnotationStyle.color.setFill()

        switch annotation {
        case .rectangle(let rect):
            stroke(NSBezierPath(rect: rect))
        case .ellipse(let rect):
            stroke(NSBezierPath(ovalIn: rect))
        case .arrow(let from, let to):
            drawArrow(from: from, to: to)
        case .text(let string, let origin):
            let text = string as NSString
            let size = text.size(withAttributes: AnnotationStyle.textAttributes)
            // origin 是左上角；非翻转坐标系里 draw(at:) 要的是左下角
            text.draw(
                at: NSPoint(x: origin.x, y: origin.y - size.height),
                withAttributes: AnnotationStyle.textAttributes
            )
        }
    }

    private static func stroke(_ path: NSBezierPath) {
        path.lineWidth = AnnotationStyle.lineWidth
        path.lineJoinStyle = .round
        path.stroke()
    }

    private static func drawArrow(from: CGPoint, to: CGPoint) {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = hypot(dx, dy)
        guard length > 0 else { return }

        let width = AnnotationStyle.lineWidth
        // 箭头头部随线宽走，但不超过全长的 60%，短箭头不至于全是头
        let headLength = min(max(width * 5, 14), length * 0.6)
        let headHalfWidth = headLength * 0.5
        let ux = dx / length, uy = dy / length
        let base = CGPoint(x: to.x - ux * headLength, y: to.y - uy * headLength)

        // 杆子只画到头部底边：画到尖端的话圆头线帽会从三角形尖上戳出来
        let shaft = NSBezierPath()
        shaft.move(to: from)
        shaft.line(to: base)
        shaft.lineWidth = width
        shaft.lineCapStyle = .round
        shaft.stroke()

        let head = NSBezierPath()
        head.move(to: to)
        head.line(to: CGPoint(x: base.x - uy * headHalfWidth, y: base.y + ux * headHalfWidth))
        head.line(to: CGPoint(x: base.x + uy * headHalfWidth, y: base.y - ux * headHalfWidth))
        head.close()
        head.fill()
    }

    /// 按原图分辨率合成「截图 + 标注」，用于复制和保存。
    /// - Parameter pointSize: 原图的点尺寸（像素 ÷ 截图时屏幕的缩放比）
    static func composite(image: CGImage, pointSize: NSSize, items: [Annotation]) -> CGImage? {
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard let colorSpace,
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !items.isEmpty else { return context.makeImage() }

        let scale = CGFloat(image.width) / pointSize.width
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw(items)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}

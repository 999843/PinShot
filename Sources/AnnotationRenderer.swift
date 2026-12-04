import AppKit

extension AnnotationColor {
    /// 固定的 sRGB 值，不随浅色/深色模式变：屏幕上看到的和导出的图必须是同一个颜色
    var nsColor: NSColor {
        switch self {
        case .red: return NSColor(srgbRed: 1, green: 0.231, blue: 0.188, alpha: 1)    // #FF3B30
        case .yellow: return NSColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1)        // #FFCC00
        case .green: return NSColor(srgbRed: 0.204, green: 0.78, blue: 0.349, alpha: 1) // #34C759
        case .blue: return NSColor(srgbRed: 0, green: 0.478, blue: 1, alpha: 1)        // #007AFF
        case .black: return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        case .white: return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        }
    }
}

/// 线宽和字号固定，颜色由每个标注自带。
enum AnnotationStyle {
    static let lineWidth: CGFloat = 3
    static func font(size: CGFloat = Annotation.defaultFontSize, scale: CGFloat = 1) -> NSFont {
        .systemFont(ofSize: size * scale, weight: .semibold)
    }

    static func textAttributes(_ color: AnnotationColor, size: CGFloat) -> [NSAttributedString.Key: Any] {
        [.font: font(size: size), .foregroundColor: color.nsColor]
    }
}

enum AnnotationRenderer {
    /// 画到当前 NSGraphicsContext。调用方负责把坐标系换成图像点坐标。
    static func draw(_ items: [StyledAnnotation]) {
        for item in items { draw(item.shape, color: item.color) }
    }

    static func draw(_ shape: Annotation, color: AnnotationColor) {
        color.nsColor.setStroke()
        color.nsColor.setFill()

        switch shape {
        case .rectangle(let rect):
            stroke(NSBezierPath(rect: rect))
        case .ellipse(let rect):
            stroke(NSBezierPath(ovalIn: rect))
        case .arrow(let from, let to):
            drawArrow(from: from, to: to)
        case .text(let string, let origin, let fontSize):
            let text = string as NSString
            let attributes = AnnotationStyle.textAttributes(color, size: fontSize)
            let size = text.size(withAttributes: attributes)
            // origin 是左上角；非翻转坐标系里 draw(at:) 要的是左下角
            text.draw(
                at: NSPoint(x: origin.x, y: origin.y - size.height),
                withAttributes: attributes
            )
        }
    }

    /// 文字标注占的矩形（图像点坐标）
    static func textBounds(_ string: String, origin: CGPoint, fontSize: CGFloat) -> CGRect {
        let size = (string as NSString).size(withAttributes: [.font: AnnotationStyle.font(size: fontSize)])
        return CGRect(x: origin.x, y: origin.y - size.height, width: size.width, height: size.height)
    }

    /// 点中了哪个标注：后画的在上面，从后往前找。tolerance 是图像点坐标下的容差
    static func hitTest(_ items: [StyledAnnotation], at p: CGPoint, tolerance: CGFloat) -> Int? {
        items.indices.reversed().first { index in
            let shape = items[index].shape
            if case .text(let string, let origin, let fontSize) = shape {
                return textBounds(string, origin: origin, fontSize: fontSize).insetBy(dx: -tolerance, dy: -tolerance).contains(p)
            }
            return shape.strokeContains(p, tolerance: tolerance)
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
    static func composite(image: CGImage, pointSize: NSSize, items: [StyledAnnotation]) -> CGImage? {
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

import CoreGraphics

/// 标注工具。nil 表示「不画」：此时左键拖动是移动贴图。
enum AnnotationTool: CaseIterable {
    case rectangle, ellipse, arrow, text
}

/// 一个标注。坐标一律是**图像点坐标**（原图 1x 尺寸、左下原点），与贴图缩放无关：
/// 缩放只改变显示，导出时按原图分辨率重画，标注不会糊。
enum Annotation: Equatable {
    case rectangle(CGRect)
    case ellipse(CGRect)
    case arrow(from: CGPoint, to: CGPoint)
    /// origin 是文字框左上角
    case text(String, origin: CGPoint)

    /// 小于这个尺寸的拖拽当作误点，不生成标注
    static let minimumSize: CGFloat = 3

    /// 由一次拖拽生成形状；拖得太短返回 nil。文字不走拖拽，恒为 nil。
    static func shape(_ tool: AnnotationTool, from a: CGPoint, to b: CGPoint) -> Annotation? {
        switch tool {
        case .rectangle, .ellipse:
            let rect = CGRect(
                x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)
            )
            guard rect.width >= minimumSize, rect.height >= minimumSize else { return nil }
            return tool == .rectangle ? .rectangle(rect) : .ellipse(rect)
        case .arrow:
            guard hypot(b.x - a.x, b.y - a.y) >= minimumSize * 2 else { return nil }
            return .arrow(from: a, to: b)
        case .text:
            return nil
        }
    }
}

/// 一张贴图上的全部标注 + 撤销/恢复。纯值类型，不碰 AppKit，可直接单测。
struct AnnotationDocument {
    private(set) var items: [Annotation] = []
    private var past: [[Annotation]] = []
    private var future: [[Annotation]] = []

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func add(_ annotation: Annotation) {
        commit(items + [annotation])
    }

    mutating func undo() {
        guard let previous = past.popLast() else { return }
        future.append(items)
        items = previous
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(items)
        items = next
    }

    /// 任何新操作都会清空「恢复」栈，和所有编辑器一致
    private mutating func commit(_ newItems: [Annotation]) {
        past.append(items)
        items = newItems
        future.removeAll()
    }
}

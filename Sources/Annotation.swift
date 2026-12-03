import CoreGraphics

/// 标注工具。nil 表示「不画」：此时左键拖动是移动贴图。
enum AnnotationTool: CaseIterable {
    case rectangle, ellipse, arrow, text
}

/// 标注颜色。工具条上的六个色块，新贴图默认红色。
enum AnnotationColor: CaseIterable {
    case red, yellow, green, blue, black, white

    var title: String {
        switch self {
        case .red: return "红色"
        case .yellow: return "黄色"
        case .green: return "绿色"
        case .blue: return "蓝色"
        case .black: return "黑色"
        case .white: return "白色"
        }
    }
}

/// 一个标注的形状。坐标一律是**图像点坐标**（原图 1x 尺寸、左下原点），与贴图缩放无关：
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

/// 带颜色的标注：形状 + 画它时选的颜色。改颜色只影响之后画的，已画的不变。
struct StyledAnnotation: Equatable {
    var shape: Annotation
    var color: AnnotationColor
}

/// 一张贴图上的全部标注 + 撤销/恢复。纯值类型，不碰 AppKit，可直接单测。
struct AnnotationDocument {
    private(set) var items: [StyledAnnotation] = []
    private var past: [[StyledAnnotation]] = []
    private var future: [[StyledAnnotation]] = []

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func add(_ shape: Annotation, color: AnnotationColor = .red) {
        commit(items + [StyledAnnotation(shape: shape, color: color)])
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
    private mutating func commit(_ newItems: [StyledAnnotation]) {
        past.append(items)
        items = newItems
        future.removeAll()
    }
}

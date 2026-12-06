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
    /// origin 是文字框左上角；fontSize 是图像点坐标下的字号，拖四个角缩放改的就是它
    case text(String, origin: CGPoint, fontSize: CGFloat = 18)

    /// 新写文字的默认字号
    static let defaultFontSize: CGFloat = 18
    /// 拖角缩放的字号范围
    static let fontSizeRange: ClosedRange<CGFloat> = 8...200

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

extension Annotation {
    /// 整体平移（拖动已有标注用）
    func offsetBy(dx: CGFloat, dy: CGFloat) -> Annotation {
        switch self {
        case .rectangle(let rect): return .rectangle(rect.offsetBy(dx: dx, dy: dy))
        case .ellipse(let rect): return .ellipse(rect.offsetBy(dx: dx, dy: dy))
        case .arrow(let from, let to):
            return .arrow(
                from: CGPoint(x: from.x + dx, y: from.y + dy), to: CGPoint(x: to.x + dx, y: to.y + dy))
        case .text(let string, let origin, let fontSize):
            return .text(string, origin: CGPoint(x: origin.x + dx, y: origin.y + dy), fontSize: fontSize)
        }
    }

    /// 点是否落在形状的线条上（矩形、椭圆只认边线，不认内部：大框里面还要能拖动贴图、画别的）。
    /// 文字的外框依赖字体度量，由 `AnnotationRenderer` 处理，这里恒为 false。
    func strokeContains(_ p: CGPoint, tolerance t: CGFloat) -> Bool {
        switch self {
        case .rectangle(let rect):
            let outer = rect.insetBy(dx: -t, dy: -t)
            let inner = rect.insetBy(dx: t, dy: t)
            return outer.contains(p) && (inner.isNull || inner.isEmpty || !inner.contains(p))
        case .ellipse(let rect):
            // 用「归一化半径」近似到边线的距离：外扩 t 的椭圆内、内缩 t 的椭圆外
            func normalized(_ inset: CGFloat) -> CGFloat? {
                let a = rect.width / 2 + inset, b = rect.height / 2 + inset
                guard a > 0, b > 0 else { return nil }
                let x = (p.x - rect.midX) / a, y = (p.y - rect.midY) / b
                return x * x + y * y
            }
            guard let outer = normalized(t), outer <= 1 else { return false }
            guard let inner = normalized(-t) else { return true }
            return inner >= 1
        case .arrow(let from, let to):
            return Self.distance(from: p, toSegment: from, to) <= t
        case .text:
            return false
        }
    }

    private static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let u = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + u * dx), p.y - (a.y + u * dy))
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

    /// 替换某个标注（拖动、改文字），算一步撤销
    mutating func replace(at index: Int, with item: StyledAnnotation) {
        guard items.indices.contains(index), items[index] != item else { return }
        var newItems = items
        newItems[index] = item
        commit(newItems)
    }

    /// 删除某个标注（文字改成空），算一步撤销
    mutating func remove(at index: Int) {
        guard items.indices.contains(index) else { return }
        var newItems = items
        newItems.remove(at: index)
        commit(newItems)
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

    /// 整体平移所有标注及撤销/恢复栈（截图选区裁切为贴图时，把屏幕坐标换算成裁切图本地坐标）
    func offsetBy(dx: CGFloat, dy: CGFloat) -> AnnotationDocument {
        func shift(_ list: [StyledAnnotation]) -> [StyledAnnotation] {
            list.map { StyledAnnotation(shape: $0.shape.offsetBy(dx: dx, dy: dy), color: $0.color) }
        }
        var copy = AnnotationDocument()
        copy.items = shift(items)
        copy.past = past.map(shift)
        copy.future = future.map(shift)
        return copy
    }

    /// 任何新操作都会清空「恢复」栈，和所有编辑器一致
    private mutating func commit(_ newItems: [StyledAnnotation]) {
        past.append(items)
        items = newItems
        future.removeAll()
    }
}

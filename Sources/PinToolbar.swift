import AppKit

/// 贴图下方的标注工具条。作为贴图窗口的子窗口，跟着贴图一起移动。
final class PinToolbar: NSObject {
    enum Action: Equatable {
        case tool(AnnotationTool), color(AnnotationColor), undo, redo, recognize, copy, save, close
    }

    var onAction: ((Action) -> Void)?
    let window: NSWindow

    private var actions: [ObjectIdentifier: Action] = [:]
    private var toolButtons: [AnnotationTool: ToolbarButton] = [:]
    private var undoButton: ToolbarButton?
    private var redoButton: ToolbarButton?
    private var colorButton: ToolbarButton?
    private(set) var selectedColor: AnnotationColor = .red

    override init() {
        window = ToolbarWindow(
            contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false
        )
        super.init()
        build()
    }

    func setSelectedTool(_ tool: AnnotationTool?) {
        for (candidate, button) in toolButtons {
            button.isSelectedTool = candidate == tool
        }
    }

    func setColor(_ color: AnnotationColor) {
        selectedColor = color
        colorButton?.swatch = color.nsColor
    }

    /// 从颜色菜单选了一种颜色（测试直接调它，不弹菜单）
    func chooseColor(_ color: AnnotationColor) {
        setColor(color)
        onAction?(.color(color))
    }

    func setUndoState(canUndo: Bool, canRedo: Bool) {
        undoButton?.isEnabled = canUndo
        redoButton?.isEnabled = canRedo
    }

    // MARK: - 构建

    private func build() {
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.isReleasedWhenClosed = false

        let background = ToolbarBackground()

        var views: [NSView] = []
        let tools: [(AnnotationTool, String, String)] = [
            (.rectangle, "rectangle", "矩形"),
            (.ellipse, "circle", "椭圆"),
            (.arrow, "arrow.up.right", "箭头"),
            (.text, "character", "文字"),
        ]
        for (tool, symbol, tip) in tools {
            let button = makeButton(symbol, tip, .tool(tool))
            toolButtons[tool] = button
            views.append(button)
        }
        let color = ToolbarButton(symbol: "paintbrush.pointed", accessibility: "颜色")
        color.swatch = selectedColor.nsColor
        color.toolTip = "颜色"
        color.target = self
        color.action = #selector(showColorMenu(_:))
        colorButton = color
        views.append(color)

        views.append(ToolbarSeparator())
        let undo = makeButton("arrow.uturn.backward", "撤销 ⌘Z", .undo)
        let redo = makeButton("arrow.uturn.forward", "恢复 ⌘⇧Z", .redo)
        undoButton = undo
        redoButton = redo
        views += [undo, redo, ToolbarSeparator()]
        views += [
            makeButton("text.viewfinder", "取字：识别图中文字", .recognize),
            makeButton("doc.on.doc", "复制并关闭 ⌘C / ↩", .copy),
            makeButton("square.and.arrow.down", "保存 ⌘S", .save),
            ToolbarSeparator(),
            makeButton("xmark", "关闭 Esc", .close),
        ]

        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // 分隔线两侧多留一点，分组更清楚
        for view in views where view is ToolbarSeparator {
            stack.setCustomSpacing(6, after: view)
            if let index = views.firstIndex(of: view), index > 0 {
                stack.setCustomSpacing(6, after: views[index - 1])
            }
        }
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
        ])

        window.contentView = background
        window.setContentSize(stack.fittingSize)
        window.invalidateShadow() // 透明窗口的阴影按内容形状算，尺寸定了再刷新
        setSelectedTool(nil)
    }

    private func makeButton(_ symbol: String, _ tip: String, _ action: Action) -> ToolbarButton {
        let button = ToolbarButton(symbol: symbol, accessibility: tip)
        button.target = self
        button.action = #selector(clicked(_:))
        button.toolTip = tip
        actions[ObjectIdentifier(button)] = action
        return button
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let action = actions[ObjectIdentifier(sender)] else { return }
        onAction?(action)
    }

    // MARK: - 颜色菜单

    @objc private func showColorMenu(_ sender: NSButton) {
        let menu = NSMenu()
        for (index, color) in AnnotationColor.allCases.enumerated() {
            let item = NSMenuItem(title: color.title, action: #selector(colorPicked(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.image = Self.swatchImage(color.nsColor)
            item.state = color == selectedColor ? .on : .off
            menu.addItem(item)
        }
        // 菜单左上角贴着按钮下沿弹出（非翻转坐标，按钮下方是负 y）
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: sender)
    }

    @objc private func colorPicked(_ sender: NSMenuItem) {
        let all = AnnotationColor.allCases
        guard all.indices.contains(sender.tag) else { return }
        chooseColor(all[sender.tag])
    }

    /// 菜单里的色块：实心圆 + 一圈淡描边，白色在浅色菜单上也看得见
    private static func swatchImage(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            color.setFill()
            circle.fill()
            NSColor.labelColor.withAlphaComponent(0.25).setStroke()
            circle.lineWidth = 1
            circle.stroke()
            return true
        }
    }
}

/// 工具条不抢键盘焦点：键盘事件（Esc、⌘Z、空格）必须留在贴图上
private final class ToolbarWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 毛玻璃底 + 大圆角 + 一圈细描边（浅色背景上不描边会糊成一片）
///
/// 圆角必须用 maskImage：毛玻璃由窗口服务器合成，不吃 layer 的 cornerRadius / masksToBounds，
/// 那样只裁掉了按钮，背景板和窗口阴影仍是方的。maskImage 同时决定了透明窗口的阴影形状。
private final class ToolbarBackground: NSVisualEffectView {
    static let radius: CGFloat = 10

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .popover
        state = .active
        blendingMode = .behindWindow
        maskImage = Self.roundedMask(radius: Self.radius)

        let border = ToolbarBorder()
        border.autoresizingMask = [.width, .height]
        border.frame = bounds
        addSubview(border)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 九宫格圆角遮罩：四角按 capInsets 保持不变，中间拉伸，任意尺寸都适用
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// 描边单独画：layer 的 borderWidth 是沿方形边界画的，被圆角遮罩一裁，四个角会缺一截
private final class ToolbarBorder: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let radius = ToolbarBackground.radius
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        path.lineWidth = 1
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        path.stroke()
    }

    // 纯装饰，不拦截点击
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class ToolbarSeparator: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 1),
            heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // separatorColor 在毛玻璃上几乎透明，看不出分组，用带透明度的 labelColor
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.18).setFill()
        bounds.fill()
    }
}

/// 自绘的工具条按钮：统一图标规格，带悬停 / 按下 / 选中三种状态。
/// 系统无边框 NSButton 没有悬停反馈，选中态也只能靠改色，看着像一排静态图片。
final class ToolbarButton: NSButton {
    var isSelectedTool = false {
        didSet { if isSelectedTool != oldValue { needsDisplay = true } }
    }

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    /// 设了就在图标下面画一条这个颜色的色条（颜色按钮），图标相应上移
    var swatch: NSColor? {
        didSet { needsDisplay = true }
    }

    private let symbol: NSImage?
    private var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }
    private var trackingArea: NSTrackingArea?

    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
    private static let height: CGFloat = 28

    init(symbol name: String, accessibility: String) {
        symbol = NSImage(systemSymbolName: name, accessibilityDescription: accessibility)?
            .withSymbolConfiguration(Self.symbolConfig)
        super.init(frame: .zero)
        self.title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 30),
            heightAnchor.constraint(equalToConstant: Self.height),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        if isSelectedTool {
            NSColor.controlAccentColor.setFill()
            shape.fill()
        } else if isEnabled, isHighlighted {
            NSColor.labelColor.withAlphaComponent(0.16).setFill()
            shape.fill()
        } else if isEnabled, isHovered {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            shape.fill()
        }

        let tint: NSColor = !isEnabled ? .tertiaryLabelColor
            : isSelectedTool ? .white : .labelColor

        // 有色条时图标往上让出位置，图标 + 色条整体居中。NSButton 是翻转坐标（y 朝下）
        let lift: CGFloat = swatch == nil ? 0 : (isFlipped ? -2 : 2)
        if let symbol {
            let size = symbol.size
            drawTinted(symbol, in: NSRect(
                x: ((bounds.width - size.width) / 2).rounded(),
                y: ((bounds.height - size.height) / 2 + lift).rounded(),
                width: size.width, height: size.height), color: tint)
        }

        if let swatch {
            let bar = NSBezierPath(
                roundedRect: NSRect(
                    x: ((bounds.width - 14) / 2).rounded(), y: isFlipped ? bounds.height - 7 : 4,
                    width: 14, height: 3),
                xRadius: 1.5, yRadius: 1.5)
            swatch.setFill()
            bar.fill()
            // 淡描边让白色色条在浅色毛玻璃上也有边界
            NSColor.labelColor.withAlphaComponent(0.2).setStroke()
            bar.lineWidth = 0.5
            bar.stroke()
        }
    }

    /// SF Symbol 是模板图，直接画出来是黑的；先画形状再用 sourceAtop 填色
    private func drawTinted(_ image: NSImage, in rect: NSRect, color: NSColor) {
        let tinted = NSImage(size: image.size, flipped: false) { bounds in
            image.draw(in: bounds)
            color.set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: rect)
    }
}

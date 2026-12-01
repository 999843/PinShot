import AppKit

/// 贴图下方的标注工具条。作为贴图窗口的子窗口，跟着贴图一起移动。
final class PinToolbar: NSObject {
    enum Action: Equatable {
        case tool(AnnotationTool), undo, redo, recognize, copy, save, close
    }

    var onAction: ((Action) -> Void)?
    let window: NSWindow

    private var actions: [ObjectIdentifier: Action] = [:]
    private var toolButtons: [AnnotationTool: ToolbarButton] = [:]
    private var undoButton: ToolbarButton?
    private var redoButton: ToolbarButton?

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
        views.append(ToolbarSeparator())
        let undo = makeButton("arrow.uturn.backward", "撤销 ⌘Z", .undo)
        let redo = makeButton("arrow.uturn.forward", "恢复 ⌘⇧Z", .redo)
        undoButton = undo
        redoButton = redo
        views += [undo, redo, ToolbarSeparator()]
        views += [
            makeButton("text.viewfinder", "取字：识别图中文字", .recognize),
            makeButton("doc.on.doc", "复制图片 ⌘C", .copy),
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
}

/// 工具条不抢键盘焦点：键盘事件（Esc、⌘Z、空格）必须留在贴图上
private final class ToolbarWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 毛玻璃底 + 大圆角 + 一圈细描边（浅色背景上不描边会糊成一片）
private final class ToolbarBackground: NSVisualEffectView {
    static let radius: CGFloat = 10

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .popover
        state = .active
        blendingMode = .behindWindow
        wantsLayer = true
        layer?.cornerRadius = Self.radius
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        updateBorder()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // CGColor 不会自己跟着深浅色切换，外观变化时重取
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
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

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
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

        guard let symbol else { return }
        let size = symbol.size
        drawTinted(symbol, in: NSRect(
            x: ((bounds.width - size.width) / 2).rounded(),
            y: ((bounds.height - size.height) / 2).rounded(),
            width: size.width, height: size.height), color: tint)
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

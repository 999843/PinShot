import AppKit

/// 贴图下方的标注工具条。作为贴图窗口的子窗口，跟着贴图一起移动。
final class PinToolbar: NSObject {
    enum Action: Equatable {
        case tool(AnnotationTool), color(AnnotationColor), undo, redo, recognize, pin, copy, save, close
    }

    var onAction: ((Action) -> Void)?
    let window: NSWindow
    /// 颜色面板默认弹出方向：工具条在选区/贴图下方时为 true，在上方时为 false，避免挡住图
    var preferPaletteBelow = true

    private let showPinButton: Bool
    private var actions: [ObjectIdentifier: Action] = [:]
    private var toolButtons: [AnnotationTool: ToolbarButton] = [:]
    private var undoButton: ToolbarButton?
    private var redoButton: ToolbarButton?
    private var colorButton: ToolbarButton?
    private(set) var selectedColor: AnnotationColor = .red
    let palette = ColorPalette()

    init(showPinButton: Bool = false) {
        self.showPinButton = showPinButton
        window = ToolbarWindow(
            contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false
        )
        super.init()
        build()
        palette.onPick = { [weak self] in self?.chooseColor($0) }
    }

    func setWindowLevel(_ level: NSWindow.Level) {
        window.level = level
        palette.window.level = level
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

    /// 从颜色面板选了一种颜色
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
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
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
        color.action = #selector(toggleColorPalette(_:))
        colorButton = color
        views.append(color)

        views.append(ToolbarSeparator())
        let undo = makeButton("arrow.uturn.backward", "撤销 ⌘Z", .undo)
        let redo = makeButton("arrow.uturn.forward", "恢复 ⌘⇧Z", .redo)
        undoButton = undo
        redoButton = redo
        views += [undo, redo, ToolbarSeparator()]
        views.append(makeButton("text.viewfinder", "取字：识别图中文字", .recognize))
        if showPinButton {
            views.append(makeButton("pin", "固定到屏幕 ⌘P", .pin))
        }
        views += [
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
        hidePalette()
        guard let action = actions[ObjectIdentifier(sender)] else { return }
        onAction?(action)
    }

    // MARK: - 颜色面板

    var isPaletteVisible: Bool { palette.window.isVisible }

    @objc private func toggleColorPalette(_ sender: NSButton) {
        if isPaletteVisible {
            hidePalette()
            return
        }
        guard window.parent != nil else { return }
        let anchor = window.convertToScreen(sender.convert(sender.bounds, to: nil))
        palette.show(
            selected: selectedColor, anchor: anchor, toolbar: window, preferBelow: preferPaletteBelow)
    }

    /// 收起颜色面板；本来就没开返回 false
    @discardableResult
    func hidePalette() -> Bool {
        guard isPaletteVisible else { return false }
        palette.hide()
        return true
    }
}

/// 颜色面板：工具条外侧弹出的一排色块，和工具条同款毛玻璃。
/// 不用 NSMenu：菜单没有过渡动画、会盖住工具条，而且列表形式选颜色要多看一眼文字。
final class ColorPalette: NSObject {
    let window: NSWindow
    var onPick: ((AnnotationColor) -> Void)?

    private var swatches: [AnnotationColor: ColorSwatch] = [:]
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?

    override init() {
        window = ToolbarWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false

        let views: [NSView] = AnnotationColor.allCases.map { color in
            let swatch = ColorSwatch(color: color)
            swatch.target = self
            swatch.action = #selector(picked(_:))
            swatches[color] = swatch
            return swatch
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 5, bottom: 4, right: 5)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let background = ToolbarBackground()
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
        ])
        window.contentView = background
        window.setContentSize(stack.fittingSize)
        window.invalidateShadow()
    }

    func show(selected: AnnotationColor, anchor: NSRect, toolbar: NSWindow, preferBelow: Bool) {
        for (color, swatch) in swatches { swatch.isSelectedColor = color == selected }

        let size = window.frame.size
        let gap: CGFloat = 6
        let screenObj = toolbar.screen ?? NSScreen.main
        let screen = (toolbar.level.rawValue >= NSWindow.Level.screenSaver.rawValue
            ? screenObj?.frame : screenObj?.visibleFrame) ?? toolbar.frame
        let belowY = toolbar.frame.minY - gap - size.height
        let aboveY = toolbar.frame.maxY + gap
        let fitsBelow = belowY >= screen.minY
        let fitsAbove = aboveY + size.height <= screen.maxY
        let below = preferBelow ? (fitsBelow || !fitsAbove) : !(fitsAbove || !fitsBelow)
        let x = max(screen.minX, min(anchor.midX - size.width / 2, screen.maxX - size.width))
        let target = NSRect(origin: NSPoint(x: x.rounded(), y: below ? belowY : aboveY), size: size)

        // 从工具条方向滑出 4pt + 淡入，0.12s 足够轻快又能看出来源
        let slide: CGFloat = below ? 4 : -4
        window.setFrame(target.offsetBy(dx: 0, dy: slide), display: false)
        window.alphaValue = 0
        toolbar.addChildWindow(window, ordered: .above)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
            window.animator().setFrame(target, display: true)
        }
        startWatchingOutsideClicks(toolbar: toolbar)
    }

    func hide() {
        stopWatchingOutsideClicks()
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
    }

    @objc private func picked(_ sender: ColorSwatch) {
        hide()
        onPick?(sender.color)
    }

    /// 点面板以外的地方（贴图、别的 App）就收起。工具条上的点击放行，由按钮自己处理（颜色按钮是开关）
    private func startWatchingOutsideClicks(toolbar: NSWindow) {
        stopWatchingOutsideClicks()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self, weak toolbar] event in
            guard let self else { return event }
            if event.window !== self.window, event.window !== toolbar { self.hide() }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.hide() }
    }

    private func stopWatchingOutsideClicks() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        monitor = nil
        resignObserver = nil
    }
}

/// 面板里的一个色块：实心圆，选中的外面套一圈环，悬停时有浅底
final class ColorSwatch: NSButton {
    let color: AnnotationColor
    var isSelectedColor = false {
        didSet { needsDisplay = true }
    }
    private var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }
    private var trackingArea: NSTrackingArea?

    init(color: AnnotationColor) {
        self.color = color
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        toolTip = color.title
        setAccessibilityLabel(color.title)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 26),
            heightAnchor.constraint(equalToConstant: 26),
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
        if isHovered || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.16 : 0.08).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        let dot = NSRect(x: (bounds.width - 14) / 2, y: (bounds.height - 14) / 2, width: 14, height: 14)
        let circle = NSBezierPath(ovalIn: dot)
        color.nsColor.setFill()
        circle.fill()
        NSColor.labelColor.withAlphaComponent(0.25).setStroke()
        circle.lineWidth = 0.5
        circle.stroke()

        if isSelectedColor {
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -3, dy: -3))
            // 不用强调色：强调色默认是蓝色，套在蓝色色块上就看不出来了
            NSColor.labelColor.withAlphaComponent(0.75).setStroke()
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }
}

/// 工具条不抢键盘焦点：键盘事件（Esc、⌘Z、空格）必须留在贴图上
final class ToolbarWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 毛玻璃底 + 大圆角 + 一圈细描边（浅色背景上不描边会糊成一片）
///
/// 圆角必须用 maskImage：毛玻璃由窗口服务器合成，不吃 layer 的 cornerRadius / masksToBounds，
/// 那样只裁掉了按钮，背景板和窗口阴影仍是方的。maskImage 同时决定了透明窗口的阴影形状。
final class ToolbarBackground: NSVisualEffectView {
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

import AppKit
import Carbon.HIToolbox

/// 画布要求贴图窗口做的事（窗口级操作由 PinController 实现）
protocol PinCanvasActions: AnyObject {
    var isToolbarVisible: Bool { get }
    func pinClose()
    func pinCopy()
    func pinSave()
    func pinRecognize()
    func pinToggleToolbar()
    func pinZoom(by factor: CGFloat, anchor: NSPoint)
    func pinResetZoom()
    func pinNudge(dx: CGFloat, dy: CGFloat)
    /// 收起浮在工具条上的弹出层（颜色面板）。有东西被收起返回 true，Esc 就只做这一件事
    func pinDismissPopover() -> Bool
}

/// 贴图内容：底图 + 标注，处理鼠标绘制和键盘快捷键。
///
/// 交互对标 Snipaste：没选工具时左键拖动移动贴图、双击关闭；选了工具左键拖动就是画。
/// 按在已有标注上（形状的线条、文字）时，任何模式下拖动都是挪这个标注；
/// 文字工具下单击已有文字、或没选工具时双击文字，进入编辑。
final class PinCanvasView: NSView {
    let image: NSImage
    /// 原图点尺寸。标注坐标都相对它，`zoom` = 当前显示宽度 / 原图宽度。
    let imageSize: NSSize

    weak var actions: PinCanvasActions?
    var onToolChange: ((AnnotationTool?) -> Void)?
    var onColorChange: ((AnnotationColor) -> Void)?
    var onDocumentChange: (() -> Void)?

    private(set) var document = AnnotationDocument() {
        didSet {
            needsDisplay = true
            onDocumentChange?()
        }
    }

    var tool: AnnotationTool? {
        didSet {
            guard tool != oldValue else { return }
            commitText()
            cancelDraft()
            window?.invalidateCursorRects(for: self)
            onToolChange?(tool)
        }
    }

    /// 接下来画的标注用的颜色。正在输入的文字也跟着变（重新编辑已有文字时就是改它的颜色）
    var color: AnnotationColor = .red {
        didSet {
            guard color != oldValue else { return }
            textField?.textColor = color.nsColor
            onColorChange?(color)
        }
    }

    /// 一次按下到松开之间在做什么
    private enum Gesture {
        /// 用形状工具画新标注
        case drawing(start: CGPoint)
        /// 按在已有标注上。拖过阈值才算挪动；没挪动就松手算单击
        case moving(index: Int, start: CGPoint, delta: CGVector, moved: Bool)
    }

    private var gesture: Gesture?
    private var draft: Annotation?
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero
    /// 正在重新编辑的已有文字。编辑期间它不画出来（输入框替它显示），提交时原地替换
    private var editingIndex: Int?
    private var trackingArea: NSTrackingArea?

    /// 点中标注的容差：屏幕上 5pt，换成图像坐标
    private var hitTolerance: CGFloat { 5 / zoom }

    var isEditingText: Bool { textField != nil }
    var zoom: CGFloat { bounds.width / imageSize.width }

    init(image: NSImage, imageSize: NSSize) {
        self.image = image
        self.imageSize = imageSize
        super.init(frame: NSRect(origin: .zero, size: imageSize))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    // 贴图不在前台时，第一下点击就能直接拖动，不用先点一下激活
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds)

        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.scale(by: zoom)
        transform.concat()
        for (index, item) in document.items.enumerated() where index != editingIndex {
            if case .moving(index, _, let delta, true) = gesture {
                AnnotationRenderer.draw(item.shape.offsetBy(dx: delta.dx, dy: delta.dy), color: item.color)
            } else {
                AnnotationRenderer.draw(item.shape, color: item.color)
            }
        }
        if let draft { AnnotationRenderer.draw(draft, color: color) }
        NSGraphicsContext.restoreGraphicsState()

        // 贴图刚出现时和底下的屏幕内容一模一样，靠这圈描边认出它是浮在上面的
        NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
        let border = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: toolCursor)
    }

    private var toolCursor: NSCursor {
        switch tool {
        case nil: return .arrow
        case .text: return .iBeam
        default: return .crosshair
        }
    }

    // 鼠标悬停在标注上显示小手，提示它能拖
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard gesture == nil else { return }
        let hovering = annotationIndex(at: imagePoint(event)) != nil
        (hovering ? NSCursor.openHand : toolCursor).set()
    }

    private func annotationIndex(at point: CGPoint) -> Int? {
        AnnotationRenderer.hitTest(document.items, at: point, tolerance: hitTolerance)
    }

    // MARK: - 坐标换算

    private func imagePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x / zoom, y: p.y / zoom)
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        _ = actions?.pinDismissPopover()
        window?.makeFirstResponder(self)
        commitText()
        let point = imagePoint(event)

        // 按在已有标注上：先当成挪动，松手时再看是不是单击
        if let index = annotationIndex(at: point) {
            if event.clickCount == 2, case .text = document.items[index].shape {
                editText(at: index)
                return
            }
            gesture = .moving(index: index, start: point, delta: .zero, moved: false)
            NSCursor.closedHand.set()
            return
        }

        guard let tool else {
            if event.clickCount == 2 {
                actions?.pinClose()
            } else {
                window?.performDrag(with: event)
            }
            return
        }

        if tool == .text {
            beginText(at: point)
        } else {
            gesture = .drawing(start: point)
            draft = nil
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = imagePoint(event)
        switch gesture {
        case .drawing(let start):
            guard let tool else { return }
            draft = Annotation.shape(tool, from: start, to: point)
        case .moving(let index, let start, _, let moved):
            let delta = CGVector(dx: point.x - start.x, dy: point.y - start.y)
            // 抖一下不算挪：屏幕上超过 3pt 才开始跟手，避免单击文字时把它带偏
            let nowMoved = moved || hypot(delta.dx, delta.dy) * zoom >= 3
            gesture = .moving(index: index, start: start, delta: nowMoved ? delta : .zero, moved: nowMoved)
        case nil:
            return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        switch gesture {
        case .drawing(let start):
            guard let tool else { return cancelDraft() }
            let shape = Annotation.shape(tool, from: start, to: imagePoint(event))
            cancelDraft()
            if let shape { document.add(shape, color: color) }
        case .moving(let index, _, let delta, let moved):
            cancelDraft()
            guard document.items.indices.contains(index) else { return }
            var item = document.items[index]
            if moved {
                item.shape = item.shape.offsetBy(dx: delta.dx, dy: delta.dy)
                document.replace(at: index, with: item)
            } else if tool == .text, case .text = item.shape {
                editText(at: index)
                return
            }
            NSCursor.openHand.set()
        case nil:
            return
        }
    }

    /// 右键：先结束手头的标注，再退出工具，都没有才弹菜单
    override func rightMouseDown(with event: NSEvent) {
        if textField != nil {
            commitText()
        } else if gesture != nil {
            cancelDraft()
        } else if tool != nil {
            tool = nil
        } else {
            NSMenu.popUpContextMenu(contextMenu(), with: event, for: self)
        }
    }

    /// 中键：恢复原始大小
    override func otherMouseDown(with event: NSEvent) {
        actions?.pinResetZoom()
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        commitText()
        // 触控板给的是连续的像素增量，滚轮给的是格数，两者量级差几十倍
        let factor = event.hasPreciseScrollingDeltas ? exp(delta * 0.005) : pow(1.1, delta)
        actions?.pinZoom(by: factor, anchor: convert(event.locationInWindow, from: nil))
    }

    // MARK: - 键盘

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape: handleEscape()
        // 回车 = 复制并关闭。输入标注文字时回车被输入框先拿走（确认文字），不会走到这里
        case kVK_Return, kVK_ANSI_KeypadEnter: actions?.pinCopy()
        case kVK_Space: actions?.pinToggleToolbar()
        case kVK_LeftArrow: actions?.pinNudge(dx: -1, dy: 0)
        case kVK_RightArrow: actions?.pinNudge(dx: 1, dy: 0)
        case kVK_UpArrow: actions?.pinNudge(dx: 0, dy: 1)
        case kVK_DownArrow: actions?.pinNudge(dx: 0, dy: -1)
        default: super.keyDown(with: event)
        }
    }

    /// ⌘ 组合键。正在输入文字时一律放行给输入框（⌘Z/⌘C 要作用在文字上）。
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard textField == nil, flags.contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let shift = flags.contains(.shift)

        switch key {
        case "z" where shift, "y": redo()
        case "z": undo()
        case "c": actions?.pinCopy()
        case "s": actions?.pinSave()
        case "w": actions?.pinClose()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Esc 逐层退出：颜色面板 → 输入中的文字 → 画到一半的形状 → 选中的工具 → 关闭贴图
    func handleEscape() {
        if actions?.pinDismissPopover() == true {
            return
        } else if textField != nil {
            cancelText()
        } else if gesture != nil {
            cancelDraft()
        } else if tool != nil {
            tool = nil
        } else {
            actions?.pinClose()
        }
    }

    func undo() {
        commitText()
        document.undo()
    }

    func redo() {
        commitText()
        document.redo()
    }

    // MARK: - 右键菜单

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ key: String = "", _ action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, keyEquivalent: key, handler: action)
            menu.addItem(item)
        }
        add("取字") { [weak self] in self?.actions?.pinRecognize() }
        add("复制并关闭", "c") { [weak self] in self?.actions?.pinCopy() }
        add("保存…", "s") { [weak self] in self?.actions?.pinSave() }
        menu.addItem(.separator())
        let toolbarTitle = actions?.isToolbarVisible == true ? "隐藏标注工具条" : "显示标注工具条"
        add(toolbarTitle) { [weak self] in self?.actions?.pinToggleToolbar() }
        menu.addItem(.separator())
        add("关闭", "w") { [weak self] in self?.actions?.pinClose() }
        return menu
    }

    // MARK: - 形状草稿

    /// 取消画到一半的形状或挪到一半的标注（挪动没落盘，取消即回原位）
    private func cancelDraft() {
        guard gesture != nil || draft != nil else { return }
        gesture = nil
        draft = nil
        needsDisplay = true
    }

    // MARK: - 文字

    /// 重新编辑已有文字：输入框放在原位、带上原文，光标在末尾，颜色切到它的颜色
    private func editText(at index: Int) {
        guard case .text(let string, let origin) = document.items[index].shape else { return }
        color = document.items[index].color
        editingIndex = index
        needsDisplay = true
        beginText(at: origin, text: string)
    }

    private func beginText(at point: CGPoint, text: String = "") {
        let font = AnnotationStyle.font(scale: zoom)
        let field = NSTextField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = color.nsColor
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self

        // 无边框 NSTextField 的文字左侧有约 2pt 内边距，往左挪掉，提交后的位置才对得上
        let inset: CGFloat = 2
        let height = ceil(font.ascender - font.descender + font.leading) + 2
        let x = point.x * zoom - inset
        let top = point.y * zoom
        field.frame = NSRect(
            x: x, y: top - height, width: max(bounds.width - x, 80), height: height
        )

        addSubview(field)
        window?.makeFirstResponder(field)
        // 默认会全选原文，一敲键就整段覆盖了；续写要把光标放到末尾
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        textField = field
        textOrigin = point
    }

    /// 结束输入：有字就落成标注，空的直接丢掉。重新编辑的文字原地替换，删空了就删掉这个标注
    func commitText() {
        guard let field = textField else { return }
        let text = field.stringValue
        let index = editingIndex
        endTextEditing(field)
        let isEmpty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let item = StyledAnnotation(shape: .text(text, origin: textOrigin), color: color)
        if let index {
            if isEmpty {
                document.remove(at: index)
            } else {
                document.replace(at: index, with: item)
            }
        } else if !isEmpty {
            document.add(item.shape, color: item.color)
        }
    }

    func cancelText() {
        guard let field = textField else { return }
        endTextEditing(field)
    }

    private func endTextEditing(_ field: NSTextField) {
        // 先置空再交出焦点：交出焦点会触发 controlTextDidEndEditing，届时不能再提交一次
        textField = nil
        editingIndex = nil // 取消编辑时原文字恢复显示
        needsDisplay = true
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
    }
}

extension PinCanvasView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commitText()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelText()
            return true
        default:
            return false
        }
    }

    /// 点到别处（换工具、点画布）导致失焦时也落盘
    func controlTextDidEndEditing(_ obj: Notification) {
        commitText()
    }
}

/// 右键菜单用的闭包菜单项，省得为每一项写 @objc 方法
private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func fire() { handler() }
}

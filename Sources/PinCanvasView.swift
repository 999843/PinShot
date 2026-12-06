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
    /// 把当前选区固定为屏幕贴图（仅截图选区模式有效；已贴图窗口返回 false）
    func pinToScreen() -> Bool
}

extension PinCanvasActions {
    func pinToScreen() -> Bool { false }
}

/// 贴图内容：底图 + 标注，处理鼠标绘制和键盘快捷键。
///
/// 交互对标 Snipaste：没选工具时左键拖动移动贴图、双击关闭；选了工具左键拖动就是画。
/// 按在已有标注上（形状的线条、文字）时，任何模式下拖动都是挪这个标注。
/// 文字单击是「选中」：出现虚线框，拖框的边或框内挪位置、拖四个角等比缩放；
/// 再单击一次或双击进入编辑，Delete 删除，Esc 取消选中。
final class PinCanvasView: NSView {
    let image: NSImage
    /// 原图点尺寸。标注坐标都相对它，`zoom` = 当前显示宽度 / 原图宽度。
    let imageSize: NSSize

    weak var actions: PinCanvasActions?
    var onToolChange: ((AnnotationTool?) -> Void)?
    var onColorChange: ((AnnotationColor) -> Void)?
    var onDocumentChange: (() -> Void)?

    /// 作为截图选区覆盖层的子视图时关闭底图/描边/窗口拖动，并把标注裁切在选区内
    var drawsImage = true
    var drawsBorder = true
    var allowsWindowDrag = true
    var allowsDoubleClickClose = true
    var allowsZoom = true
    var annotationClipRect: NSRect? {
        didSet { if annotationClipRect != oldValue { needsDisplay = true } }
    }

    private(set) var document = AnnotationDocument() {
        didSet {
            needsDisplay = true
            // 选中的标注被删掉、或已不是文字了，选中就失效
            if let index = selectedIndex, !isText(index) { selectedIndex = nil }
            onDocumentChange?()
        }
    }

    var tool: AnnotationTool? {
        didSet {
            guard tool != oldValue else { return }
            commitText()
            cancelDraft()
            selectedIndex = nil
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
        /// 按在已有标注上。拖过阈值才算挪动；没挪动就松手算单击。
        /// wasSelected：按下前它就是选中的文字，此时单击 = 进入编辑
        case moving(index: Int, start: CGPoint, delta: CGVector, moved: Bool, wasSelected: Bool)
        /// 拖选中文字的某个角等比缩放，preview 是当前预览
        case resizing(index: Int, corner: Corner, start: CGPoint, preview: Annotation)
    }

    /// 文字外框的四个角（图像坐标，y 朝上）
    enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        func point(of rect: CGRect) -> CGPoint {
            switch self {
            case .topLeft: return CGPoint(x: rect.minX, y: rect.maxY)
            case .topRight: return CGPoint(x: rect.maxX, y: rect.maxY)
            case .bottomLeft: return CGPoint(x: rect.minX, y: rect.minY)
            case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
            }
        }

        var opposite: Corner {
            switch self {
            case .topLeft: return .bottomRight
            case .topRight: return .bottomLeft
            case .bottomLeft: return .topRight
            case .bottomRight: return .topLeft
            }
        }
    }

    /// 鼠标落在选中框的哪个部位
    enum SelectionZone: Equatable {
        case corner(Corner), edge, inside
    }

    /// 选中的文字（虚线框）。只有文字能选中；形状直接按住边线拖
    private(set) var selectedIndex: Int? {
        didSet { if selectedIndex != oldValue { needsDisplay = true } }
    }

    private var gesture: Gesture?
    private var draft: Annotation?
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero
    /// 正在重新编辑的已有文字。编辑期间它不画出来（输入框替它显示），提交时原地替换
    private var editingIndex: Int?
    /// 输入框里文字的字号：新写的用默认字号，重新编辑的沿用原字号
    private var textFontSize = Annotation.defaultFontSize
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

    func loadDocument(_ document: AnnotationDocument) {
        cancelText()
        cancelDraft()
        selectedIndex = nil
        self.document = document
    }

    func clearSelection() {
        selectedIndex = nil
    }

    /// 视图坐标下是否点中已有标注或文字选中框（供截图覆盖层决定把事件交给标注还是选区）
    func hasInteractiveHit(at viewPoint: NSPoint) -> Bool {
        if selectionZone(at: viewPoint) != nil { return true }
        let p = CGPoint(x: viewPoint.x / zoom, y: viewPoint.y / zoom)
        return annotationIndex(at: p) != nil
    }

    /// 鼠标悬停在已有标注/文字选中框上时对应的光标，否则返回 nil
    func cursorForAnnotation(at viewPoint: NSPoint) -> NSCursor? {
        if let zone = selectionZone(at: viewPoint) {
            switch zone {
            case .corner(let corner): return PinCursors.resize(corner)
            case .edge, .inside: return PinCursors.move
            }
        }
        let p = CGPoint(x: viewPoint.x / zoom, y: viewPoint.y / zoom)
        if annotationIndex(at: p) != nil { return .openHand }
        return nil
    }

    var currentToolCursor: NSCursor { toolCursor }

    override func draw(_ dirtyRect: NSRect) {
        if drawsImage {
            image.draw(in: bounds)
        }

        NSGraphicsContext.saveGraphicsState()
        if let clip = annotationClipRect {
            NSBezierPath(rect: clip).addClip()
        }

        NSGraphicsContext.saveGraphicsState()
        let transform = NSAffineTransform()
        transform.scale(by: zoom)
        transform.concat()
        for (index, item) in document.items.enumerated() where index != editingIndex {
            AnnotationRenderer.draw(displayedShape(index), color: item.color)
        }
        if let draft { AnnotationRenderer.draw(draft, color: color) }
        NSGraphicsContext.restoreGraphicsState()

        drawSelection()
        NSGraphicsContext.restoreGraphicsState()

        if drawsBorder {
            // 贴图刚出现时和底下的屏幕内容一模一样，靠这圈描边认出它是浮在上面的
            NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
            let border = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 1
            border.stroke()
        }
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
        let viewPoint = convert(event.locationInWindow, from: nil)
        if let zone = selectionZone(at: viewPoint) {
            switch zone {
            case .corner(let corner): PinCursors.resize(corner).set()
            case .edge, .inside: PinCursors.move.set()
            }
        } else if annotationIndex(at: imagePoint(event)) != nil {
            NSCursor.openHand.set()
        } else {
            toolCursor.set()
        }
    }

    private func annotationIndex(at point: CGPoint) -> Int? {
        AnnotationRenderer.hitTest(document.items, at: point, tolerance: hitTolerance)
    }

    private func isText(_ index: Int) -> Bool {
        guard document.items.indices.contains(index), case .text = document.items[index].shape else {
            return false
        }
        return true
    }

    /// 拖动、缩放过程中显示的是预览，还没写进文档
    private func displayedShape(_ index: Int) -> Annotation {
        let shape = document.items[index].shape
        switch gesture {
        case .moving(index, _, let delta, true, _):
            return shape.offsetBy(dx: delta.dx, dy: delta.dy)
        case .resizing(index, _, _, let preview):
            return preview
        default:
            return shape
        }
    }

    // MARK: - 选中框

    /// 虚线框和文字之间留的空隙、四角手柄大小（屏幕点）
    private static let selectionPadding: CGFloat = 4
    private static let handleSize: CGFloat = 7

    /// 选中文字的虚线框（视图坐标）
    func selectionFrame() -> NSRect? {
        guard let index = selectedIndex, index != editingIndex, isText(index),
              case .text(let string, let origin, let fontSize) = displayedShape(index) else { return nil }
        let bounds = AnnotationRenderer.textBounds(string, origin: origin, fontSize: fontSize)
        let frame = NSRect(
            x: bounds.minX * zoom, y: bounds.minY * zoom,
            width: bounds.width * zoom, height: bounds.height * zoom)
        return frame.insetBy(dx: -Self.selectionPadding, dy: -Self.selectionPadding)
    }

    /// 四角是缩放、四条边（±4pt 的带子）和框内是挪动
    func selectionZone(at viewPoint: NSPoint) -> SelectionZone? {
        guard let frame = selectionFrame() else { return nil }
        let reach: CGFloat = 6
        for corner in Corner.allCases {
            let c = corner.point(of: frame)
            if abs(viewPoint.x - c.x) <= reach, abs(viewPoint.y - c.y) <= reach { return .corner(corner) }
        }
        let band: CGFloat = 4
        guard frame.insetBy(dx: -band, dy: -band).contains(viewPoint) else { return nil }
        return frame.insetBy(dx: band, dy: band).contains(viewPoint) ? .inside : .edge
    }

    /// 虚线框：白色实线垫底 + 深色虚线，压在任何截图颜色上都看得见；四角白底方块手柄
    private func drawSelection() {
        guard let frame = selectionFrame() else { return }
        let rect = frame.insetBy(dx: 0.5, dy: 0.5)
        let base = NSBezierPath(rect: rect)
        base.lineWidth = 1
        NSColor.white.withAlphaComponent(0.9).setStroke()
        base.stroke()
        let dashed = NSBezierPath(rect: rect)
        dashed.lineWidth = 1
        dashed.setLineDash([4, 3], count: 2, phase: 0)
        NSColor.black.withAlphaComponent(0.75).setStroke()
        dashed.stroke()

        let size = Self.handleSize
        for corner in Corner.allCases {
            let c = corner.point(of: frame)
            let handle = NSBezierPath(rect: NSRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)
                .insetBy(dx: 0.5, dy: 0.5))
            NSColor.white.setFill()
            handle.fill()
            NSColor.controlAccentColor.setStroke()
            handle.lineWidth = 1
            handle.stroke()
        }
    }

    /// 拖一个角等比缩放：对角固定不动，按鼠标位移在对角线方向上的投影算缩放比
    private func resizedText(_ index: Int, corner: Corner, start: CGPoint, to point: CGPoint) -> Annotation? {
        guard case .text(let string, let origin, let fontSize) = document.items[index].shape else { return nil }
        let bounds = AnnotationRenderer.textBounds(string, origin: origin, fontSize: fontSize)
        let anchor = corner.opposite.point(of: bounds)
        let handle = corner.point(of: bounds)
        let v = CGVector(dx: handle.x - anchor.x, dy: handle.y - anchor.y)
        let lengthSquared = v.dx * v.dx + v.dy * v.dy
        guard lengthSquared > 0 else { return nil }
        // 用位移而不是鼠标绝对位置：按下点在手柄上、离角有几个点的偏差，不能一按就跳
        let dragged = CGVector(dx: v.dx + point.x - start.x, dy: v.dy + point.y - start.y)
        let scale = (dragged.dx * v.dx + dragged.dy * v.dy) / lengthSquared
        let range = Annotation.fontSizeRange
        let newSize = min(max(fontSize * scale, range.lowerBound), range.upperBound)

        let size = AnnotationRenderer.textBounds(string, origin: .zero, fontSize: newSize).size
        let anchorIsLeft = corner.opposite == .topLeft || corner.opposite == .bottomLeft
        let anchorIsTop = corner.opposite == .topLeft || corner.opposite == .topRight
        let newOrigin = CGPoint(
            x: anchorIsLeft ? anchor.x : anchor.x - size.width,
            y: anchorIsTop ? anchor.y : anchor.y + size.height)
        return .text(string, origin: newOrigin, fontSize: newSize)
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
        let viewPoint = convert(event.locationInWindow, from: nil)
        let point = imagePoint(event)

        // 选中文字的虚线框优先：角 = 缩放，边和框内 = 挪动（框比文字大一圈，边上也要接得住）
        if let index = selectedIndex, let zone = selectionZone(at: viewPoint) {
            switch zone {
            case .corner(let corner):
                gesture = .resizing(index: index, corner: corner, start: point, preview: document.items[index].shape)
            case .edge, .inside:
                if event.clickCount == 2 {
                    editText(at: index)
                    return
                }
                gesture = .moving(index: index, start: point, delta: .zero, moved: false, wasSelected: true)
                NSCursor.closedHand.set()
            }
            return
        }

        // 按在已有标注上：文字顺带选中；先当成挪动，松手时再看是不是单击
        if let index = annotationIndex(at: point) {
            if event.clickCount == 2, isText(index) {
                editText(at: index)
                return
            }
            selectedIndex = isText(index) ? index : nil
            gesture = .moving(index: index, start: point, delta: .zero, moved: false, wasSelected: false)
            NSCursor.closedHand.set()
            return
        }

        selectedIndex = nil
        guard let tool else {
            if event.clickCount == 2 {
                if allowsDoubleClickClose { actions?.pinClose() }
            } else if allowsWindowDrag {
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
        case .moving(let index, let start, _, let moved, let wasSelected):
            let delta = CGVector(dx: point.x - start.x, dy: point.y - start.y)
            // 抖一下不算挪：屏幕上超过 3pt 才开始跟手，避免单击文字时把它带偏
            let nowMoved = moved || hypot(delta.dx, delta.dy) * zoom >= 3
            gesture = .moving(
                index: index, start: start, delta: nowMoved ? delta : .zero, moved: nowMoved,
                wasSelected: wasSelected)
        case .resizing(let index, let corner, let start, let preview):
            let next = resizedText(index, corner: corner, start: start, to: point) ?? preview
            gesture = .resizing(index: index, corner: corner, start: start, preview: next)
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
        case .moving(let index, _, let delta, let moved, let wasSelected):
            cancelDraft()
            guard document.items.indices.contains(index) else { return }
            var item = document.items[index]
            if moved {
                item.shape = item.shape.offsetBy(dx: delta.dx, dy: delta.dy)
                document.replace(at: index, with: item)
            } else if wasSelected {
                // 已选中的文字再点一下 = 编辑；第一次点只是选中
                editText(at: index)
                return
            }
            PinCursors.move.set()
        case .resizing(let index, _, _, let preview):
            cancelDraft()
            guard document.items.indices.contains(index) else { return }
            var item = document.items[index]
            item.shape = preview
            document.replace(at: index, with: item)
        case nil:
            return
        }
    }

    /// 右键逐层退出当前编辑态；有东西被退掉返回 true
    @discardableResult
    func unwindActiveInteraction() -> Bool {
        if textField != nil {
            commitText()
            return true
        } else if gesture != nil {
            cancelDraft()
            return true
        } else if selectedIndex != nil {
            selectedIndex = nil
            return true
        } else if tool != nil {
            tool = nil
            return true
        }
        return false
    }

    /// 右键：先结束手头的标注，再退出工具，都没有才弹菜单
    override func rightMouseDown(with event: NSEvent) {
        guard !unwindActiveInteraction() else { return }
        NSMenu.popUpContextMenu(contextMenu(), with: event, for: self)
    }

    /// 中键：恢复原始大小
    override func otherMouseDown(with event: NSEvent) {
        guard allowsZoom else { return }
        actions?.pinResetZoom()
    }

    override func scrollWheel(with event: NSEvent) {
        guard allowsZoom else { return }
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
        case kVK_Delete, kVK_ForwardDelete: deleteSelection()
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
        case "p":
            guard actions?.pinToScreen() == true else {
                return super.performKeyEquivalent(with: event)
            }
        case "w": actions?.pinClose()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// Esc 逐层退出：颜色面板 → 输入中的文字 → 画到一半的形状 → 选中的文字 → 选中的工具 → 关闭贴图
    func handleEscape() {
        if actions?.pinDismissPopover() == true {
            return
        } else if textField != nil {
            cancelText()
        } else if gesture != nil {
            cancelDraft()
        } else if selectedIndex != nil {
            selectedIndex = nil
        } else if tool != nil {
            tool = nil
        } else {
            actions?.pinClose()
        }
    }

    /// Delete：删掉选中的文字
    func deleteSelection() {
        guard let index = selectedIndex else { return }
        selectedIndex = nil
        document.remove(at: index)
    }

    func undo() {
        commitText()
        selectedIndex = nil // 撤销后同一下标可能已是别的标注
        document.undo()
    }

    func redo() {
        commitText()
        selectedIndex = nil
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
        guard case .text(let string, let origin, let fontSize) = document.items[index].shape else { return }
        color = document.items[index].color
        selectedIndex = nil
        editingIndex = index
        needsDisplay = true
        beginText(at: origin, text: string, fontSize: fontSize)
    }

    private func beginText(at point: CGPoint, text: String = "", fontSize: CGFloat = Annotation.defaultFontSize) {
        textFontSize = fontSize
        let font = AnnotationStyle.font(size: fontSize, scale: zoom)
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
        let item = StyledAnnotation(
            shape: .text(text, origin: textOrigin, fontSize: textFontSize), color: color)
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

/// 选中框用的光标。macOS 15 之前没有公开的「移动」和斜向缩放光标，用 SF Symbol 画：
/// 白色描边 + 黑色图形，和系统光标一样在深浅背景上都看得清
enum PinCursors {
    static let move = symbolCursor("arrow.up.and.down.and.arrow.left.and.right")
    private static let resizeDiagonal = symbolCursor("arrow.up.left.and.arrow.down.right")
    private static let resizeAntiDiagonal = symbolCursor("arrow.up.right.and.arrow.down.left")

    static func resize(_ corner: PinCanvasView.Corner) -> NSCursor {
        switch corner {
        case .topLeft, .bottomRight: return resizeDiagonal
        case .topRight, .bottomLeft: return resizeAntiDiagonal
        }
    }

    static func resize(_ handle: SelectionHandle) -> NSCursor {
        switch handle {
        case .topLeft, .bottomRight: return resizeDiagonal
        case .topRight, .bottomLeft: return resizeAntiDiagonal
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        }
    }

    private static func symbolCursor(_ name: String) -> NSCursor {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return .openHand }
        let outline: CGFloat = 1.5
        let size = NSSize(width: symbol.size.width + outline * 2 + 2, height: symbol.size.height + outline * 2 + 2)
        let image = NSImage(size: size, flipped: false) { bounds in
            let rect = NSRect(
                x: (bounds.width - symbol.size.width) / 2, y: (bounds.height - symbol.size.height) / 2,
                width: symbol.size.width, height: symbol.size.height)
            func draw(_ color: NSColor, offset: CGPoint) {
                let tinted = NSImage(size: symbol.size, flipped: false) { b in
                    symbol.draw(in: b)
                    color.set()
                    b.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: rect.offsetBy(dx: offset.x, dy: offset.y))
            }
            for angle in stride(from: 0.0, to: 2 * Double.pi, by: Double.pi / 4) {
                draw(.white, offset: CGPoint(x: cos(angle) * outline, y: sin(angle) * outline))
            }
            draw(.black, offset: .zero)
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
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

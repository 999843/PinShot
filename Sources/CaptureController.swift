import AppKit

/// 全屏截图覆盖层窗口：盖住菜单栏与 Dock，支持多屏及全屏 App 空间。
final class CaptureOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 单个屏幕的截图选区视图：底图 + 暗角遮罩 + 选区内标注画布 + 选区边框/8 个调节手柄/尺寸标签。
///
/// 交互逻辑：
/// - 首次左键拖拽框出选区；松手后留在选区态，不会直接固定成贴图
/// - 没选标注工具时：拖四角/四边自由调整大小，拖选区内部移动位置，拖选区外部（未标注时）重新框选，双击复制并关闭
/// - 选了标注工具时：在选区内画图/写字；按 Esc、右键或再点工具退出标注后，即可继续调整选区边界（已有标注紧贴原画面不漂移）
final class CaptureOverlayView: NSView {
    let screenImage: NSImage
    let canvas: PinCanvasView
    private let chromeView: SelectionChromeView

    var selection: NSRect? {
        didSet {
            guard selection != oldValue else { return }
            canvas.annotationClipRect = selection
            chromeView.selection = selection
            needsDisplay = true
            onSelectionChange?(selection)
        }
    }

    var onSelectionChange: ((NSRect?) -> Void)?
    var onDragStateChange: ((Bool) -> Void)?
    var onActivateScreen: (() -> Void)?
    var onRequestContextMenu: ((NSEvent) -> Void)?

    private enum Interaction {
        case creating(start: NSPoint)
        case resizing(handle: SelectionHandle, initial: NSRect, start: NSPoint)
        case moving(initial: NSRect, start: NSPoint)
        case canvas
    }

    private var interaction: Interaction?
    private(set) var isDraggingSelection = false
    private var trackingArea: NSTrackingArea?

    init(screen: CapturedScreen) {
        let size = screen.frame.size
        screenImage = NSImage(cgImage: screen.image, size: size)
        canvas = PinCanvasView(image: screenImage, imageSize: size)
        chromeView = SelectionChromeView(frame: NSRect(origin: .zero, size: size))
        super.init(frame: NSRect(origin: .zero, size: size))

        canvas.drawsImage = false
        canvas.drawsBorder = false
        canvas.allowsWindowDrag = false
        canvas.allowsDoubleClickClose = false
        canvas.allowsZoom = false
        canvas.frame = bounds
        canvas.autoresizingMask = [.width, .height]
        addSubview(canvas)

        chromeView.frame = bounds
        chromeView.autoresizingMask = [.width, .height]
        addSubview(chromeView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 同步工具态到选区装饰层：选了标注工具时隐藏 8 个调节手柄，避免挡住靠近边缘的标注
    func setHandlesVisible(_ visible: Bool) {
        chromeView.showsHandles = visible
    }

    func resetSelection() {
        canvas.cancelText()
        canvas.tool = nil
        canvas.loadDocument(AnnotationDocument())
        interaction = nil
        isDraggingSelection = false
        selection = nil
        onDragStateChange?(false)
    }

    // MARK: - 事件分发

    /// 文字输入时放行给输入框；其余点击统一由本视图按「选区手柄 → 已有标注 → 选区移动/重框」调度
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard bounds.contains(local) else { return nil }
        if canvas.isEditingText, let hit = super.hitTest(point),
           hit is NSTextField || hit is NSTextView {
            return hit
        }
        return self
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        screenImage.draw(in: bounds)

        let dim = NSBezierPath(rect: bounds)
        if let selection, selection.width > 0, selection.height > 0 {
            dim.appendRect(selection)
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.42).setFill()
        dim.fill()
    }

    // MARK: - 光标

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: selection == nil ? .crosshair : .arrow)
    }

    override func mouseMoved(with event: NSEvent) {
        guard interaction == nil else { return }
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    func updateCursor(at point: NSPoint) {
        guard let rect = selection else {
            NSCursor.crosshair.set()
            return
        }
        if canvas.tool == nil {
            if case .handle(let handle) = CaptureSelection.hitTest(rect, at: point) {
                PinCursors.resize(handle).set()
            } else if rect.contains(point), let cursor = canvas.cursorForAnnotation(at: point) {
                cursor.set()
            } else if rect.contains(point) {
                PinCursors.move.set()
            } else {
                (canvas.document.items.isEmpty ? NSCursor.crosshair : NSCursor.arrow).set()
            }
        } else {
            if let cursor = canvas.cursorForAnnotation(at: point) {
                cursor.set()
            } else if rect.contains(point) {
                canvas.currentToolCursor.set()
            } else {
                NSCursor.arrow.set()
            }
        }
    }

    // MARK: - 鼠标

    override func mouseDown(with event: NSEvent) {
        _ = canvas.actions?.pinDismissPopover()
        window?.makeFirstResponder(canvas)
        canvas.commitText()
        onActivateScreen?()

        let point = convert(event.locationInWindow, from: nil)
        guard let rect = selection else {
            beginCreating(at: point)
            return
        }

        if canvas.tool == nil {
            switch CaptureSelection.hitTest(rect, at: point) {
            case .handle(let handle):
                canvas.clearSelection()
                interaction = .resizing(handle: handle, initial: rect, start: point)
                isDraggingSelection = true
                onDragStateChange?(true)
                PinCursors.resize(handle).set()
            case .inside:
                if canvas.hasInteractiveHit(at: point) {
                    interaction = .canvas
                    canvas.mouseDown(with: event)
                    return
                }
                if event.clickCount == 2 {
                    canvas.actions?.pinCopy()
                    return
                }
                canvas.clearSelection()
                interaction = .moving(initial: rect, start: point)
                isDraggingSelection = true
                onDragStateChange?(true)
                NSCursor.closedHand.set()
            case .outside:
                canvas.clearSelection()
                if canvas.document.items.isEmpty {
                    beginCreating(at: point)
                }
            }
            return
        }

        // 标注工具激活时：允许操作已有标注或在选区内新画
        if rect.contains(point) || canvas.hasInteractiveHit(at: point) {
            interaction = .canvas
            canvas.mouseDown(with: event)
        } else {
            canvas.clearSelection()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch interaction {
        case .creating(let start):
            selection = CaptureSelection.make(from: start, to: point, in: bounds)
        case .resizing(let handle, let initial, let start):
            let delta = CGVector(dx: point.x - start.x, dy: point.y - start.y)
            selection = CaptureSelection.resized(from: initial, handle: handle, delta: delta, in: bounds)
        case .moving(let initial, let start):
            let delta = CGVector(dx: point.x - start.x, dy: point.y - start.y)
            selection = CaptureSelection.moved(from: initial, delta: delta, in: bounds)
        case .canvas:
            canvas.mouseDragged(with: event)
        case nil:
            return
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch interaction {
        case .creating(let start):
            let rect = CaptureSelection.make(from: start, to: point, in: bounds)
            interaction = nil
            isDraggingSelection = false
            selection = CaptureSelection.isValid(rect) ? rect : nil
            onDragStateChange?(false)
            updateCursor(at: point)
        case .resizing, .moving:
            interaction = nil
            isDraggingSelection = false
            onDragStateChange?(false)
            updateCursor(at: point)
        case .canvas:
            interaction = nil
            canvas.mouseUp(with: event)
        case nil:
            return
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        _ = canvas.actions?.pinDismissPopover()
        if canvas.unwindActiveInteraction() { return }
        if selection == nil {
            canvas.actions?.pinClose()
        } else {
            onRequestContextMenu?(event)
        }
    }

    private func beginCreating(at point: NSPoint) {
        interaction = .creating(start: point)
        isDraggingSelection = true
        onDragStateChange?(true)
        selection = CaptureSelection.make(from: point, to: point, in: bounds)
    }
}

/// 选区装饰层（边框 + 8 个调节手柄 + 尺寸胶囊），纯绘制不拦点击，盖在标注画布上方。
private final class SelectionChromeView: NSView {
    var selection: NSRect? {
        didSet { if selection != oldValue { needsDisplay = true } }
    }
    var showsHandles = true {
        didSet { if showsHandles != oldValue { needsDisplay = true } }
    }

    private static let handleSize: CGFloat = 7

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let rect = selection, rect.width > 0, rect.height > 0 else { return }

        // 细白底 + 系统强调色描边，深浅桌面背景上都清晰
        let borderRect = rect.insetBy(dx: 0.5, dy: 0.5)
        let border = NSBezierPath(rect: borderRect)
        border.lineWidth = 1.5
        NSColor.controlAccentColor.setStroke()
        border.stroke()

        if showsHandles, CaptureSelection.isValid(rect) {
            let size = Self.handleSize
            for handle in SelectionHandle.allCases {
                let c = handle.point(of: rect)
                let box = NSRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)
                    .insetBy(dx: 0.5, dy: 0.5)
                let path = NSBezierPath(roundedRect: box, xRadius: 1.5, yRadius: 1.5)
                NSColor.white.setFill()
                path.fill()
                NSColor.controlAccentColor.setStroke()
                path.lineWidth = 1.2
                path.stroke()
            }
        }

        drawDimensionBadge(for: rect)
    }

    private func drawDimensionBadge(for rect: NSRect) {
        let text = "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let textSize = text.size(withAttributes: attributes)
        let padX: CGFloat = 6, padY: CGFloat = 3, gap: CGFloat = 6
        let badgeSize = NSSize(width: ceil(textSize.width) + padX * 2, height: ceil(textSize.height) + padY * 2)

        var y = rect.maxY + gap
        if y + badgeSize.height > bounds.maxY - 4 {
            y = rect.maxY - gap - badgeSize.height
        }
        let x = max(bounds.minX + 4, min(rect.minX, bounds.maxX - badgeSize.width - 4))
        let badgeRect = NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: badgeSize)

        let pill = NSBezierPath(roundedRect: badgeRect, xRadius: 4, yRadius: 4)
        NSColor.black.withAlphaComponent(0.75).setFill()
        pill.fill()
        text.draw(at: NSPoint(x: badgeRect.minX + padX, y: badgeRect.minY + padY), withAttributes: attributes)
    }
}

/// 一次完整的截图会话：管所有显示器的覆盖层、共享标注工具条，以及「固定到屏幕 / 复制 / 保存 / 取字 / 取消」。
final class CaptureSession: NSObject {
    struct Entry {
        let screen: CapturedScreen
        let window: CaptureOverlayWindow
        let view: CaptureOverlayView
    }

    struct CroppedResult {
        let rawImage: CGImage
        let pointSize: NSSize
        let screenFrame: NSRect
        let document: AnnotationDocument
        let color: AnnotationColor
    }

    let entries: [Entry]
    let toolbar = PinToolbar(showPinButton: true)
    /// 复制的目标剪贴板。测试换成独立剪贴板，避免覆盖用户系统剪贴板
    var pasteboard: NSPasteboard = .general

    private(set) var activeIndex: Int
    private(set) var isToolbarVisible = false
    private var toolbarUserHidden = false
    private var isClosed = false

    var onPin: ((CGImage, NSSize, NSRect, AnnotationDocument, AnnotationColor) -> Void)?
    var onRecognize: ((CGImage) -> Void)?
    var onClose: (() -> Void)?

    var activeEntry: Entry? { entries.indices.contains(activeIndex) ? entries[activeIndex] : nil }
    var activeView: CaptureOverlayView? { activeEntry?.view }
    var activeCanvas: PinCanvasView? { activeEntry?.view.canvas }

    init(screens: [CapturedScreen]) {
        let mouse = NSEvent.mouseLocation
        let initialIndex = screens.firstIndex { NSMouseInRect(mouse, $0.frame, false) } ?? 0
        activeIndex = initialIndex

        entries = screens.map { screen in
            let window = CaptureOverlayWindow(
                contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false
            )
            window.level = .screenSaver
            window.hasShadow = false
            window.isOpaque = true
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

            let view = CaptureOverlayView(screen: screen)
            view.autoresizingMask = [.width, .height]
            window.contentView = view
            return Entry(screen: screen, window: window, view: view)
        }
        super.init()

        toolbar.setWindowLevel(.screenSaver)
        toolbar.onAction = { [weak self] in self?.handleToolbar($0) }

        for (index, entry) in entries.enumerated() {
            wire(entry, index: index)
        }
        refreshUndoState()
    }

    func start() {
        NSApp.activate(ignoringOtherApps: true)
        for (index, entry) in entries.enumerated() where index != activeIndex {
            entry.window.orderFront(nil)
        }
        if let active = activeEntry {
            active.window.makeKeyAndOrderFront(nil)
            active.window.makeFirstResponder(active.view.canvas)
        }
        NSCursor.crosshair.set()
    }

    func croppedResult() -> CroppedResult? {
        guard let entry = activeEntry,
              let selection = entry.view.selection,
              CaptureSelection.isValid(selection) else { return nil }
        entry.view.canvas.commitText()

        let cropRect = CaptureSelection.pixelCropRect(
            selection: selection,
            screenSize: entry.screen.frame.size,
            imageWidth: entry.screen.image.width,
            imageHeight: entry.screen.image.height
        )
        guard cropRect.width >= 1, cropRect.height >= 1,
              let raw = entry.screen.image.cropping(to: cropRect) else { return nil }

        let scaleX = CGFloat(entry.screen.image.width) / entry.screen.frame.width
        let scaleY = CGFloat(entry.screen.image.height) / entry.screen.frame.height
        let pointSize = NSSize(width: CGFloat(raw.width) / scaleX, height: CGFloat(raw.height) / scaleY)
        let screenFrame = NSRect(
            x: entry.screen.frame.minX + selection.minX,
            y: entry.screen.frame.minY + selection.minY,
            width: pointSize.width,
            height: pointSize.height
        )
        let translated = entry.view.canvas.document.offsetBy(dx: -selection.minX, dy: -selection.minY)
        return CroppedResult(
            rawImage: raw,
            pointSize: pointSize,
            screenFrame: screenFrame,
            document: translated,
            color: entry.view.canvas.color
        )
    }

    // MARK: - 绑定与联动

    private func wire(_ entry: Entry, index: Int) {
        let view = entry.view
        let canvas = view.canvas
        canvas.actions = self

        canvas.onToolChange = { [weak self, weak view] tool in
            view?.setHandlesVisible(tool == nil)
            if self?.activeIndex == index { self?.toolbar.setSelectedTool(tool) }
        }
        canvas.onColorChange = { [weak self] color in
            if self?.activeIndex == index { self?.toolbar.setColor(color) }
        }
        canvas.onDocumentChange = { [weak self] in
            if self?.activeIndex == index { self?.refreshUndoState() }
        }
        view.onActivateScreen = { [weak self] in
            self?.activateScreen(index)
        }
        view.onSelectionChange = { [weak self] _ in
            guard let self, self.activeIndex == index else { return }
            self.syncToolbarVisibility()
        }
        view.onDragStateChange = { [weak self] _ in
            guard let self, self.activeIndex == index else { return }
            self.syncToolbarVisibility()
        }
        view.onRequestContextMenu = { [weak self, weak view] event in
            guard let self, let view else { return }
            NSMenu.popUpContextMenu(self.contextMenu(), with: event, for: view)
        }
    }

    private func activateScreen(_ index: Int) {
        guard entries.indices.contains(index), index != activeIndex else { return }
        // 切到另一块屏幕开始框选时，清掉旧屏幕的选区，始终只保留一个选区
        let previous = entries[activeIndex]
        previous.view.resetSelection()
        detachToolbar()

        activeIndex = index
        let current = entries[index]
        current.window.makeKeyAndOrderFront(nil)
        current.window.makeFirstResponder(current.view.canvas)
        toolbar.setSelectedTool(current.view.canvas.tool)
        toolbar.setColor(current.view.canvas.color)
        refreshUndoState()
        syncToolbarVisibility()
    }

    private func handleToolbar(_ action: PinToolbar.Action) {
        guard let canvas = activeCanvas else { return }
        switch action {
        case .tool(let tool): canvas.tool = canvas.tool == tool ? nil : tool
        case .color(let color): canvas.color = color
        case .undo: canvas.undo()
        case .redo: canvas.redo()
        case .recognize: pinRecognize()
        case .pin: _ = pinToScreen()
        case .copy: pinCopy()
        case .save: pinSave()
        case .close: pinClose()
        }
        if !isClosed, let entry = activeEntry, !canvas.isEditingText {
            entry.window.makeFirstResponder(canvas)
        }
    }

    private func refreshUndoState() {
        guard let doc = activeCanvas?.document else { return }
        toolbar.setUndoState(canUndo: doc.canUndo, canRedo: doc.canRedo)
    }

    private func syncToolbarVisibility() {
        guard let entry = activeEntry else { return }
        let shouldShow = entry.view.selection != nil
            && !entry.view.isDraggingSelection
            && !toolbarUserHidden
        setToolbarVisible(shouldShow)
    }

    private func setToolbarVisible(_ visible: Bool) {
        guard let entry = activeEntry else { return }
        isToolbarVisible = visible
        if visible, let selection = entry.view.selection {
            positionToolbar(for: selection, on: entry.screen.frame)
            if toolbar.window.parent !== entry.window {
                detachToolbar()
                entry.window.addChildWindow(toolbar.window, ordered: .above)
            }
            toolbar.setWindowLevel(entry.window.level)
            toolbar.window.orderFront(nil)
        } else {
            detachToolbar()
        }
    }

    private func detachToolbar() {
        toolbar.hidePalette()
        toolbar.window.parent?.removeChildWindow(toolbar.window)
        toolbar.window.orderOut(nil)
    }

    /// 贴在选区下方右对齐；放不下就放上方，都放不下叠在选区底部内侧
    private func positionToolbar(for selection: NSRect, on screenFrame: NSRect) {
        let size = toolbar.window.frame.size
        let sel = NSRect(
            x: screenFrame.minX + selection.minX,
            y: screenFrame.minY + selection.minY,
            width: selection.width,
            height: selection.height
        )
        let gap: CGFloat = 6
        let margin: CGFloat = 6
        let bounds = screenFrame.insetBy(dx: margin, dy: margin)

        var y = sel.minY - gap - size.height
        var below = true
        if y < bounds.minY {
            y = sel.maxY + gap
            below = false
            if y + size.height > bounds.maxY {
                y = sel.minY + gap
                below = true
            }
        }
        let x = max(bounds.minX, min(sel.maxX - size.width, bounds.maxX - size.width))
        toolbar.preferPaletteBelow = below
        toolbar.window.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ key: String = "", _ handler: @escaping () -> Void) {
            let item = CaptureMenuItem(title: title, keyEquivalent: key, handler: handler)
            menu.addItem(item)
        }
        add("固定到屏幕", "p") { [weak self] in _ = self?.pinToScreen() }
        add("取字") { [weak self] in self?.pinRecognize() }
        add("复制并关闭", "c") { [weak self] in self?.pinCopy() }
        add("保存…", "s") { [weak self] in self?.pinSave() }
        menu.addItem(.separator())
        add("重新框选") { [weak self] in
            self?.toolbarUserHidden = false
            self?.activeView?.resetSelection()
        }
        menu.addItem(.separator())
        add("取消") { [weak self] in self?.pinClose() }
        return menu
    }

    private func tearDown(relinquishFocus: Bool) {
        guard !isClosed else { return }
        isClosed = true
        detachToolbar()
        isToolbarVisible = false
        for entry in entries {
            entry.view.canvas.cancelText()
            entry.window.orderOut(nil)
        }
        onClose?()
        if relinquishFocus { FocusHandoff.relinquish() }
    }
}

// MARK: - 画布动作

extension CaptureSession: PinCanvasActions {
    func pinClose() {
        tearDown(relinquishFocus: true)
    }

    func pinToScreen() -> Bool {
        guard let result = croppedResult() else { return false }
        let handler = onPin
        tearDown(relinquishFocus: false)
        handler?(result.rawImage, result.pointSize, result.screenFrame, result.document, result.color)
        return true
    }

    func pinCopy() {
        guard let result = croppedResult(),
              let composite = AnnotationRenderer.composite(
                  image: result.rawImage, pointSize: result.pointSize, items: result.document.items
              ) else { return }
        if PinController.writeToPasteboard(image: composite, pointSize: result.pointSize, pasteboard: pasteboard) {
            pinClose()
        }
    }

    func pinSave() {
        guard let result = croppedResult(),
              let composite = AnnotationRenderer.composite(
                  image: result.rawImage, pointSize: result.pointSize, items: result.document.items
              ) else { return }
        tearDown(relinquishFocus: false)
        PinController.presentSavePanel(image: composite, pointSize: result.pointSize)
        FocusHandoff.relinquish()
    }

    func pinRecognize() {
        guard let result = croppedResult() else { return }
        let handler = onRecognize
        tearDown(relinquishFocus: false)
        handler?(result.rawImage)
    }

    func pinDismissPopover() -> Bool {
        toolbar.hidePalette()
    }

    func pinToggleToolbar() {
        guard activeView?.selection != nil else { return }
        toolbarUserHidden.toggle()
        if toolbarUserHidden {
            activeCanvas?.tool = nil
        }
        syncToolbarVisibility()
    }

    func pinZoom(by factor: CGFloat, anchor: NSPoint) {}
    func pinResetZoom() {}

    func pinNudge(dx: CGFloat, dy: CGFloat) {
        guard let view = activeView, let rect = view.selection else { return }
        view.selection = CaptureSelection.moved(from: rect, delta: CGVector(dx: dx, dy: dy), in: view.bounds)
    }
}

private final class CaptureMenuItem: NSMenuItem {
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

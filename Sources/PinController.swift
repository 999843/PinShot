import AppKit
import UniformTypeIdentifiers

/// 贴图窗口：无边框、置顶，可以被点成 key 接收键盘。
final class PinWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 一张贴图：窗口 + 画布 + 工具条，管移动、缩放、关闭和导出。
final class PinController: NSObject {
    let window: PinWindow
    let canvas: PinCanvasView
    /// 原始截图（不含标注）。取字用它，标注不能干扰识别。
    let image: CGImage
    let pointSize: NSSize

    let toolbar = PinToolbar()
    private(set) var isToolbarVisible = false

    var onClose: ((PinController) -> Void)?
    /// 复制的目标剪贴板。测试换成独立剪贴板，避免覆盖用户的系统剪贴板
    var pasteboard: NSPasteboard = .general
    var onRecognize: ((CGImage) -> Void)?

    static let maxZoom: CGFloat = 8

    init(
        image: CGImage,
        pointSize: NSSize,
        frame: NSRect,
        document: AnnotationDocument = AnnotationDocument(),
        color: AnnotationColor = .red
    ) {
        self.image = image
        self.pointSize = pointSize
        window = PinWindow(
            contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false
        )
        canvas = PinCanvasView(
            image: NSImage(cgImage: image, size: pointSize), imageSize: pointSize
        )
        super.init()

        window.level = .floating
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        // 固定是全局的：切到任何桌面都在原位；fullScreenAuxiliary 让它也能盖在全屏 App 的空间里
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self

        canvas.autoresizingMask = [.width, .height]
        window.contentView = canvas
        canvas.actions = self
        canvas.onToolChange = { [weak self] in self?.toolbar.setSelectedTool($0) }
        canvas.onColorChange = { [weak self] in self?.toolbar.setColor($0) }
        canvas.onDocumentChange = { [weak self] in self?.refreshUndoState() }
        toolbar.onAction = { [weak self] in self?.handle($0) }
        if !document.items.isEmpty || document.canUndo || document.canRedo {
            canvas.loadDocument(document)
        }
        canvas.color = color
        toolbar.setColor(color)
        refreshUndoState()
    }

    /// 展示贴图；从截图选区点「固定」进来时默认收起工具条（空格/右键可随时呼出），减少遮挡
    func show(showToolbar: Bool = true) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        setToolbarVisible(showToolbar)
    }

    /// 合成后的图（截图 + 标注，原图分辨率）
    func compositeImage() -> CGImage? {
        canvas.commitText()
        return AnnotationRenderer.composite(
            image: image, pointSize: pointSize, items: canvas.document.items
        )
    }

    @discardableResult
    func copy(to pasteboard: NSPasteboard) -> Bool {
        guard let composite = compositeImage() else { return false }
        return Self.writeToPasteboard(image: composite, pointSize: pointSize, pasteboard: pasteboard)
    }

    /// 把合成图以原图 DPI 写入剪贴板（PNG + TIFF 双格式），贴图与截图选区共用
    @discardableResult
    static func writeToPasteboard(image: CGImage, pointSize: NSSize, pasteboard: NSPasteboard) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = pointSize // 带上 DPI，粘到别处不会按像素数放大一倍
        guard let png = rep.representation(using: .png, properties: [:]),
              let tiff = rep.tiffRepresentation else { return false }

        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setData(tiff, forType: .tiff)
        return pasteboard.writeObjects([item])
    }

    /// 弹系统保存面板导出 PNG，贴图与截图选区共用
    static func presentSavePanel(image: CGImage, pointSize: NSSize, restoreWindow: NSWindow? = nil) {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = pointSize
        guard let png = rep.representation(using: .png, properties: [:]) else { return }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "PinShot \(formatter.string(from: Date())).png"

        NSApp.activate(ignoringOtherApps: true)
        let response = panel.runModal()
        restoreWindow?.makeKeyAndOrderFront(nil)
        guard response == .OK, let url = panel.url else { return }

        do {
            try png.write(to: url)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    // MARK: - 工具条

    private func handle(_ action: PinToolbar.Action) {
        switch action {
        case .tool(let tool): canvas.tool = canvas.tool == tool ? nil : tool
        case .color(let color): canvas.color = color
        case .undo: canvas.undo()
        case .redo: canvas.redo()
        case .recognize: pinRecognize()
        case .pin: break
        case .copy: pinCopy()
        case .save: pinSave()
        case .close: pinClose()
        }
        // 点工具条不会让贴图失去 key，但保险起见把键盘焦点拉回画布
        if window.isVisible, !canvas.isEditingText { window.makeFirstResponder(canvas) }
    }

    private func refreshUndoState() {
        toolbar.setUndoState(canUndo: canvas.document.canUndo, canRedo: canvas.document.canRedo)
    }

    func setToolbarVisible(_ visible: Bool) {
        isToolbarVisible = visible
        if visible {
            positionToolbar()
            window.addChildWindow(toolbar.window, ordered: .above)
        } else {
            toolbar.hidePalette()
            canvas.tool = nil // 收起工具条即退出标注，和 Snipaste 一致
            window.removeChildWindow(toolbar.window)
            toolbar.window.orderOut(nil)
        }
    }

    /// 默认贴在贴图下方右对齐；下方放不下就放上方，上下都放不下就叠在贴图底部内侧
    private func positionToolbar() {
        let size = toolbar.window.frame.size
        let pin = window.frame
        let gap: CGFloat = 6
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? pin

        var y = pin.minY - gap - size.height
        var below = true
        if y < visible.minY {
            y = pin.maxY + gap
            below = false
            if y + size.height > visible.maxY {
                y = pin.minY + gap
                below = true
            }
        }
        let x = max(visible.minX, min(pin.maxX - size.width, visible.maxX - size.width))
        toolbar.preferPaletteBelow = below
        toolbar.window.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

// MARK: - 画布动作

extension PinController: PinCanvasActions {
    func pinClose() {
        canvas.cancelText()
        setToolbarVisible(false)
        window.orderOut(nil)
        onClose?(self)
        FocusHandoff.relinquish()
    }

    /// 复制即带走：复制成功就关掉贴图。截图标注完复制，几乎都是要贴到别处去，
    /// 留在屏幕上反而碍事；贴图消失本身也是「已复制」的反馈。复制失败则保留贴图。
    func pinCopy() {
        if copy(to: pasteboard) { pinClose() }
    }

    func pinSave() {
        guard let composite = compositeImage() else { return }
        Self.presentSavePanel(image: composite, pointSize: pointSize, restoreWindow: window)
    }

    func pinRecognize() {
        onRecognize?(image)
    }

    func pinDismissPopover() -> Bool {
        toolbar.hidePalette()
    }

    func pinToggleToolbar() {
        setToolbarVisible(!isToolbarVisible)
    }

    /// 以鼠标所在点为中心缩放：缩放前后鼠标下面还是图上同一个位置
    func pinZoom(by factor: CGFloat, anchor: NSPoint) {
        let current = window.frame
        let currentZoom = current.width / pointSize.width
        // 下限保证缩到最小也还剩 24pt 能点得到
        let minZoom = min(1, 24 / min(pointSize.width, pointSize.height))
        let newZoom = max(minZoom, min(currentZoom * factor, Self.maxZoom))
        guard abs(newZoom - currentZoom) > 0.0001 else { return }
        setZoom(newZoom, anchor: anchor)
    }

    func pinResetZoom() {
        let center = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
        setZoom(1, anchor: center)
    }

    private func setZoom(_ zoom: CGFloat, anchor: NSPoint) {
        canvas.commitText()
        let current = window.frame
        let size = NSSize(width: pointSize.width * zoom, height: pointSize.height * zoom)
        let fx = anchor.x / current.width, fy = anchor.y / current.height
        let origin = NSPoint(
            x: current.minX + anchor.x - fx * size.width,
            y: current.minY + anchor.y - fy * size.height
        )
        window.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    func pinNudge(dx: CGFloat, dy: CGFloat) {
        var origin = window.frame.origin
        origin.x += dx
        origin.y += dy
        window.setFrameOrigin(origin)
    }
}

extension PinController: NSWindowDelegate {
    func windowDidResize(_ notification: Notification) {
        if isToolbarVisible { positionToolbar() }
    }
}

/// 窗口关掉后把焦点交还给之前在用的 App。
enum FocusHandoff {
    /// - 当前桌面还有设置窗/结果窗开着：把焦点给它
    /// - 只剩贴图，或那些窗口在别的桌面：只交出前台、不能 hide——hide 会把所有贴图一起藏掉
    /// - 什么都不剩：hide，系统自动激活上一个 App
    static func relinquish() {
        let open = NSApp.windows.filter {
            $0.isVisible && ($0 is PinWindow || $0.styleMask.contains(.titled))
        }
        // 贴图在所有桌面都能关，窗口却可能开在另一个桌面：激活它会把用户拽过去，所以只认当前桌面的
        if let regular = open.first(where: { !($0 is PinWindow) && $0.isOnActiveSpace }) {
            regular.makeKeyAndOrderFront(nil)
        } else if open.isEmpty {
            NSApp.hide(nil)
        } else {
            NSApp.deactivate()
        }
    }
}

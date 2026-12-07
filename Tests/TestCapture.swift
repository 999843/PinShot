import AppKit
import Carbon.HIToolbox

private func allSubviews(of view: NSView) -> [NSView] {
    view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
}

/// 构造一块 2x 屏测试图：左半白、右半浅灰，便于校验裁切区域无错位
private func makeScreenImage(width: Int = 800, height: Int = 600) -> CGImage? {
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // 右上象限（Cocoa 坐标 x>=200, y>=150 → 像素 x>=400, y>=300）涂蓝，检验裁切坐标系
    context.setFillColor(CGColor(red: 0, green: 0.5, blue: 1, alpha: 1))
    context.fill(CGRect(x: width / 2, y: height / 2, width: width / 2, height: height / 2))
    return context.makeImage()
}

private func captureMouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(
        with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
}

private func captureCommandKey(_ char: String) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
        windowNumber: 0, context: nil, characters: char, charactersIgnoringModifiers: char,
        isARepeat: false, keyCode: 0)!
}

private func dragOverlay(_ view: CaptureOverlayView, from a: NSPoint, to b: NSPoint) {
    view.mouseDown(with: captureMouse(.leftMouseDown, a.x, a.y))
    view.mouseDragged(with: captureMouse(.leftMouseDragged, (a.x + b.x) / 2, (a.y + b.y) / 2))
    view.mouseDragged(with: captureMouse(.leftMouseDragged, b.x, b.y))
    view.mouseUp(with: captureMouse(.leftMouseUp, b.x, b.y))
}

func testCapture() {
    guard let screenImage = makeScreenImage() else {
        check(false, "无法构造测试屏幕图")
        return
    }
    // 逻辑尺寸 400×300，像素 800×600（2x），放在全局坐标 (100, 50)
    let screenFrame = NSRect(x: 100, y: 50, width: 400, height: 300)
    let screen = CapturedScreen(frame: screenFrame, image: screenImage, scale: 2)

    func makeSession() -> CaptureSession {
        let session = CaptureSession(screens: [screen])
        session.entries[0].window.orderFront(nil)
        return session
    }

    // ——— 覆盖层窗口配置：严格覆盖全屏不偏移、无系统弹窗动画 ———
    let session = makeSession()
    eq(session.entries[0].window.frame, screenFrame, "覆盖层窗口保持完整屏幕尺寸，不被菜单栏压低")
    eq(session.entries[0].window.animationBehavior, .none, "覆盖层关闭系统默认窗口动画，避免闪跳")

    // ——— 工具条按钮差异：截图选区带「固定」，已贴图窗口不带 ———
    let captureButtons = allSubviews(of: session.toolbar.window.contentView!).compactMap { $0 as? NSButton }
    let pinButton = captureButtons.first { $0.toolTip == "固定到屏幕 ⌘P" }
    check(pinButton != nil, "截图选区工具条包含「固定到屏幕」按钮")

    let dummyPin = PinController(
        image: screenImage, pointSize: NSSize(width: 100, height: 50),
        frame: NSRect(x: 0, y: 0, width: 100, height: 50))
    let pinButtons = allSubviews(of: dummyPin.toolbar.window.contentView!).compactMap { $0 as? NSButton }
    check(pinButtons.first { $0.toolTip == "固定到屏幕 ⌘P" } == nil, "已贴图窗口的工具条不重复出现固定按钮")
    dummyPin.pinClose()

    // ——— 首次框选：误点忽略，有效拖拽后留在选区态并显示工具条，不自动固定 ———
    let view = session.activeView!
    let canvas = session.activeCanvas!
    var pinnedPayload: (CGImage, NSSize, NSRect, AnnotationDocument, AnnotationColor)?
    var closed = 0
    session.onPin = { img, size, frame, doc, color in pinnedPayload = (img, size, frame, doc, color) }
    session.onClose = { closed += 1 }

    dragOverlay(view, from: NSPoint(x: 50, y: 50), to: NSPoint(x: 51, y: 51))
    eq(view.selection, nil, "误点不产生选区")
    eq(session.isToolbarVisible, false, "无选区时不显示工具条")

    dragOverlay(view, from: NSPoint(x: 60, y: 80), to: NSPoint(x: 200, y: 200))
    eq(view.selection, NSRect(x: 60, y: 80, width: 140, height: 120), "首次拖框形成选区")
    eq(session.isToolbarVisible, true, "框选松手后弹出工具条")
    check(pinnedPayload == nil, "框选完成后不直接固定成贴图")
    eq(closed, 0, "框选完成后停留在选区调节态")

    // ——— 自由调节选区：拖角、拖边、拖内部移动、方向键微调、拖外部重框 ———
    // 拖右上角往外扩大 (+40, +30)
    dragOverlay(view, from: NSPoint(x: 200, y: 200), to: NSPoint(x: 240, y: 230))
    eq(view.selection, NSRect(x: 60, y: 80, width: 180, height: 150), "拖右上角可自由扩大选区")

    // 拖左边往右收窄 (+20)
    dragOverlay(view, from: NSPoint(x: 60, y: 150), to: NSPoint(x: 80, y: 150))
    eq(view.selection, NSRect(x: 80, y: 80, width: 160, height: 150), "拖左边框可自由收窄选区")

    // 拖内部整体平移 (+20, -10)
    dragOverlay(view, from: NSPoint(x: 150, y: 150), to: NSPoint(x: 170, y: 140))
    eq(view.selection, NSRect(x: 100, y: 70, width: 160, height: 150), "拖选区内部平移且尺寸不变")

    // 方向键微调
    session.pinNudge(dx: 5, dy: 10)
    eq(view.selection, NSRect(x: 105, y: 80, width: 160, height: 150), "方向键微调选区位置")

    // 未标注时在外部拖框重新选择
    dragOverlay(view, from: NSPoint(x: 20, y: 20), to: NSPoint(x: 320, y: 260))
    eq(view.selection, NSRect(x: 20, y: 20, width: 300, height: 240), "未标注时拖外部可重新框选")

    // ——— 标注后再调选区：标注紧贴原画面不漂移，裁切后坐标自动换算 ———
    canvas.tool = .rectangle
    canvas.color = .green
    dragOverlay(view, from: NSPoint(x: 100, y: 100), to: NSPoint(x: 180, y: 160))
    eq(canvas.document.items.count, 1, "选区内可正常画标注")
    eq(canvas.document.items.first?.shape, .rectangle(CGRect(x: 100, y: 100, width: 80, height: 60)), "标注按覆盖层坐标存储")

    // Esc 先退出工具，不关闭截图
    canvas.handleEscape()
    eq(canvas.tool, nil, "Esc 先退出标注工具回到选区调节态")
    eq(closed, 0, "退出工具时不关闭截图")

    // 退出工具后继续调整左/下边界到 (60, 50)
    dragOverlay(view, from: NSPoint(x: 20, y: 20), to: NSPoint(x: 60, y: 50))
    eq(view.selection, NSRect(x: 60, y: 50, width: 260, height: 210), "标注后退出工具仍可自由调节选区")

    // ——— 点击工具栏「固定」按钮：转成贴图并保留标注、坐标对齐、默认收起工具条 ———
    pinButton?.performClick(nil)
    eq(closed, 1, "点击固定后关闭截图覆盖层")
    if let (img, size, frame, doc, color) = pinnedPayload {
        eq(img.width, 520, "裁切宽度按 2x 像素输出（260×2）")
        eq(img.height, 420, "裁切高度按 2x 像素输出（210×2）")
        eq(size, NSSize(width: 260, height: 210), "点尺寸与选区一致")
        eq(frame, NSRect(x: 160, y: 100, width: 260, height: 210), "贴图落在全局屏幕原位（screenFrame + selection）")
        eq(color, .green, "沿用当前选中的标注颜色")
        eq(
            doc.items.first?.shape, .rectangle(CGRect(x: 40, y: 50, width: 80, height: 60)),
            "标注坐标相对新选区原点 (60, 50) 平移为 (40, 50)，严丝合缝")
        // 核验裁切图像素：右上象限在屏幕点 (200..400, 150..300) 是蓝色，落在新图右侧偏上
        let rep = NSBitmapImageRep(cgImage: img)
        let bluePixel = rep.colorAt(x: 400, y: 40)?.usingColorSpace(.sRGB)
        check((bluePixel?.blueComponent ?? 0) > 0.8 && (bluePixel?.redComponent ?? 1) < 0.2,
              "裁切图像素内容与屏幕选区一致")

        // 传入 PinController 后标注可继续撤销/恢复
        let pin = PinController(image: img, pointSize: size, frame: frame, document: doc, color: color)
        eq(pin.canvas.document.items.count, 1, "贴图接管选区标注")
        pin.canvas.undo()
        eq(pin.canvas.document.items.count, 0, "固定后仍可撤销截图阶段画的标注")
        pin.canvas.redo()
        eq(pin.canvas.document.items.count, 1, "固定后仍可恢复截图阶段画的标注")
        pin.show(showToolbar: false)
        eq(pin.isToolbarVisible, false, "固定成贴图后工具条默认收起")
        pin.pinClose()
    } else {
        check(false, "点击固定按钮后未回调 onPin")
    }

    // ——— ⌘P 快捷键同样触发固定 ———
    let session2 = makeSession()
    var pinnedByKey = false
    session2.onPin = { _, _, _, _, _ in pinnedByKey = true }
    dragOverlay(session2.activeView!, from: NSPoint(x: 50, y: 50), to: NSPoint(x: 150, y: 150))
    eq(session2.activeCanvas!.performKeyEquivalent(with: captureCommandKey("p")), true, "选区态 ⌘P 被截获")
    eq(pinnedByKey, true, "⌘P 触发固定到屏幕")

    // ——— 取字：传入原始无标注裁切图并关闭覆盖层 ———
    let session3 = makeSession()
    var recognized: CGImage?
    session3.onRecognize = { recognized = $0 }
    dragOverlay(session3.activeView!, from: NSPoint(x: 20, y: 20), to: NSPoint(x: 120, y: 100))
    session3.activeCanvas!.tool = .rectangle
    dragOverlay(session3.activeView!, from: NSPoint(x: 30, y: 30), to: NSPoint(x: 100, y: 80))
    let ocrButton = allSubviews(of: session3.toolbar.window.contentView!)
        .compactMap { $0 as? NSButton }
        .first { $0.toolTip?.hasPrefix("取字") == true }
    ocrButton?.performClick(nil)
    if let raw = recognized {
        eq(raw.width, 200, "取字收到选区大小的原始裁切图")
        eq(raw.height, 160, "取字裁切图高度正确")
        // 矩形边线 x=30pt 对应裁切图 x=10pt=20px，原始图应仍是纯白，未被红色标注污染
        let rep = NSBitmapImageRep(cgImage: raw)
        let c = rep.colorAt(x: 20, y: rep.pixelsHigh - 1 - 60)?.usingColorSpace(.sRGB)
        check((c?.redComponent ?? 0) > 0.95 && (c?.greenComponent ?? 0) > 0.95, "取字图不含标注")
    } else {
        check(false, "点击取字未回调 onRecognize")
    }

    // ——— 复制并关闭（独立剪贴板） ———
    let session4 = makeSession()
    let board = NSPasteboard(name: NSPasteboard.Name("pinshot-capture-test-\(UUID().uuidString)"))
    session4.pasteboard = board
    var closed4 = 0
    session4.onClose = { closed4 += 1 }
    dragOverlay(session4.activeView!, from: NSPoint(x: 20, y: 20), to: NSPoint(x: 120, y: 100))
    session4.activeCanvas!.tool = .rectangle
    dragOverlay(session4.activeView!, from: NSPoint(x: 30, y: 30), to: NSPoint(x: 100, y: 80))
    _ = session4.activeCanvas!.performKeyEquivalent(with: captureCommandKey("c"))
    if let png = board.data(forType: .png), let rep = NSBitmapImageRep(data: png) {
        eq(rep.pixelsWide, 200, "选区态 ⌘C 复制出选区原图分辨率 PNG")
        eq(rep.pixelsHigh, 160, "选区态 ⌘C 复制高度正确")
        // 矩形左边线 x=30pt → 裁切图 x=10pt=20px，应为红色
        let c = rep.colorAt(x: 20, y: rep.pixelsHigh - 1 - 60)?.usingColorSpace(.sRGB)
        check((c?.redComponent ?? 0) > 0.8 && (c?.greenComponent ?? 1) < 0.45, "选区态复制图带标注")
    } else {
        check(false, "选区态 ⌘C 未写入剪贴板 PNG")
    }
    eq(closed4, 1, "选区态 ⌘C 复制后关闭截图覆盖层")
    board.releaseGlobally()
}

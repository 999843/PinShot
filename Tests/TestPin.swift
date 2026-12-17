import AppKit
import Carbon.HIToolbox

private func allSubviews(of view: NSView) -> [NSView] {
    view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
}

/// 纯白测试图：像素尺寸 200×100，按 2x 屏对应 100×50 点
private func whiteImage(width: Int = 200, height: Int = 100) -> CGImage? {
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
}

/// 读像素。参数是左下原点的像素坐标（和图像点坐标同向），内部换成 NSBitmapImageRep 的左上原点。
private func isRed(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Bool {
    guard let c = rep.colorAt(x: x, y: rep.pixelsHigh - 1 - y)?.usingColorSpace(.sRGB) else { return false }
    return c.redComponent > 0.8 && c.greenComponent < 0.45 && c.blueComponent < 0.45
}

private func isWhite(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Bool {
    guard let c = rep.colorAt(x: x, y: rep.pixelsHigh - 1 - y)?.usingColorSpace(.sRGB) else { return false }
    return c.redComponent > 0.95 && c.greenComponent > 0.95 && c.blueComponent > 0.95
}

private func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) -> NSEvent {
    NSEvent.mouseEvent(
        with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
}

private func commandKey(_ char: String, shift: Bool = false) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown, location: .zero,
        modifierFlags: shift ? [.command, .shift] : [.command], timestamp: 0,
        windowNumber: 0, context: nil, characters: char,
        charactersIgnoringModifiers: shift ? char.uppercased() : char,
        isARepeat: false, keyCode: 0)!
}

/// 在画布上拖一下（窗口坐标）
private func drag(_ canvas: PinCanvasView, from a: NSPoint, to b: NSPoint) {
    canvas.mouseDown(with: mouse(.leftMouseDown, a.x, a.y))
    canvas.mouseDragged(with: mouse(.leftMouseDragged, (a.x + b.x) / 2, (a.y + b.y) / 2))
    canvas.mouseDragged(with: mouse(.leftMouseDragged, b.x, b.y))
    canvas.mouseUp(with: mouse(.leftMouseUp, b.x, b.y))
}

func testPin() {
    guard let image = whiteImage() else {
        check(false, "无法构造测试图")
        return
    }
    let pointSize = NSSize(width: 100, height: 50)
    let origin = NSPoint(x: 300, y: 300)
    let pin = PinController(
        image: image, pointSize: pointSize, frame: NSRect(origin: origin, size: pointSize))
    let canvas = pin.canvas
    var closed = 0
    pin.onClose = { _ in closed += 1 }

    // ——— 固定是全局的 ———
    check(pin.window.collectionBehavior.contains(.canJoinAllSpaces), "贴图出现在所有桌面，切桌面不消失")
    check(pin.window.collectionBehavior.contains(.fullScreenAuxiliary), "贴图能盖在全屏 App 上")
    check(pin.toolbar.window.collectionBehavior.contains(.canJoinAllSpaces), "工具条跟着贴图出现在所有桌面")

    // ——— 画形状 ———
    canvas.tool = .rectangle
    drag(canvas, from: NSPoint(x: 10, y: 10), to: NSPoint(x: 60, y: 40))
    eq(canvas.document.items.map(\.shape), [.rectangle(CGRect(x: 10, y: 10, width: 50, height: 30))],
       "选了矩形工具后拖动画出矩形")
    drag(canvas, from: NSPoint(x: 10, y: 10), to: NSPoint(x: 11, y: 11))
    eq(canvas.document.items.count, 1, "误点不产生标注")

    // ——— ⌘ 快捷键 ———
    eq(canvas.performKeyEquivalent(with: commandKey("z")), true, "⌘Z 被贴图接住")
    eq(canvas.document.items.map(\.shape), [], "⌘Z 撤销")
    _ = canvas.performKeyEquivalent(with: commandKey("z", shift: true))
    eq(canvas.document.items.count, 1, "⌘⇧Z 恢复")
    canvas.undo()
    _ = canvas.performKeyEquivalent(with: commandKey("y"))
    eq(canvas.document.items.count, 1, "⌘Y 也能恢复（Snipaste 习惯）")
    eq(canvas.performKeyEquivalent(with: commandKey("k")), false, "无关 ⌘ 组合放行")

    // ——— 文字 ———
    // 文字放在矩形外面：按在矩形边线上是拖动矩形，不是写字
    canvas.tool = .text
    canvas.mouseDown(with: mouse(.leftMouseDown, 66, 48))
    eq(canvas.isEditingText, true, "文字工具点击后进入输入")
    if let field = canvas.subviews.compactMap({ $0 as? NSTextField }).first {
        field.stringValue = "看这里"
        eq(canvas.performKeyEquivalent(with: commandKey("z")), false,
           "输入中 ⌘Z 留给输入框，不撤销标注")
        canvas.commitText()
    } else {
        check(false, "文字工具点击后没有出现输入框")
    }
    eq(canvas.document.items.last?.shape, .text("看这里", origin: CGPoint(x: 66, y: 48)), "文字落成标注")
    eq(canvas.isEditingText, false, "提交后退出输入")

    canvas.mouseDown(with: mouse(.leftMouseDown, 50, 20))
    canvas.commitText()
    eq(canvas.document.items.count, 2, "空文字不落成标注")

    canvas.mouseDown(with: mouse(.leftMouseDown, 50, 20))
    canvas.subviews.compactMap { $0 as? NSTextField }.first?.stringValue = "不要了"
    canvas.handleEscape()
    eq(canvas.document.items.count, 2, "输入中 Esc 丢弃这段文字")
    eq(canvas.tool, .text, "Esc 先取消输入，不退出工具")

    // ——— Esc 逐层退出 ———
    canvas.handleEscape()
    eq(canvas.tool, nil, "第二下 Esc 退出工具")
    eq(closed, 0, "退出工具时不关闭贴图")

    // ——— 缩放：显示变了，标注坐标不变 ———
    pin.pinZoom(by: 2, anchor: NSPoint(x: 50, y: 25))
    eq(pin.window.frame, NSRect(x: 250, y: 275, width: 200, height: 100),
       "以锚点为中心放大 2 倍，锚点不动")
    eq(canvas.zoom, 2, "画布跟着窗口放大")
    let before = canvas.document.items.count
    canvas.tool = .arrow
    drag(canvas, from: NSPoint(x: 40, y: 40), to: NSPoint(x: 120, y: 80))
    eq(canvas.document.items.count, before + 1, "放大后照样能画")
    eq(canvas.document.items.last?.shape, .arrow(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 60, y: 40)),
       "放大后画的标注按原图坐标存")

    // 放大状态下离屏渲染，箭头杆中点应该是红的
    if let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) {
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        let s = CGFloat(rep.pixelsWide) / canvas.bounds.width
        // 箭头杆中点：图像坐标 (40, 30) → 视图坐标 ×2
        check(isRed(rep, Int(40 * 2 * s), Int(30 * 2 * s)), "放大后的画布上箭头画在对应位置")
    } else {
        check(false, "无法离屏渲染画布")
    }

    pin.pinZoom(by: 1000, anchor: .zero)
    eq(pin.window.frame.width, pointSize.width * PinController.maxZoom, "放大有上限")
    pin.pinZoom(by: 0.0001, anchor: .zero)
    check(min(pin.window.frame.width, pin.window.frame.height) >= 24 - 0.001, "缩小有下限，至少还能点到")
    pin.pinResetZoom()
    eq(pin.window.frame.size, pointSize, "中键/复位回到原始大小")

    // ——— 导出：原图分辨率，标注画在对应位置 ———
    canvas.tool = nil
    guard let composite = pin.compositeImage() else {
        check(false, "合成失败")
        return
    }
    eq(composite.width, 200, "导出宽度等于原图像素")
    eq(composite.height, 100, "导出高度等于原图像素")
    let rep = NSBitmapImageRep(cgImage: composite)
    // 矩形 (10,10,50,30) 点 → 左边线在 x=10pt = 20px；取左边线中段
    check(isRed(rep, 20, 50), "导出图里矩形左边线是红的")
    // 矩形内部避开箭头 (20,20)→(60,40)，文字在矩形外：取 (55, 13) 点
    check(isWhite(rep, 110, 26), "导出图里矩形内部保持原样")
    check(isWhite(rep, 180, 90), "导出图里没标注的地方保持原样")

    if let plain = AnnotationRenderer.composite(image: image, pointSize: pointSize, items: []) {
        check(isWhite(NSBitmapImageRep(cgImage: plain), 20, 50), "无标注时导出原图")
    }

    // ——— 复制：写进独立的剪贴板，不碰用户的系统剪贴板 ———
    let board = NSPasteboard(name: NSPasteboard.Name("pinshot-test-\(UUID().uuidString)"))
    eq(pin.copy(to: board), true, "复制成功")
    if let png = board.data(forType: .png), let copied = NSBitmapImageRep(data: png) {
        eq(copied.pixelsWide, 200, "剪贴板里是原图分辨率的 PNG")
        check(isRed(copied, 20, 50), "剪贴板里的图带标注")
    } else {
        check(false, "剪贴板里没有 PNG")
    }
    check(board.data(forType: .tiff) != nil, "剪贴板同时带 TIFF，兼容只认 TIFF 的 App")
    board.releaseGlobally()

    // ——— 工具条 ———
    let buttons = allSubviews(of: pin.toolbar.window.contentView!).compactMap { $0 as? NSButton }
    func button(_ tip: String) -> NSButton? { buttons.first { $0.toolTip == tip } }

    button("椭圆")?.performClick(nil)
    eq(canvas.tool, .ellipse, "点工具条按钮选中工具")
    button("椭圆")?.performClick(nil)
    eq(canvas.tool, nil, "再点一次取消选中")
    eq(button("撤销 ⌘Z")?.isEnabled, true, "有标注时撤销按钮可用")
    eq(button("恢复 ⌘⇧Z")?.isEnabled, false, "没撤销过时恢复按钮不可用")

    // ——— 颜色 ———
    eq(canvas.color, .red, "新贴图默认红色")
    eq(canvas.document.items.first?.color, .red, "默认画出来是红色")
    check(button("颜色") != nil, "工具条有颜色按钮")
    pin.toolbar.chooseColor(.blue)
    eq(canvas.color, .blue, "从工具条选颜色后画布用新颜色")
    canvas.tool = .rectangle
    drag(canvas, from: NSPoint(x: 80, y: 5), to: NSPoint(x: 95, y: 45))
    canvas.tool = nil
    eq(canvas.document.items.last?.color, .blue, "之后画的标注是新颜色")
    eq(canvas.document.items.first?.color, .red, "已经画好的标注不变色")
    if let image = pin.compositeImage() {
        // 蓝色矩形左边线 x=80pt → 160px，取 y=10pt → 20px
        let rep = NSBitmapImageRep(cgImage: image)
        let c = rep.colorAt(x: 160, y: rep.pixelsHigh - 1 - 20)?.usingColorSpace(.sRGB)
        check((c?.blueComponent ?? 0) > 0.8 && (c?.redComponent ?? 1) < 0.3, "导出图里按标注自己的颜色画")
    }
    canvas.color = .green
    eq(pin.toolbar.selectedColor, .green, "画布颜色变了工具条跟着变")

    pin.setToolbarVisible(true)
    canvas.tool = .arrow
    pin.pinToggleToolbar()
    eq(pin.isToolbarVisible, false, "空格收起工具条")
    eq(canvas.tool, nil, "收起工具条同时退出标注")

    // ——— 没有工具时 Esc 关闭贴图 ———
    canvas.handleEscape()
    eq(closed, 1, "无工具时 Esc 关闭贴图")
    eq(pin.window.isVisible, false, "关闭后窗口不可见")

    testCopyCloses(image: image, pointSize: pointSize)
    testEditExisting(image: image, pointSize: pointSize)
    testColorPalette(image: image, pointSize: pointSize)
}

private func click(_ canvas: PinCanvasView, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) {
    canvas.mouseDown(with: mouse(.leftMouseDown, x, y, clicks: clicks))
    canvas.mouseUp(with: mouse(.leftMouseUp, x, y, clicks: clicks))
}

private func editingField(_ canvas: PinCanvasView) -> NSTextField? {
    canvas.subviews.compactMap { $0 as? NSTextField }.first
}

/// 画好之后再改：拖动已有标注、重新编辑文字
private func testEditExisting(image _: CGImage, pointSize _: NSSize) {
    // 用大一点的图，选中框、四角都落在画布内
    guard let image = whiteImage(width: 400, height: 200) else { return check(false, "无法构造测试图") }
    let pointSize = NSSize(width: 200, height: 100)
    let pin = PinController(
        image: image, pointSize: pointSize,
        frame: NSRect(origin: NSPoint(x: 300, y: 300), size: pointSize))
    var closed = 0
    pin.onClose = { _ in closed += 1 }
    pin.window.orderFront(nil)
    let canvas = pin.canvas
    func shapes() -> [Annotation] { canvas.document.items.map(\.shape) }

    // ——— 拖动形状 ———
    canvas.tool = .rectangle
    drag(canvas, from: NSPoint(x: 10, y: 10), to: NSPoint(x: 40, y: 30))
    let original = Annotation.rectangle(CGRect(x: 10, y: 10, width: 30, height: 20))
    eq(shapes(), [original], "先画一个矩形")
    check(AnnotationRenderer.hitTest(canvas.document.items, at: CGPoint(x: 25, y: 20), tolerance: 5) == nil,
          "矩形内部不算点中，大框里照样能拖贴图、画别的")

    canvas.tool = nil
    let pinFrame = pin.window.frame
    drag(canvas, from: NSPoint(x: 10, y: 20), to: NSPoint(x: 25, y: 25))
    let moved = Annotation.rectangle(CGRect(x: 25, y: 15, width: 30, height: 20))
    eq(shapes(), [moved], "没选工具时拖标注边线是挪标注")
    eq(pin.window.frame, pinFrame, "挪标注时贴图不动")
    canvas.undo()
    eq(shapes(), [original], "挪动一步就能撤销")
    canvas.redo()

    canvas.tool = .arrow
    drag(canvas, from: NSPoint(x: 55, y: 25), to: NSPoint(x: 60, y: 25))
    eq(shapes(), [.rectangle(CGRect(x: 30, y: 15, width: 30, height: 20))],
       "选着别的工具时拖已有标注也是挪，不会画出新形状")

    canvas.tool = nil
    drag(canvas, from: NSPoint(x: 30, y: 25), to: NSPoint(x: 31, y: 25))
    eq(shapes().first, .rectangle(CGRect(x: 30, y: 15, width: 30, height: 20)), "手抖 1pt 不算挪")

    // ——— 文字：单击选中，再点编辑 ———
    canvas.tool = .text
    canvas.mouseDown(with: mouse(.leftMouseDown, 70, 80))
    editingField(canvas)?.stringValue = "你好"
    canvas.commitText()
    eq(shapes().count, 2, "写一段文字")
    let hello = Annotation.text("你好", origin: CGPoint(x: 70, y: 80))
    let bounds = AnnotationRenderer.textBounds("你好", origin: CGPoint(x: 70, y: 80), fontSize: 18)
    let inside = NSPoint(x: bounds.midX, y: bounds.midY)

    canvas.color = .blue
    click(canvas, inside.x, inside.y)
    eq(canvas.isEditingText, false, "单击文字只是选中，不进入编辑")
    eq(canvas.selectedIndex, 1, "单击文字选中它")
    eq(canvas.selectionFrame(), bounds.insetBy(dx: -4, dy: -4), "选中后虚线框圈住文字")
    eq(canvas.selectionZone(at: NSPoint(x: bounds.minX - 4, y: bounds.midY)), .edge, "框的边是挪动区")
    eq(canvas.selectionZone(at: NSPoint(x: bounds.maxX + 4, y: bounds.minY - 4)), .corner(.bottomRight),
       "框的角是缩放区")
    eq(canvas.selectionZone(at: inside), .inside, "框内")

    click(canvas, inside.x, inside.y)
    eq(canvas.isEditingText, true, "已选中的文字再点一下进入编辑")
    eq(canvas.selectedIndex, nil, "编辑时不显示选中框")
    eq(editingField(canvas)?.stringValue, "你好", "编辑框带着原文")
    eq(editingField(canvas)?.currentEditor()?.selectedRange, NSRange(location: 2, length: 0),
       "光标在末尾，直接续写不会覆盖原文")
    eq(canvas.color, .red, "编辑已有文字时颜色切到它自己的颜色")
    editingField(canvas)?.stringValue = "你好呀"
    canvas.commitText()
    eq(shapes().count, 2, "续写是原地替换，不多出一个标注")
    eq(shapes().last, .text("你好呀", origin: CGPoint(x: 70, y: 80)), "续写后的内容")
    canvas.undo()
    eq(shapes().last, hello, "续写可以撤销")
    canvas.redo()

    canvas.tool = nil
    canvas.mouseDown(with: mouse(.leftMouseDown, inside.x, inside.y, clicks: 2))
    eq(canvas.isEditingText, true, "双击文字直接进入编辑")
    eq(closed, 0, "双击文字不会关闭贴图")
    editingField(canvas)?.stringValue = "不要了"
    canvas.handleEscape()
    eq(shapes().last, .text("你好呀", origin: CGPoint(x: 70, y: 80)), "编辑中 Esc 保留原文")

    // ——— 拖框的边挪位置 ———
    click(canvas, inside.x, inside.y)
    let edge = NSPoint(x: canvas.selectionFrame()!.minX + 1, y: inside.y)
    drag(canvas, from: edge, to: NSPoint(x: edge.x - 20, y: edge.y + 5))
    eq(canvas.isEditingText, false, "拖动不进入编辑")
    eq(shapes().last, .text("你好呀", origin: CGPoint(x: 50, y: 85)), "拖虚线框的边挪动文字")
    eq(canvas.selectedIndex, 1, "挪完仍保持选中")

    // ——— 拖角等比缩放 ———
    let before = AnnotationRenderer.textBounds("你好呀", origin: CGPoint(x: 50, y: 85), fontSize: 18)
    let corner = NSPoint(x: canvas.selectionFrame()!.maxX, y: canvas.selectionFrame()!.minY)
    drag(canvas, from: corner, to: NSPoint(x: corner.x + before.width * 0.5, y: corner.y - before.height * 0.5))
    if case .text(_, let origin, let fontSize) = shapes().last! {
        check(abs(fontSize - 27) < 0.01, "右下角往外拖 1.5 倍，字号 18 → 27（实际 \(fontSize)）")
        eq(origin, CGPoint(x: 50, y: 85), "拖右下角时左上角不动")
    } else {
        check(false, "缩放后不是文字了")
    }
    canvas.undo()
    eq(shapes().last, .text("你好呀", origin: CGPoint(x: 50, y: 85)), "缩放一步就能撤销")

    click(canvas, inside.x - 20, inside.y + 5)
    let topLeft = NSPoint(x: canvas.selectionFrame()!.minX, y: canvas.selectionFrame()!.maxY)
    drag(canvas, from: topLeft, to: NSPoint(x: topLeft.x + before.width * 0.25, y: topLeft.y - before.height * 0.25))
    if case .text(let string, let origin, let fontSize) = shapes().last! {
        check(abs(fontSize - 13.5) < 0.01, "左上角往里拖，等比缩小（实际 \(fontSize)）")
        let after = AnnotationRenderer.textBounds(string, origin: origin, fontSize: fontSize)
        check(abs(after.maxX - before.maxX) < 0.5 && abs(after.minY - before.minY) < 0.5, "拖左上角时右下角不动")
    }
    drag(canvas, from: NSPoint(x: canvas.selectionFrame()!.maxX, y: canvas.selectionFrame()!.minY),
         to: NSPoint(x: -500, y: 500))
    if case .text(_, _, let fontSize) = shapes().last! {
        eq(fontSize, Annotation.fontSizeRange.lowerBound, "缩到最小有下限，不会缩没")
    }
    canvas.undo()
    canvas.undo()

    // ——— 取消选中、删除 ———
    click(canvas, inside.x - 20, inside.y + 5)
    eq(canvas.selectedIndex, 1, "重新选中")
    canvas.handleEscape()
    eq(canvas.selectedIndex, nil, "Esc 先取消选中")
    eq(pin.window.isVisible, true, "取消选中的那下 Esc 不关闭贴图")

    click(canvas, inside.x - 20, inside.y + 5)
    canvas.tool = .rectangle
    eq(canvas.selectedIndex, nil, "切换工具取消选中")
    canvas.tool = nil

    click(canvas, inside.x - 20, inside.y + 5)
    canvas.keyDown(with: NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
        characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", isARepeat: false,
        keyCode: UInt16(kVK_Delete))!)
    eq(shapes().count, 1, "Delete 删掉选中的文字")
    canvas.undo()
    eq(shapes().count, 2, "删掉的文字能撤销回来")

    // ——— 文字工具下也一样：单击选中，拖动挪位置 ———
    canvas.tool = .text
    click(canvas, inside.x - 20, inside.y + 5)
    eq(canvas.isEditingText, false, "文字工具下单击已有文字也是选中，不新建输入框")
    eq(canvas.selectedIndex, 1, "文字工具下单击已有文字选中它")
    pin.pinClose()
}

/// 颜色面板：点画笔按钮弹出、选色收起、Esc / 点别处 / 点其他按钮都会收起
private func testColorPalette(image: CGImage, pointSize: NSSize) {
    let pin = PinController(
        image: image, pointSize: pointSize,
        frame: NSRect(origin: NSPoint(x: 300, y: 300), size: pointSize))
    var closed = 0
    pin.onClose = { _ in closed += 1 }
    pin.window.orderFront(nil)
    pin.setToolbarVisible(true)
    let toolbar = pin.toolbar
    let buttons = allSubviews(of: toolbar.window.contentView!).compactMap { $0 as? NSButton }
    guard let colorButton = buttons.first(where: { $0.toolTip == "颜色" }) else {
        check(false, "工具条上没有颜色按钮")
        return
    }

    colorButton.performClick(nil)
    eq(toolbar.isPaletteVisible, true, "点画笔按钮弹出颜色面板")
    check(toolbar.palette.window.frame.maxY <= toolbar.window.frame.minY,
          "工具条在贴图下方时面板往下弹，不盖住工具条")
    let swatches = allSubviews(of: toolbar.palette.window.contentView!).compactMap { $0 as? ColorSwatch }
    eq(swatches.map(\.color), AnnotationColor.allCases, "面板里是六种颜色")
    eq(swatches.first { $0.isSelectedColor }?.color, .red, "当前颜色带选中环")

    swatches.first { $0.color == .green }?.performClick(nil)
    eq(pin.canvas.color, .green, "点色块换颜色")
    eq(toolbar.isPaletteVisible, false, "选完颜色面板收起")

    colorButton.performClick(nil)
    colorButton.performClick(nil)
    eq(toolbar.isPaletteVisible, false, "再点画笔按钮收起面板")

    colorButton.performClick(nil)
    pin.canvas.handleEscape()
    eq(toolbar.isPaletteVisible, false, "Esc 先收起面板")
    eq(closed, 0, "收起面板的那下 Esc 不关闭贴图")

    colorButton.performClick(nil)
    pin.canvas.tool = .rectangle
    click(pin.canvas, 50, 25)
    eq(toolbar.isPaletteVisible, false, "点贴图收起面板")

    colorButton.performClick(nil)
    buttons.first { $0.toolTip == "椭圆" }?.performClick(nil)
    eq(toolbar.isPaletteVisible, false, "点工具条上其他按钮收起面板")

    colorButton.performClick(nil)
    pin.setToolbarVisible(false)
    eq(toolbar.isPaletteVisible, false, "收起工具条时面板一起收起")
    pin.pinClose()
}

/// 复制即关闭：⌘C、回车、工具条按钮三个入口都要复制成功并关掉贴图
private func testCopyCloses(image: CGImage, pointSize: NSSize) {
    func makePin() -> (PinController, NSPasteboard, () -> Int) {
        let pin = PinController(
            image: image, pointSize: pointSize,
            frame: NSRect(origin: NSPoint(x: 300, y: 300), size: pointSize))
        let board = NSPasteboard(name: NSPasteboard.Name("pinshot-test-\(UUID().uuidString)"))
        pin.pasteboard = board
        var closed = 0
        pin.onClose = { _ in closed += 1 }
        pin.window.orderFront(nil)
        return (pin, board, { closed })
    }

    let returnKey = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
        keyCode: UInt16(kVK_Return))!

    let entries: [(String, (PinController) -> Void)] = [
        ("⌘C", { _ = $0.canvas.performKeyEquivalent(with: commandKey("c")) }),
        ("回车", { $0.canvas.keyDown(with: returnKey) }),
        ("工具条复制按钮", { pin in
            allSubviews(of: pin.toolbar.window.contentView!)
                .compactMap { $0 as? NSButton }
                .first { $0.toolTip?.hasPrefix("复制") == true }?
                .performClick(nil)
        }),
    ]
    for (name, trigger) in entries {
        let (pin, board, closedCount) = makePin()
        trigger(pin)
        check(board.data(forType: .png) != nil, "\(name) 复制了图片")
        eq(closedCount(), 1, "\(name) 复制后关闭贴图")
        eq(pin.window.isVisible, false, "\(name) 复制后窗口不可见")
        board.releaseGlobally()
    }

    // 输入标注文字时回车只确认文字，不能顺手把贴图复制关掉
    let (pin, board, closedCount) = makePin()
    pin.canvas.tool = .text
    pin.canvas.mouseDown(with: mouse(.leftMouseDown, 20, 40))
    if let field = pin.canvas.subviews.compactMap({ $0 as? NSTextField }).first {
        field.stringValue = "备注"
        _ = pin.canvas.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
    }
    eq(pin.canvas.document.items.count, 1, "输入中回车确认文字")
    eq(closedCount(), 0, "输入中回车不触发复制关闭")
    check(board.data(forType: .png) == nil, "输入中回车不写剪贴板")
    board.releaseGlobally()
}

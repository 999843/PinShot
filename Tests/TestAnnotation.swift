import AppKit

/// 标注模型与贴图摆放都是纯逻辑，直接断言。
func testAnnotationModel() {
    // ——— 拖拽生成形状 ———
    eq(
        Annotation.shape(.rectangle, from: CGPoint(x: 60, y: 40), to: CGPoint(x: 10, y: 10)),
        .rectangle(CGRect(x: 10, y: 10, width: 50, height: 30)),
        "反方向拖出的矩形被规整成正宽高")
    eq(
        Annotation.shape(.ellipse, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 20, y: 30)),
        .ellipse(CGRect(x: 0, y: 0, width: 20, height: 30)),
        "椭圆同矩形，按外接矩形存")
    eq(
        Annotation.shape(.rectangle, from: .zero, to: CGPoint(x: 2, y: 50)), nil,
        "过窄的拖拽当误点丢掉")
    eq(
        Annotation.shape(.arrow, from: .zero, to: CGPoint(x: 4, y: 0)), nil,
        "过短的箭头当误点丢掉")
    eq(
        Annotation.shape(.arrow, from: CGPoint(x: 5, y: 5), to: CGPoint(x: 50, y: 5)),
        .arrow(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 50, y: 5)),
        "箭头保留方向（起点 → 终点）")
    eq(
        Annotation.shape(.text, from: .zero, to: CGPoint(x: 50, y: 50)), nil,
        "文字不走拖拽")

    // ——— 撤销 / 恢复 ———
    let a = Annotation.rectangle(CGRect(x: 0, y: 0, width: 10, height: 10))
    let b = Annotation.arrow(from: .zero, to: CGPoint(x: 10, y: 10))
    let c = Annotation.text("c", origin: .zero)

    var doc = AnnotationDocument()
    eq(doc.canUndo, false, "新文档不可撤销")
    doc.undo()
    eq(doc.items.map(\.shape), [], "空栈撤销无副作用")

    doc.add(a)
    doc.add(b)
    doc.undo()
    eq(doc.items.map(\.shape), [a], "撤销去掉最后一个")
    eq(doc.canRedo, true, "撤销后可恢复")
    doc.redo()
    eq(doc.items.map(\.shape), [a, b], "恢复加回来")

    doc.undo()
    doc.add(c)
    eq(doc.items.map(\.shape), [a, c], "撤销后做新操作")
    eq(doc.canRedo, false, "新操作清空恢复栈")
    doc.undo()
    doc.undo()
    eq(doc.items.map(\.shape), [], "连续撤销到底")
    eq(doc.canUndo, false, "到底后不可再撤销")

    // ——— 整体坐标平移（含撤销/恢复栈） ———
    var shifted = AnnotationDocument()
    shifted.add(.rectangle(CGRect(x: 110, y: 220, width: 30, height: 20)), color: .red)
    shifted.add(.arrow(from: CGPoint(x: 120, y: 230), to: CGPoint(x: 160, y: 250)), color: .blue)
    shifted.undo()
    var movedDoc = shifted.offsetBy(dx: -100, dy: -200)
    eq(movedDoc.items.map(\.shape), [.rectangle(CGRect(x: 10, y: 20, width: 30, height: 20))], "当前标注按偏移平移")
    movedDoc.redo()
    eq(movedDoc.items.last?.shape, .arrow(from: CGPoint(x: 20, y: 30), to: CGPoint(x: 60, y: 50)), "恢复栈标注一并平移")
    movedDoc.undo()
    movedDoc.undo()
    eq(movedDoc.items.count, 0, "撤销栈结构保持一致")
}

func testCaptureSelection() {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)

    // ——— 创建与规整 ———
    eq(
        CaptureSelection.make(from: CGPoint(x: 300, y: 500), to: CGPoint(x: 100, y: 200), in: bounds),
        CGRect(x: 100, y: 200, width: 200, height: 300), "反方向拖框被规整为正宽高")
    eq(
        CaptureSelection.make(from: CGPoint(x: -50, y: 900), to: CGPoint(x: 1200, y: -20), in: bounds),
        bounds, "拖出屏幕外自动夹紧到屏幕边界")
    eq(CaptureSelection.isValid(CGRect(x: 0, y: 0, width: 3, height: 50)), false, "过窄不构成有效选区")
    eq(CaptureSelection.isValid(CGRect(x: 0, y: 0, width: 10, height: 10)), true, "足够大即有效")

    // ——— 命中测试：四角优先 → 四边 → 内部 → 外部 ———
    let rect = CGRect(x: 100, y: 200, width: 200, height: 100)
    eq(CaptureSelection.hitTest(rect, at: CGPoint(x: 100, y: 300)), .handle(.topLeft), "命中左上角")
    eq(CaptureSelection.hitTest(rect, at: CGPoint(x: 300, y: 200)), .handle(.bottomRight), "命中右下角")
    eq(CaptureSelection.hitTest(rect, at: CGPoint(x: 103, y: 297)), .handle(.topLeft), "角容差内优先于边")
    eq(CaptureSelection.hitTest(rect, at: CGPoint(x: 100, y: 230)), .handle(.left), "左边框任意处可拖")
    eq(CaptureSelection.hitTest(rect, at: CGPoint(x: 300, y: 260)), .handle(.right), "右边框任意处可拖")
    eq(CaptureSelection.hitTest(rect, at: CGPoint(x: 180, y: 300)), .handle(.top), "上边框任意处可拖")
    eq(CaptureSelection.hitTest(rect, at: CGPoint(x: 240, y: 200)), .handle(.bottom), "下边框任意处可拖")
    eq(CaptureSelection.hitTest(rect, at: CGPoint(x: 200, y: 250)), .inside, "选区内部")
    eq(CaptureSelection.hitTest(rect, at: CGPoint(x: 50, y: 50)), .outside, "选区外部")

    // ——— 8 方向缩放 ———
    eq(
        CaptureSelection.resized(from: rect, handle: .left, delta: CGVector(dx: -20, dy: 50), in: bounds),
        CGRect(x: 80, y: 200, width: 220, height: 100), "拖左边只改左边界，忽略垂直位移")
    eq(
        CaptureSelection.resized(from: rect, handle: .topRight, delta: CGVector(dx: 30, dy: 40), in: bounds),
        CGRect(x: 100, y: 200, width: 230, height: 140), "拖右上角同时扩展右和上")
    eq(
        CaptureSelection.resized(from: rect, handle: .bottomLeft, delta: CGVector(dx: 500, dy: 500), in: bounds),
        CGRect(x: 290, y: 290, width: 10, height: 10), "缩到最小保留 10pt 不塌陷")
    eq(
        CaptureSelection.resized(from: rect, handle: .right, delta: CGVector(dx: 2000, dy: 0), in: bounds),
        CGRect(x: 100, y: 200, width: 900, height: 100), "放大不超出屏幕右边界")

    // ——— 平移 ———
    eq(
        CaptureSelection.moved(from: rect, delta: CGVector(dx: 50, dy: -30), in: bounds),
        CGRect(x: 150, y: 170, width: 200, height: 100), "整体平移保持尺寸不变")
    eq(
        CaptureSelection.moved(from: rect, delta: CGVector(dx: 2000, dy: -500), in: bounds),
        CGRect(x: 800, y: 0, width: 200, height: 100), "平移贴边时不压缩尺寸")

    // ——— 像素裁切换算（2x Retina，Cocoa 左下原点 → CGImage 左上原点） ———
    let crop = CaptureSelection.pixelCropRect(
        selection: CGRect(x: 100, y: 200, width: 300, height: 150),
        screenSize: CGSize(width: 1000, height: 800),
        imageWidth: 2000, imageHeight: 1600
    )
    // maxY = 350 → 距顶 800 - 350 = 450pt → 900px
    eq(crop, CGRect(x: 200, y: 900, width: 600, height: 300), "2x 屏 Cocoa 坐标正确换算为左上原点像素框")
}

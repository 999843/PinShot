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
}

func testPinPlacement() {
    let size = NSSize(width: 100, height: 50)
    let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)

    func frame(_ down: NSPoint?, _ up: NSPoint?, fallback: NSPoint = .zero) -> NSRect {
        PinPlacement.frame(
            imageSize: size, down: down, up: up, fallback: fallback, screenFrame: screen)
    }

    // 四个方向拖框，贴图都应盖在框上（Cocoa 坐标 y 向上）
    let expected = NSRect(x: 200, y: 300, width: 100, height: 50)
    eq(frame(NSPoint(x: 200, y: 350), NSPoint(x: 300, y: 300)), expected, "左上 → 右下")
    eq(frame(NSPoint(x: 300, y: 300), NSPoint(x: 200, y: 350)), expected, "右下 → 左上")
    eq(frame(NSPoint(x: 300, y: 350), NSPoint(x: 200, y: 300)), expected, "右上 → 左下")
    eq(frame(NSPoint(x: 200, y: 300), NSPoint(x: 300, y: 350)), expected, "左下 → 右上")

    // 鼠标坐标和截图尺寸差 1～2 点（系统取整）时，以松开点为锚，尺寸以截图为准
    eq(
        frame(NSPoint(x: 201.6, y: 351.4), NSPoint(x: 300, y: 300)),
        expected, "尺寸取截图本身，不取鼠标框")

    // 点选窗口：没有拖动，以点击处为中心
    eq(
        frame(NSPoint(x: 500, y: 400), NSPoint(x: 501, y: 401)),
        NSRect(x: 451, y: 376, width: 100, height: 50), "点击（非拖框）时以松开点为中心")
    eq(
        frame(nil, nil, fallback: NSPoint(x: 500, y: 400)),
        NSRect(x: 450, y: 375, width: 100, height: 50), "完全没记到鼠标时用兜底点")
    eq(
        frame(nil, nil, fallback: NSPoint(x: 990, y: 5)),
        NSRect(x: 900, y: 0, width: 100, height: 50), "兜底位置收进屏幕内")
}

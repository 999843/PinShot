# PinShot

> **仅 macOS 13+**（Apple Silicon / Intel）。实现依赖 Vision、AppKit、Carbon 等 Apple 专有框架，
> Windows / Linux 无法运行，也没有移植计划。
> Windows 上请用微软官方免费的 **PowerToys → Text Extractor**，功能等价。

macOS 菜单栏截图小工具：**一个快捷键**框选 → 截图钉在屏幕上（贴图）→ 画框、画圈、箭头、写字 → 复制 / 保存，
或者一键「取字」把图里的文字识别出来。贴图交互参照 Snipaste。

- **离线**：走系统 Vision 框架，不联网、不上传、无 API 费用
- **无依赖**：框选复用系统 `screencapture -i`，不自绘覆盖层
- **贴回原位**：贴图出现在你刚框的位置上，和原内容严丝合缝
- **常驻菜单栏**：不占 Dock
- **可开机启动**：设置里开关，状态与系统「登录项」同源，不会各存一份

## 下载

👉 [**最新版本**](https://github.com/999843/PinShot/releases/latest) — universal（Apple Silicon + Intel），需要 macOS 13+

解压后把 `PinShot.app` 拖进「应用程序」，然后**在终端执行一次**：

```bash
xattr -dr com.apple.quarantine "/Applications/PinShot.app"
```

这一步不能省：本 App 未经 Apple 公证（公证要 99 美元/年的开发者账号，自用工具不值当），
从浏览器下载的文件带 quarantine 标记，不解除会被 macOS 拦成「已损坏」。

之后打开 App、按 `⌃⇧T`，按提示授权屏幕录制，再退出重开一次即可。

## 构建

只需要 Command Line Tools，不需要完整 Xcode：

```bash
./build.sh              # 当前架构
./build.sh --universal  # arm64 + x86_64 胖二进制
```

产物在 `build/PinShot.app`，拖进 `/Applications` 即可。

打 tag 会触发 GitHub Actions 自动构建并发布 Release：

```bash
git tag v0.3.0 && git push origin v0.3.0
```

## 测试

```bash
./test.sh
```

不需要 GUI 会话、不联网、**不改动系统设置**（不会真的注册登录项），也不碰系统剪贴板。196 条断言，分七组：

| 分组 | 覆盖内容 |
|---|---|
| `TextCleanup` | 该保留换行 / 该合并的各类输入；含两个已知取舍的 characterization 断言，行为一变就失败，提醒改动者是有意改进还是误伤 |
| `HotKeyConfig` | 合法性判定、显示名与修饰键顺序、Carbon 掩码转换、UserDefaults 往返 |
| `ShortcutRecorderView` | 录制状态机：进出录制态、⌘ 组合的截获、`Esc` 取消、收尾幂等 |
| `SettingsWindow` | 捕获后方框是否已显示新组合（「快捷键改不了」的回归点）、失败回滚、关窗收尾 |
| `Annotation` | 拖拽生成形状（规整方向、丢弃误点）、撤销/恢复栈 |
| `PinPlacement` | 四个方向拖框都能贴回原位、点选窗口与兜底位置 |
| `Pin` | 合成鼠标/键盘事件驱动画布：画形状、写文字、⌘Z/⌘⇧Z、Esc 逐层退出、缩放后坐标不变；导出图逐像素检查标注位置和颜色；切换颜色只影响之后画的标注；拖动已有标注、文字的选中框（拖边挪动、拖角等比缩放、Delete 删除）与重新编辑、颜色面板的弹出与收起；复制写进独立剪贴板验证；⌘C / 回车 / 按钮复制后都关闭贴图，输入文字时回车不误触 |

界面相关的几组靠**离屏渲染**做：录制控件是 `NSView`，可以直接合成鼠标/键盘事件驱动，再把控件渲染成位图与参照控件逐字节比对。这类视图状态缺陷以前只能手点复现。参照控件必须挂进同一个窗口再渲染——`bitmapImageRepForCachingDisplay` 按视图的 backing scale 出图，游离的视图在 Retina 上会拿到 1x，比出来的像素数都不一样。

**未覆盖**：真实的登录项注册（会改动系统设置，只能手动验证）、深色模式下的外观，
以及贴图的真实拖动、焦点切换、多显示器摆放（只能手测）。

## 使用

按 **⌃⇧T**（默认，可在设置里改）→ 框选 → 截图变成贴图，钉在原位、置顶，下方带标注工具条。
也可以点菜单栏图标选「截图」。

**贴图**

| 操作 | 作用 |
|---|---|
| 左键拖动 | 移动贴图（没选标注工具时） |
| 滚轮 / 触控板滚动 | 以鼠标为中心缩放；中键点一下复原 |
| 方向键 | 移动 1 点 |
| 空格 | 显示 / 隐藏标注工具条 |
| `⌘C` 或 `Enter` | 复制图片（带标注，原图分辨率）并关闭贴图 |
| `⌘S` | 保存图片（带标注），贴图保留 |
| 双击、`Esc`、`⌘W` | 关闭贴图 |
| 右键 | 菜单：取字、复制并关闭、保存、工具条、关闭 |

**标注**：工具条上选矩形、椭圆、箭头或文字，左键拖动即画（文字是点一下再输入，`Enter` 确认）。
工具条上的画笔按钮弹出颜色面板（红、黄、绿、蓝、黑、白，默认红色），换色只影响之后画的标注。
画好的标注按住拖动就能挪位置（矩形、椭圆按在边线上）。单击文字出现虚线框：拖边挪位置、拖四角等比缩放、`Delete` 删除；双击或再点一下接着编辑，删空即删除。
`⌘Z` 撤销、`⌘⇧Z`（或 `⌘Y`）恢复。再点一次同一工具、按 `Esc` 或右键都能退出标注回到移动模式。
`Esc` 逐层退出：先取消正在输入的文字，再退出工具，最后才关闭贴图。

**取字**：工具条上的「取字」按钮（或右键菜单）对**原始截图**做识别，标注不会干扰结果，弹出确认窗：

- 结果**可直接编辑**，改掉误识别再复制
- **「合并段落」**：OCR 是按图像上的视觉行返回的，一段话会被切成好几行。点一下接回段落，`⌘Z` 可撤销。
  刻意做成手动按钮而不是自动执行——代码块、列表、表格需要保留换行，自动猜必然猜错
- `Enter` 复制并关闭，`Esc` 取消

## 设置

菜单栏图标 → **设置…**（或 `⌘,`）。两项：全局快捷键、开机启动。

### 快捷键

点一下方框，按下想用的组合，立即生效并记住。三条规则：

- **必须包含 `⌃` `⌥` `⌘` 中至少一个**。只有 `⇧` 或纯字母会把正常打字也一起拦下来，会被拒绝（响一声）
- 录制中按 `Esc` 取消
- 组合被别的 App 占用时会提示，并**自动退回原来那个** —— 不会让你落到没有快捷键可用的状态

### 开机启动

勾上「登录时自动启动」即登记为系统登录项。这里刻意**不在本地另存一份开关状态**，
显示的就是「系统设置 → 通用 → 登录项」里的真实条目，两边改哪边都同步。

两点注意：

- **先放进「应用程序」再勾选。** 登记的是 App 当前所在路径；在 `build/` 里勾选的话，
  日后清掉构建目录，开机启动就跟着失效了。
- 若勾选后弹窗提示**还需要在系统设置里批准**（以前在系统设置里禁用过这个 App 就会这样），
  点窗口里的「打开登录项设置」去批准一次。只登记不批准不会真正开机启动。

## 首次运行

系统会要求**屏幕录制**权限：系统设置 → 隐私与安全性 → 屏幕录制，勾上 PinShot，然后**重启 App**。

## 让权限不再反复失效

默认 ad-hoc 签名（`codesign --sign -`）下，**每次重建都会重新索要屏幕录制权限**：TCC 对 ad-hoc App 按 cdhash 认人，代码一变 cdhash 就变，系统当成一个新 App。系统设置里那条旧记录会残留、看着是开的，实际对不上。

只在你还要继续改代码时才需要根治。做一张自签名证书即可：

1. 打开「钥匙串访问」→ 菜单栏「钥匙串访问 → 证书助理 → 创建证书…」
2. 名称填 **`PinShot Signing`**，身份类型「自签名根证书」，证书类型 **「代码签名」**
3. 创建完成后验证：`security find-identity -v -p codesigning` 应能看到它

之后 `./build.sh` 会自动改用它签名（输出 `🔏 稳定证书签名`），权限跨重建保留。
证书名想换的话，用 `PINSHOT_SIGN_ID=你的名字 ./build.sh`。

**权限已经乱掉时的清理**：在系统设置 → 隐私与安全性 → 录屏与系统录音里，选中 PinShot 点 `−` 删除旧记录，再重启 App 重新授权一次。

## 其他限制

- 不做长截图、马赛克、画笔、取色、贴图旋转/透明度 —— 第一版只做最常用的矩形、椭圆、箭头、文字，固定红色。
- 按空格切到「窗口截图」模式时拿不到框选位置，贴图会出现在点击处附近，而不是原位。

## 改配置

| 想改什么 | 改哪里 |
|---|---|
| 快捷键 | 菜单栏 → 设置…（**不用改代码**） |
| 默认快捷键 | `Sources/HotKeyConfig.swift` 的 `fallback` |
| 识别语言 | `Sources/TextRecognizer.swift` 的 `defaultLanguages` |
| 应用图标 | `Icon/icon.svg`，`./build.sh` 检测到改动会自动重新生成 icns |
| 版本号 | `Resources/Info.plist` 的 `CFBundleShortVersionString`。**手工维护、与 git tag 无关联**，打 tag 发版前记得一起改，否则发出去的版本号会对不上 |

## 结构

```
Sources/
├── main.swift                 入口
├── AppDelegate.swift          菜单栏 + 快捷键注册 + 流程编排
├── HotKey.swift               Carbon 全局热键（不需要辅助功能权限）
├── HotKeyConfig.swift         快捷键模型 + UserDefaults 持久化
├── ShortcutRecorderView.swift 快捷键录制控件
├── SettingsWindow.swift       设置窗口（快捷键 + 开机启动）
├── LoginItem.swift            开机启动，封装 SMAppService
├── ScreenCapture.swift        调用 screencapture -i
├── TextRecognizer.swift       Vision OCR
├── TextCleanup.swift          段落合并
├── ResultWindow.swift         取字确认窗
├── PinPlacement.swift         记录框选位置（轮询鼠标）+ 贴图摆放
├── PinController.swift        贴图窗口：移动、缩放、复制、保存、关闭
├── PinCanvasView.swift        贴图画布：底图 + 标注绘制、鼠标键盘交互
├── PinToolbar.swift           标注工具条
├── Annotation.swift           标注模型 + 撤销栈（纯值类型）
└── AnnotationRenderer.swift   标注绘制与「截图 + 标注」合成

Tests/                         单元测试，不进 App 产物
├── main.swift                 极简断言框架 + 运行器
├── TestTextCleanup.swift
├── TestHotKeyConfig.swift
├── TestShortcutRecorder.swift
├── TestSettingsWindow.swift
├── TestAnnotation.swift       标注模型 + 贴图摆放
└── TestPin.swift              贴图交互与导出

build.sh                       构建 App
test.sh                        跑测试（./test.sh）

Icon/
├── icon.svg                   图标源文件，改这个
└── make-icon.swift            SVG → icns，用 NSImage 光栅化，无外部依赖
```

## License

[MIT](LICENSE)

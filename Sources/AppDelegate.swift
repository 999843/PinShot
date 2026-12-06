import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var hotKey: HotKey?
    private var hotKeyConfig = HotKeyStore.load()
    private var hotKeyMenuItem: NSMenuItem?

    private let resultWindow = ResultWindow()
    private let settingsWindow = SettingsWindow()
    private var isCapturing = false
    private var captureSession: CaptureSession?
    private var pins: [PinController] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildStatusItem()
        wireSettings()

        if !registerHotKey(hotKeyConfig) {
            alert(
                "快捷键 \(hotKeyConfig.displayName) 注册失败",
                info: "可能已被其他 App 占用。可以从菜单栏「设置…」换一个，或直接点菜单栏图标触发。"
            )
        }
    }

    // MARK: - 菜单栏

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(
            systemSymbolName: "pin", accessibilityDescription: "PinShot"
        )

        let menu = NSMenu()
        let capture = NSMenuItem(
            title: "截图", action: #selector(startCaptureFromMenu), keyEquivalent: ""
        )
        capture.target = self
        menu.addItem(capture)

        let hotKeyItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        hotKeyItem.isEnabled = false
        menu.addItem(hotKeyItem)
        hotKeyMenuItem = hotKeyItem
        updateHotKeyMenuItem()

        menu.addItem(.separator())
        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(
            NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        )

        item.menu = menu
        statusItem = item
    }

    private func updateHotKeyMenuItem() {
        hotKeyMenuItem?.title = "快捷键 \(hotKeyConfig.displayName)"
    }

    // MARK: - 快捷键

    private func wireSettings() {
        settingsWindow.onChange = { [weak self] in self?.apply($0) }
        settingsWindow.onToggleLaunchAtLogin = { [weak self] in self?.applyLaunchAtLogin($0) }
        settingsWindow.onRecordingChange = { [weak self] isRecording in
            // 录制期间必须注销：否则按下当前快捷键会直接触发截图，新组合永远录不进来
            if isRecording {
                self?.hotKey = nil
            } else {
                self?.restoreHotKeyIfNeeded()
            }
        }
    }

    private func apply(_ config: HotKeyConfig) {
        let previous = hotKeyConfig
        guard config != previous else {
            restoreHotKeyIfNeeded()
            return
        }

        guard registerHotKey(config) else {
            _ = registerHotKey(previous) // 注册不上就退回原来那个，不能让用户失去快捷键
            settingsWindow.revert(to: previous)
            alert("\(config.displayName) 无法注册", info: "这个组合可能已被系统或其他 App 占用，换一个试试。")
            return
        }

        hotKeyConfig = config
        HotKeyStore.save(config)
        updateHotKeyMenuItem()
    }

    /// 先释放旧的再注册，否则注册同一组合必然失败
    private func registerHotKey(_ config: HotKeyConfig) -> Bool {
        hotKey = nil
        hotKey = HotKey(keyCode: config.keyCode, modifiers: config.modifiers) { [weak self] in
            self?.startCapture()
        }
        return hotKey != nil
    }

    private func restoreHotKeyIfNeeded() {
        guard hotKey == nil else { return }
        _ = registerHotKey(hotKeyConfig)
    }

    @objc private func openSettings() {
        // 登录项状态每次现读，用户可能刚在系统设置里改过
        settingsWindow.show(hotKey: hotKeyConfig, launchAtLogin: LoginItem.isEnabled)
    }

    // MARK: - 开机启动

    private func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.setEnabled(enabled)
        } catch {
            settingsWindow.setLaunchAtLogin(LoginItem.isEnabled) // 拨回系统里的真实状态
            alert(
                enabled ? "无法开启开机启动" : "无法关闭开机启动",
                info: error.localizedDescription
            )
            return
        }

        settingsWindow.setLaunchAtLogin(LoginItem.isEnabled)
        if enabled, LoginItem.state == .needsApproval { promptLoginItemApproval() }
    }

    /// 登记成功但系统要用户亲自批准——多半是以前在系统设置里禁用过这个 App
    private func promptLoginItemApproval() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "还需要在系统设置里批准"
        alert.informativeText = "PinShot 已登记为登录项，但系统要你亲自批准之后才会真正开机启动。"
        alert.addButton(withTitle: "打开登录项设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn { LoginItem.openSystemSettings() }
    }

    // MARK: - 主流程

    /// 从菜单栏点进来时等菜单淡出后再截屏，避免把菜单残影冻进画面里
    @objc private func startCaptureFromMenu() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.startCapture()
        }
    }

    @objc private func startCapture() {
        guard !isCapturing, captureSession == nil else { return }
        let targets = ScreenCapture.currentDisplayTargets()
        guard !targets.isEmpty else { return }
        isCapturing = true

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let screens = ScreenCapture.captureAllScreens(targets: targets)
            DispatchQueue.main.async {
                guard let self else { return }
                guard !screens.isEmpty else {
                    self.isCapturing = false
                    self.alert(
                        "截图失败",
                        info: "未能获取屏幕画面，请确认已在「系统设置 → 隐私与安全性 → 屏幕录制」中授权 PinShot。"
                    )
                    return
                }
                self.beginCaptureSession(screens: screens)
            }
        }
    }

    private func beginCaptureSession(screens: [CapturedScreen]) {
        let session = CaptureSession(screens: screens)
        session.onClose = { [weak self] in
            self?.captureSession = nil
            self?.isCapturing = false
        }
        session.onPin = { [weak self] image, pointSize, frame, document, color in
            self?.openPin(image: image, pointSize: pointSize, frame: frame, document: document, color: color)
        }
        session.onRecognize = { [weak self] image in
            self?.recognize(image)
        }
        captureSession = session
        session.start()
    }

    /// 把选区画面及已有标注固定为屏幕贴图，落在原位
    private func openPin(
        image: CGImage, pointSize: NSSize, frame: NSRect, document: AnnotationDocument, color: AnnotationColor
    ) {
        let pin = PinController(
            image: image, pointSize: pointSize, frame: frame, document: document, color: color
        )
        pin.onClose = { [weak self] closed in self?.pins.removeAll { $0 === closed } }
        pin.onRecognize = { [weak self] in self?.recognize($0) }
        pins.append(pin)
        pin.show(showToolbar: false)
    }

    private func recognize(_ image: CGImage) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try TextRecognizer.recognize(image) }
            DispatchQueue.main.async { self?.present(result) }
        }
    }

    private func present(_ result: Result<String, Error>) {
        switch result {
        case .success(let text):
            // 空结果也进确认窗，窗内会显示「未识别到文字」，比弹 alert 打断轻
            resultWindow.show(text: text)
        case .failure(let error):
            alert("识别失败", info: error.localizedDescription)
        }
    }

    private func alert(_ message: String, info: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.runModal()
    }
}

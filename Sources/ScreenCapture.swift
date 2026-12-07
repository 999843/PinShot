import AppKit
import ImageIO

/// 单个屏幕的冻结画面，供全屏截图选区覆盖层显示与裁切。
struct CapturedScreen {
    let frame: NSRect
    let image: CGImage
    let scale: CGFloat
    let colorSpace: NSColorSpace?

    init(frame: NSRect, image: CGImage, scale: CGFloat, colorSpace: NSColorSpace? = nil) {
        self.frame = frame
        self.image = image
        self.scale = scale
        self.colorSpace = colorSpace
    }
}

enum ScreenCapture {
    struct DisplayTarget {
        let frame: NSRect
        let quartzBounds: CGRect
        let scale: CGFloat
        let colorSpace: NSColorSpace?
    }

    /// 必须在主线程调用，收集当前所有连接显示器的逻辑区域与缩放比。
    static func currentDisplayTargets() -> [DisplayTarget] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                as? CGDirectDisplayID else { return nil }
            return DisplayTarget(
                frame: screen.frame,
                quartzBounds: CGDisplayBounds(id),
                scale: screen.backingScaleFactor,
                colorSpace: screen.colorSpace
            )
        }
    }

    /// 后台并发截取所有屏幕画面（保留显示器色彩配置与 Retina 分辨率）。
    /// 调用系统 `screencapture -x -t tiff -R<x,y,w,h>`：兼容 macOS 13+，无外部依赖，
    /// 不触发 ScreenCaptureKit 的月度重授权弹窗。
    static func captureAllScreens(targets: [DisplayTarget]) -> [CapturedScreen] {
        guard !targets.isEmpty else { return [] }
        var results = Array<CapturedScreen?>(repeating: nil, count: targets.count)
        let lock = NSLock()
        let group = DispatchGroup()

        for (index, target) in targets.enumerated() {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                guard let image = captureRect(target.quartzBounds) else { return }
                let screen = CapturedScreen(
                    frame: target.frame, image: image, scale: target.scale, colorSpace: target.colorSpace
                )
                lock.lock()
                results[index] = screen
                lock.unlock()
            }
        }
        group.wait()
        return results.compactMap { $0 }
    }

    private static func captureRect(_ rect: CGRect) -> CGImage? {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pinshot-\(UUID().uuidString).tiff")
        defer { try? FileManager.default.removeItem(at: url) }

        let x = Int(rect.origin.x.rounded())
        let y = Int(rect.origin.y.rounded())
        let w = Int(rect.width.rounded())
        let h = Int(rect.height.rounded())
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -R 与坐标紧贴，避免副屏负坐标（如 -1920）被 getopt 当成命令行选项
        process.arguments = ["-x", "-t", "tiff", "-R\(x),\(y),\(w),\(h)", url.path]

        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()

        guard process.terminationStatus == 0,
              let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return image
    }
}

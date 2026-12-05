import AppKit
import SwiftUI

private final class EngineMount {
    let directory: URL
    private let temporaryRoot: URL?
    private var mounted: Bool

    private init(directory: URL, temporaryRoot: URL? = nil) {
        self.directory = directory
        self.temporaryRoot = temporaryRoot
        self.mounted = temporaryRoot != nil
    }

    static func open() throws -> EngineMount {
        if let override = ProcessInfo.processInfo.environment["MEDIA_ENGINE_DIR"], !override.isEmpty {
            let directory = URL(fileURLWithPath: override, isDirectory: true)
            try validate(directory)
            return EngineMount(directory: directory)
        }
        guard let image = Bundle.main.resourceURL?.appendingPathComponent("MediaEngines.dmg"),
              FileManager.default.fileExists(atPath: image.path) else {
            throw NSError(domain: "MediaEngines", code: 1, userInfo: [NSLocalizedDescriptionKey: "应用缺少资源解析引擎，请重新安装资源下载器。"])
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MediaDownloader-\(UUID().uuidString)", isDirectory: true)
        let point = root.appendingPathComponent("engines", isDirectory: true)
        try FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)
        do {
            try runHDI(["attach", "-nobrowse", "-readonly", "-plist", "-mountpoint", point.path, image.path])
            try validate(point)
            return EngineMount(directory: point, temporaryRoot: root)
        } catch {
            let failedMount = EngineMount(directory: point, temporaryRoot: root)
            failedMount.close()
            throw error
        }
    }

    private static func validate(_ directory: URL) throws {
        for tool in ["yt-dlp", "ffmpeg", "ffprobe", "deno"] {
            guard FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent(tool).path) else {
                throw NSError(domain: "MediaEngines", code: 2, userInfo: [NSLocalizedDescriptionKey: "资源解析引擎不完整：缺少 \(tool)。"])
            }
        }
    }

    func close() {
        guard mounted else { return }
        guard let temporaryRoot,
              directory.deletingLastPathComponent().standardizedFileURL == temporaryRoot.standardizedFileURL else { return }
        do {
            do { try Self.runHDI(["detach", directory.path], timeout: 3) }
            catch { try Self.runHDI(["detach", "-force", directory.path], timeout: 3) }
            mounted = false
            try? FileManager.default.removeItem(at: temporaryRoot)
        } catch {
            // Preserve our private root when the operating system could not detach it.
            FileHandle.standardError.write(Data("资源下载器：卸载私有引擎失败，已保留临时挂载点。\n".utf8))
        }
    }

    private static func runHDI(_ arguments: [String], timeout: TimeInterval = 20) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        guard ended.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            throw NSError(domain: "MediaEngines", code: 3, userInfo: [NSLocalizedDescriptionKey: "启动资源解析引擎超时，请重新打开资源下载器。"])
        }
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "MediaEngines", code: 4, userInfo: [NSLocalizedDescriptionKey: "无法加载资源解析引擎，请重新打开或重新安装资源下载器。"])
        }
    }
}

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var panel: FloatingPanel?
    private var model: DownloaderModel?
    private var service: MediaService?
    private var engineMount: EngineMount?
    private var launchTask: Task<Void, Never>?
    private var terminating = false
    private var exitConfirmation: NSAlert?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let menu = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "退出资源下载器", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let editMenu = NSMenu(title: "编辑")
        for (title, selector, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            editMenu.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }
        let editItem = NSMenuItem(title: "编辑", action: nil, keyEquivalent: "")
        editItem.submenu = editMenu
        menu.addItem(editItem)
        NSApp.mainMenu = menu
        launchTask = Task { [weak self] in
            do {
                let mount = try await Task.detached(priority: .userInitiated) { try EngineMount.open() }.value
                guard let self else { mount.close(); return }
                self.launchTask = nil
                if self.terminating {
                    mount.close()
                    NSApp.reply(toApplicationShouldTerminate: true)
                    return
                }
                self.engineMount = mount
                let service = MediaService(engineDirectory: mount.directory)
                self.service = service
                self.showPanel(service: service)
            } catch {
                guard let self else { return }
                self.launchTask = nil
                if self.terminating {
                    NSApp.reply(toApplicationShouldTerminate: true)
                    return
                }
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "资源下载器无法启动"
                MediaDiagnostics.record(stage: "startup_failure", message: error.localizedDescription)
                alert.informativeText = "请重新打开资源下载器；仍无法启动时请重新安装。"
                alert.addButton(withTitle: "退出")
                alert.runModal()
                self.quit()
            }
        }
    }

    private func showPanel(service: MediaService) {
        let model = DownloaderModel(service: service)
        self.model = model
        let panel = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 86), styleMask: [.borderless], backing: .buffered, defer: false)
        self.panel = panel
        panel.delegate = self
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.title = "资源下载器"
        let hosting = NSHostingView(rootView: DownloaderView(model: model, quit: { [weak self] in self?.quit() }))
        panel.contentView = hosting
        model.layoutChanged = { [weak self] in
            DispatchQueue.main.async { self?.resizePanel() }
        }
        panel.center()
        if let screen = panel.screen { panel.setFrameTopLeftPoint(NSPoint(x: panel.frame.minX, y: screen.visibleFrame.maxY - 170)) }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        resizePanel()
        if CommandLine.arguments.contains("--verify-download-exit") {
            model.busy = true
            model.downloading = true
            model.status = "正在验证下载退出保护…"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, let panel = self.panel,
                      let escape = NSEvent.keyEvent(with: .keyDown, location: .zero,
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else { exit(1) }
                NSApp.postEvent(escape, atStart: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    guard model.downloading, panel.isVisible else { exit(1) }
                    print("Verified download Esc ignored")
                    fflush(stdout)
                    self.scheduleExitDiagnostic {
                        guard let alert = self.exitConfirmation else { exit(1) }
                        print("Verified download close confirmation shown")
                        self.scheduleExitDiagnostic {
                            guard self.exitConfirmation == nil, model.downloading, panel.isVisible else { exit(1) }
                            print("Verified continue download kept window open")
                            self.scheduleExitDiagnostic {
                                guard let alert = self.exitConfirmation else { exit(1) }
                                print("Verified explicit download exit confirmed")
                                fflush(stdout)
                                alert.buttons[1].performClick(nil)
                            }
                            self.quit()
                        }
                        alert.buttons[0].performClick(nil)
                    }
                    self.quit()
                }
            }
        }
        if CommandLine.arguments.contains("--verify-window") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, let panel = self.panel, panel.isVisible,
                      !self.applicationShouldTerminateAfterLastWindowClosed(NSApp) else {
                    fputs("FAIL floating panel lifecycle\n", stderr)
                    exit(1)
                }
                print("Verified visible floating panel after auxiliary window close")
                fflush(stdout)
                guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero,
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else {
                    exit(1)
                }
                NSApp.postEvent(escape, atStart: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    guard panel.isVisible else { exit(1) }
                    print("Verified idle Esc does not close the window")
                    print("Verified Command-Q exit requested")
                    fflush(stdout)
                    guard let commandQ = NSEvent.keyEvent(with: .keyDown, location: .zero,
                        modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: panel.windowNumber, context: nil, characters: "q",
                        charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12) else { exit(1) }
                    NSApp.postEvent(commandQ, atStart: false)
                }
            }
        }
    }

    private func resizePanel() {
        guard let panel, let hosting = panel.contentView else { return }
        hosting.layoutSubtreeIfNeeded()
        guard let visible = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        model?.maximumContentHeight = min(720, max(86, visible.height - 32))
        hosting.layoutSubtreeIfNeeded()
        let frame = clampedPanelFrame(current: panel.frame, desiredHeight: hosting.fittingSize.height, visibleFrame: visible)
        panel.setFrame(frame, display: true, animate: false)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { quit(); return false }
    // A system input-assistant window can close while our floating panel is still visible.
    // Exit only through our explicit close/Cmd-Q handlers.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if CommandLine.arguments.contains("--verify-download-exit") { fputs("Exit diagnostic downloading=\(model?.downloading ?? false)\n", stderr) }
        if launchTask != nil {
            terminating = true
            launchTask?.cancel()
            // Finish the bounded mount attempt and detach before exiting.
            return .terminateLater
        }
        if exitConfirmation != nil { return .terminateLater }
        if model?.downloading == true {
            guard let panel else { return .terminateCancel }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "正在下载，确定要退出吗？"
            alert.informativeText = "退出将取消当前下载。已保存的文件会保留。"
            alert.addButton(withTitle: "继续下载")
            alert.addButton(withTitle: "退出")
            alert.buttons[1].hasDestructiveAction = true
            exitConfirmation = alert
            alert.beginSheetModal(for: panel) { [weak self] response in
                if CommandLine.arguments.contains("--verify-download-exit") { fputs("Exit diagnostic response=\(response.rawValue)\n", stderr) }
                self?.exitConfirmation = nil
                NSApp.reply(toApplicationShouldTerminate: response == .alertSecondButtonReturn)
            }
            return .terminateLater
        }
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        terminating = true
        launchTask?.cancel()
        model?.cancelWork(clearStatus: true)
        service?.cancel()
        engineMount?.close()
    }
    private func scheduleExitDiagnostic(_ action: @escaping @MainActor () -> Void) {
        // Termination runs a modal loop, so diagnostic button clicks must use its run-loop modes.
        let timer = Timer(timeInterval: 0.4, repeats: false) { _ in MainActor.assumeIsolated { action() } }
        RunLoop.main.add(timer, forMode: .common)
    }
    private func quit() { NSApp.terminate(nil) }
}

// Support diagnostics use the same private mount path as normal startup, without opening a window.
if CommandLine.arguments.contains("--verify-engines") {
    do {
        let mount = try EngineMount.open()
        defer { mount.close() }
        for name in ["yt-dlp", "ffmpeg", "ffprobe", "deno"] {
            let process = Process()
            process.executableURL = mount.directory.appendingPathComponent(name)
            process.arguments = [name.hasPrefix("ff") ? "-version" : "--version"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "MediaEngines", code: 5, userInfo: [NSLocalizedDescriptionKey: "引擎自检失败：" + name])
            }
            print("Verified engine: " + name)
        }
    } catch {
        fputs(error.localizedDescription + "\n", stderr)
        exit(1)
    }
    exit(0)
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
}

import Foundation

struct OfflineOfficeComponent: Sendable {
    let image: URL?
    var legacyImage: URL? = nil

    static let legacyFormats = ["doc", "ppt"]

    func convert(_ source: URL, format: String, to output: URL, workspace: URL) throws {
        let legacy = Self.legacyFormats.contains(format)
        guard let image = legacy ? legacyImage : image else {
            throw PDFWorkflowError(L10n.text("插件缺少离线转换组件，请重新安装 PDF 转换插件。"))
        }

        let fm = FileManager.default
        let mount = fm.temporaryDirectory.appendingPathComponent("NiuMa-OfflineOffice-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: mount, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var mounted = false
        defer {
            if mounted {
                let detached = (try? diskImage(["detach", mount.path])) == 0
                mounted = !detached && (try? diskImage(["detach", "-force", mount.path])) != 0
            }
            if !mounted { try? fm.removeItem(at: mount) }
        }

        guard try diskImage(["attach", image.path, "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path]) == 0 else {
            throw PDFWorkflowError(L10n.text("无法加载应用内的离线转换组件。"))
        }
        mounted = true

        let executable = mount.appendingPathComponent(legacy ? "LegacyOffice.app/Contents/MacOS/soffice" : "office-pdf")
        guard fm.isExecutableFile(atPath: executable.path) else {
            throw PDFWorkflowError(L10n.text("应用内的离线转换组件不完整。"))
        }
        let logURL = workspace.appendingPathComponent("converter.log")
        try Data().write(to: logURL)
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }
        let process = Process()
        let generatedPDF: URL?
        let converterArguments: [String]
        var environment = [
            "HOME": NSHomeDirectory(),
            "PATH": "/usr/bin:/bin",
            "TMPDIR": workspace.path,
            "FILEE_DATA_DIR": workspace.path
        ]
        if legacy {
            let exportDirectory = workspace.appendingPathComponent("legacy-output", isDirectory: true)
            try fm.createDirectory(at: exportDirectory, withIntermediateDirectories: false)
            let profile = workspace.appendingPathComponent("office-profile", isDirectory: true)
            let filter = format == "doc" ? "writer_pdf_Export" : "impress_pdf_Export"
            converterArguments = [
                "-env:UserInstallation=\(profile.absoluteString)",
                "--headless", "--convert-to", "pdf:\(filter)", "--outdir", exportDirectory.path, source.path
            ]
            environment["FONTCONFIG_FILE"] = mount.appendingPathComponent("fonts.conf").path
            environment["XDG_CACHE_HOME"] = workspace.path
            generatedPDF = exportDirectory.appendingPathComponent(source.deletingPathExtension().lastPathComponent + ".pdf")
        } else {
            converterArguments = [format, source.path, output.path]
            generatedPDF = nil
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", "(version 1) (allow default) (deny network*)", executable.path] + converterArguments
        process.currentDirectoryURL = workspace
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log
        process.standardError = log
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 240, execute: timeout)
        defer { timeout.cancel() }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw PDFWorkflowError(L10n.text("离线转换失败，请检查源文件是否完整后重试。"))
        }
        if let generatedPDF {
            guard fm.isReadableFile(atPath: generatedPDF.path) else {
                throw PDFWorkflowError(L10n.text("无法转换此旧版 Office 文件，请确认文件完整且未设置打开密码。"))
            }
            try fm.moveItem(at: generatedPDF, to: output)
        }
    }

    private func diskImage(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

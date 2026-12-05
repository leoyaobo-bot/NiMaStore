import Foundation

enum UserMediaFailure: LocalizedError {
    case invalidLink, multipleLinks, miniProgramLink, unsupported, analysisFailed
    var errorDescription: String? {
        switch self {
        case .invalidLink: return "请输入有效的网页链接。"
        case .miniProgramLink: return "这是微信小程序口令，请粘贴视频的网页分享链接。"
        case .multipleLinks: return "请每次输入一个链接。"
        case .unsupported: return "暂不支持该网站，请尝试其他链接。"
        case .analysisFailed: return "解析失败，请稍后重试。"
        }
    }
}

enum AnalysisRetrier {
    static func run(delayNanoseconds: UInt64 = 1_000_000_000,
                    onRetry: (Int) -> Void = { _ in },
                    onFailure: (Int, Error) -> Void = { _, _ in },
                    checkCancellation: () throws -> Void = { try Task.checkCancellation() },
                    operation: () async throws -> MediaAnalysis) async throws -> MediaAnalysis {
        for attempt in 0...3 {
            try checkCancellation()
            do { return try await operation() }
            catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                try checkCancellation()
                onFailure(attempt + 1, error)
                guard attempt < 3 else { throw error }
                onRetry(attempt + 1)
                if delayNanoseconds > 0 { try await Task.sleep(nanoseconds: delayNanoseconds * UInt64(attempt + 1)) }
                try checkCancellation()
            }
        }
        throw UserMediaFailure.analysisFailed
    }
}

enum MediaDiagnostics {
    private static let lock = NSLock()
    static var directory: URL {
        if let override = ProcessInfo.processInfo.environment["MEDIA_DIAGNOSTICS_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ResourceDownloader", isDirectory: true)
    }
    static func sanitize(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "\u{001B}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?i)(?:https?|file)://[^\s<>"']+"#, with: "[url]", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?im)\b(authorization|proxy-authorization|cookie|set-cookie|password|passwd|access[_-]?token|token|api[_-]?key|secret)["']?\s*[:=][^\r\n]*"#,
            with: "$1=[redacted]", options: .regularExpression)
        result = result.replacingOccurrences(of: #"/(?:Users|var/folders)/[^\s<>"']+"#, with: "[local-path]", options: .regularExpression)
        return String(result.prefix(2000))
    }
    static func record(stage: String, message: String, host: String? = nil, requestID: String? = nil, attempt: Int? = nil, directory overrideDirectory: URL? = nil) {
        lock.lock(); defer { lock.unlock() }
        do {
            let fm = FileManager.default, folder = overrideDirectory ?? directory
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            var row: [String: Any] = ["time": ISO8601DateFormatter().string(from: Date()), "stage": stage, "detail": sanitize(message)]
            if let host, host.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil { row["host"] = host }
            if let requestID { row["request"] = requestID }
            if let attempt { row["attempt"] = attempt }
            var data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]); data.append(10)
            let file = folder.appendingPathComponent("diagnostics.jsonl")
            let previous = folder.appendingPathComponent("diagnostics.previous.jsonl")
            let length = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if length + data.count > 1_048_576 {
                if fm.fileExists(atPath: previous.path) { try fm.removeItem(at: previous) }
                try fm.moveItem(at: file, to: previous)
            }
            if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd(); try handle.write(contentsOf: data)
        } catch { /* Diagnostics must never make a user operation fail. */ }
    }
}

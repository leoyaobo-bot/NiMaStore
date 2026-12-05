import Foundation

final class RetryCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int] = []
    func append(_ value: Int) { lock.lock(); values.append(value); lock.unlock() }
    var attempts: [Int] { lock.lock(); defer { lock.unlock() }; return values }
}

struct AnalysisRetryTests {
    enum Failure: Error { case transient }
    static func run() async throws {
        let source = URL(string: "https://example.com/post")!
        let result = MediaAnalysis(sourceURL: source, title: "ok", resources: [], warnings: [])
        var attempts = 0, retries: [Int] = []
        _ = try await AnalysisRetrier.run(delayNanoseconds: 0, onRetry: { retries.append($0) }) {
            attempts += 1
            if attempts < 4 { throw Failure.transient }
            return result
        }
        precondition(attempts == 4 && retries == [1, 2, 3])
        attempts = 0
        do {
            _ = try await AnalysisRetrier.run(delayNanoseconds: 0) { attempts += 1; throw Failure.transient }
            fatalError("retry exhaustion accepted")
        } catch { precondition(attempts == 4) }
        attempts = 0
        do {
            _ = try await AnalysisRetrier.run(delayNanoseconds: 0) { attempts += 1; throw CancellationError() }
            fatalError("cancellation accepted")
        } catch { precondition(error is CancellationError && attempts == 1) }
        precondition(UserMediaFailure.analysisFailed.localizedDescription == "解析失败，请稍后重试。")
        precondition(UserMediaFailure.unsupported.localizedDescription == "暂不支持该网站，请尝试其他链接。")
        let secret = "SSL failed https://cdn.example/video?token=fixture-secret\nCookie: fixture-cookie\nAuthorization: Bearer fixture-auth\npassword=fixture-password\n/Users/example/private/file"
        let cleaned = MediaDiagnostics.sanitize(secret)
        for word in ["fixture-secret", "fixture-cookie", "fixture-auth", "fixture-password", "/Users/example"] {
            precondition(!cleaned.contains(word), "diagnostics exposed sensitive data")
        }
        precondition(cleaned.contains("SSL failed"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("media-diagnostics-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        MediaDiagnostics.record(stage: "test", message: secret, directory: directory)
        let file = directory.appendingPathComponent("diagnostics.jsonl")
        let stored = try String(contentsOf: file, encoding: .utf8)
        precondition(!stored.contains("fixture-secret") && !stored.contains("fixture-cookie"))
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as! NSNumber
        precondition(permissions.intValue & 0o777 == 0o600)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0); try handle.write(contentsOf: Data(repeating: 88, count: 1_048_576)); try handle.close()
        MediaDiagnostics.record(stage: "after_rotation", message: "SSL failed", directory: directory)
        precondition(FileManager.default.fileExists(atPath: directory.appendingPathComponent("diagnostics.previous.jsonl").path))
        let rotatedData = try Data(contentsOf: file)
        precondition(rotatedData.count < 4096)
        print("AnalysisRetryTests: 3 retries, exhaustion, cancellation, user messages and log redaction passed")
    }
}

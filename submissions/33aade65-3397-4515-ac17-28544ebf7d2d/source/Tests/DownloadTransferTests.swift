import Foundation

final class TransferCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [DownloadTransfer] = []
    func append(_ value: DownloadTransfer) { lock.lock(); values.append(value); lock.unlock() }
    var frames: [DownloadTransfer] { lock.lock(); defer { lock.unlock() }; return values }
}

struct DownloadTransferTests {
    static func run() {
        let line = #"NIUMA_TRANSFER {"downloaded":"12000000","total":"28000000","estimate":"0","speed":"2400000","status":"downloading"}"#
        let frame = DownloadTransfer.parseEngineLine(line)!
        precondition(frame.downloadedBytes == 12_000_000 && frame.totalBytes == 28_000_000)
        precondition(abs(frame.fraction! - 12.0 / 28.0) < 0.001 && frame.bytesPerSecond == 2_400_000)
        precondition(frame.detail.contains("/s"))
        let unknown = DownloadTransfer(downloadedBytes: 2048, totalBytes: nil, bytesPerSecond: 1024, scope: "当前文件")
        precondition(unknown.fraction == nil && !unknown.detail.contains("%"))
        precondition(DownloadTransfer.parseEngineLine("unrelated https://example.com/?secret=token") == nil)
        precondition(DownloadTransfer.parseEngineLine("NIUMA_TRANSFER not-json") == nil)
        let merging = DownloadTransfer.parseEngineLine("NIUMA_POSTPROCESS started")!
        precondition(merging.processing && merging.fraction == nil && merging.bytesPerSecond == nil)
        let finished = DownloadTransfer.parseEngineLine(#"NIUMA_TRANSFER {"downloaded":"10","total":"10","speed":"5","status":"finished"}"#)!
        precondition(finished.processing && finished.fraction == nil)
        var row = ResourceDownloadState(phase: .waiting)
        row.receive(frame)
        precondition(row.phase == .transferring && row.transfer?.fraction == frame.fraction)
        let saved = URL(fileURLWithPath: "/fixture/saved.mp4")
        row.complete([saved])
        row.receive(unknown)
        row.cancel()
        precondition(row.phase == .completed && row.files == [saved], "late progress or cancellation lost a saved file")
        var waiting = ResourceDownloadState(phase: .waiting)
        waiting.cancel()
        precondition(waiting.phase == .cancelled)
        print("DownloadTransferTests: measured bytes/speed, unknown length, malformed events and processing phase passed")
    }
}

import Foundation

enum ResourceKind: String, Codable { case video, image, cover }
struct MediaFormat: Identifiable, Codable {
    let id: String
    let label: String
    let approximateBytes: Int64?
    var sourceURL: URL? = nil
}
struct MediaResource: Identifiable, Codable {
    let id: String
    let kind: ResourceKind
    let title: String
    let previewURL: URL?
    let downloadURL: URL?
    let originalURL: URL
    let formats: [MediaFormat]
    let headers: [String: String]
    var engineURL: URL? = nil
    var entryID: String? = nil
    var approximateBytes: Int64? = nil
}
struct MediaAnalysis: Codable {
    let sourceURL: URL
    let title: String
    let resources: [MediaResource]
    let warnings: [String]
    var orderedResources: [MediaResource] {
        let videos = resources.filter { $0.kind == .video }
        return videos.isEmpty ? resources.filter { $0.kind == .image } : videos
    }
}
struct DownloadSelection {
    let resource: MediaResource
    let formatID: String?
}

extension MediaResource {
    func sizeLabel(formatID: String? = nil) -> String {
        let selected = formatID.flatMap { id in formats.first { $0.id == id } } ?? formats.last
        guard let bytes = selected?.approximateBytes ?? approximateBytes, bytes > 0 else { return "大小未知" }
        return "约 " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct DownloadTransfer {
    let downloadedBytes: Int64
    let totalBytes: Int64?
    let bytesPerSecond: Double?
    let scope: String
    var processing = false
    var totalEstimated = false
    var resourceID: String? = nil

    var fraction: Double? {
        guard !processing, let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(downloadedBytes) / Double(totalBytes)))
    }
    var detail: String {
        if processing { return "正在合并或整理文件…" }
        var parts = [scope, ByteCountFormatter.string(fromByteCount: downloadedBytes, countStyle: .file)]
        if let totalBytes, totalBytes > 0 {
            parts[1] += " / " + (totalEstimated ? "约 " : "") + ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        }
        if let fraction { parts.append("\(Int(fraction * 100))%") }
        if let speed = bytesPerSecond, speed.isFinite, speed > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(min(speed, Double(Int64.max / 2))), countStyle: .file) + "/s")
        } else { parts.append("计算速度…") }
        return parts.joined(separator: " · ")
    }
    var rowDetail: String {
        if processing { return "正在合并或整理文件…" }
        var text = ByteCountFormatter.string(fromByteCount: downloadedBytes, countStyle: .file)
        if let totalBytes, totalBytes > 0 {
            text += " / " + (totalEstimated ? "约 " : "") + ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        } else { text += " · 总大小未知" }
        if let speed = bytesPerSecond, speed.isFinite, speed >= 0 {
            text += " · " + ByteCountFormatter.string(fromByteCount: Int64(min(speed, Double(Int64.max / 2))), countStyle: .file) + "/s"
        } else { text += " · 计算速度…" }
        return text
    }
    static func parseEngineLine(_ line: String) -> DownloadTransfer? {
        if line.hasPrefix("NIUMA_POSTPROCESS ") {
            return DownloadTransfer(downloadedBytes: 0, totalBytes: nil, bytesPerSecond: nil, scope: "视频/音轨", processing: true)
        }
        guard line.hasPrefix("NIUMA_TRANSFER "), let data = String(line.dropFirst("NIUMA_TRANSFER ".count)).data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func number(_ key: String) -> Double? {
            let value = (event[key] as? NSNumber)?.doubleValue ?? (event[key] as? String).flatMap(Double.init)
            return value.flatMap { $0.isFinite && $0 >= 0 && $0 < Double(Int64.max / 2) ? $0 : nil }
        }
        guard let downloaded = number("downloaded") else { return nil }
        let exact = number("total").flatMap { $0 > 0 ? $0 : nil }
        let estimated = number("estimate").flatMap { $0 > 0 ? $0 : nil }
        let total = exact ?? estimated
        return DownloadTransfer(downloadedBytes: Int64(downloaded), totalBytes: total.map(Int64.init), bytesPerSecond: number("speed"),
            scope: "当前视频/音轨", processing: event["status"] as? String == "finished", totalEstimated: exact == nil && estimated != nil)
    }
}

enum ResourceDownloadPhase { case idle, waiting, transferring, processing, completed, cancelled, failed }
struct ResourceDownloadState {
    var phase: ResourceDownloadPhase = .idle
    var transfer: DownloadTransfer?
    var files: [URL] = []
    var isActive: Bool { phase == .transferring || phase == .processing }
    mutating func receive(_ value: DownloadTransfer) {
        guard phase != .completed, phase != .cancelled, phase != .failed else { return }
        transfer = value
        phase = value.processing ? .processing : .transferring
    }
    mutating func complete(_ urls: [URL]) {
        guard !urls.isEmpty else { phase = .failed; return }
        files = urls
        phase = .completed
        transfer = nil
    }
    mutating func cancel() {
        if phase == .waiting || isActive { phase = .cancelled; transfer = nil }
    }
}

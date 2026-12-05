import Foundation

// Optional live smoke: read only a ranged prefix, never the full remote video or user cookies.
@main struct BilibiliPublicSmoke {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 4 else { exit(2) }
        let service = MediaService(engineDirectory: URL(fileURLWithPath: args[1]))
        defer { service.cancel() }
        let result = try await service.analyze(args[2])
        guard let video = result.resources.first(where: { $0.kind == .video }), let url = video.downloadURL else {
            throw NSError(domain: "LiveSmoke", code: 1)
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        for (name, value) in video.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-1048575", forHTTPHeaderField: "Range")
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 206 else {
            throw NSError(domain: "LiveSmoke", code: 2)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 1048576 else { break }
            data.append(byte)
        }
        guard data.count > 12, String(data: data[4..<8], encoding: .ascii) == "ftyp" else {
            throw NSError(domain: "LiveSmoke", code: 3)
        }
        try data.write(to: URL(fileURLWithPath: args[3]))
        let summary: [String: Any] = ["title": result.title, "kinds": result.resources.map { $0.kind.rawValue }, "warnings": result.warnings,
            "video_id": video.id, "size_bytes": video.approximateBytes ?? 0, "range_http_status": response.statusCode, "prefix_bytes": data.count, "mp4_header": true]
        let output = try JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys])
        FileHandle.standardOutput.write(output)
    }
}

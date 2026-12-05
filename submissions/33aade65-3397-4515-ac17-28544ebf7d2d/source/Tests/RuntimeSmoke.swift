import Foundation

@main struct RuntimeSmoke {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count >= 4 else { fputs("Usage: RuntimeSmoke ENGINE_DIR analyze|download URL [OUTPUT]\n", stderr); exit(2) }
        let service = MediaService(engineDirectory: URL(fileURLWithPath: args[1]))
        do {
            let analysis = try await service.analyze(args[3])
            if args[2].hasPrefix("download") {
                guard args.count >= 5 else { exit(2) }
                let resources = args[2] == "download-video" ? Array(analysis.resources.filter { $0.kind == .video }.prefix(1)) : analysis.resources.filter { $0.kind != .cover }
                let selected = resources.map { DownloadSelection(resource: $0, formatID: args[2] == "download-video" ? $0.formats.first?.id : nil) }
                let files = try await service.download(selected, to: URL(fileURLWithPath: args[4])) { _ in }
                let result: [String: Any] = ["title": analysis.title,"kinds": analysis.resources.map { $0.kind.rawValue },"files": files.map(\.lastPathComponent)]
                let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
                FileHandle.standardOutput.write(data)
            } else {
                let data = try JSONEncoder().encode(analysis)
                FileHandle.standardOutput.write(data)
            }
            service.cancel()
        } catch {
            service.cancel()
            fputs(error.localizedDescription + "\n", stderr)
            exit(1)
        }
    }
}

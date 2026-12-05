import Foundation

struct DownloaderModelTests {
    enum Failure: Error { case timeout, invalidState(String) }
    @MainActor static func run() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("media-model-\(UUID().uuidString)")
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let script = temp.appendingPathComponent("server.py")
        try """
        from http.server import HTTPServer, BaseHTTPRequestHandler
        import time
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args): pass
            def do_GET(self):
                if self.path == '/fail.bin':
                    self.send_response(403); self.end_headers(); return
                data = b'first-file' if self.path == '/first.bin' else b'X' * 524288
                self.send_response(200); self.send_header('Content-Length', str(len(data))); self.end_headers()
                try:
                    for start in range(0, len(data), 65536):
                        self.wfile.write(data[start:start+65536]); self.wfile.flush()
                        if self.path == '/slow.bin': time.sleep(0.06)
                except (BrokenPipeError, ConnectionResetError): pass
        server = HTTPServer(('127.0.0.1', 0), Handler)
        print(server.server_port, flush=True)
        server.serve_forever()
        """.write(to: script, atomically: true, encoding: .utf8)
        let server = Process(); server.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); server.arguments = [script.path]
        let output = Pipe(); server.standardOutput = output; server.standardError = FileHandle.nullDevice
        try server.run(); defer { server.terminate(); server.waitUntilExit() }
        var port = Data()
        while true {
            let byte = output.fileHandleForReading.readData(ofLength: 1)
            if byte == Data([10]) || byte.isEmpty { break }; port.append(byte)
        }
        let base = "http://127.0.0.1:\(String(data: port, encoding: .utf8)!)"
        func resource(_ id: String, _ path: String) -> MediaResource {
            let url = URL(string: base + path)!
            return MediaResource(id: id, kind: .image, title: id, previewURL: nil, downloadURL: url, originalURL: url, formats: [], headers: [:])
        }
        let first = resource("first", "/first.bin"), slow = resource("second", "/slow.bin"), failed = resource("failed", "/fail.bin")
        let model = DownloaderModel(service: MediaService(engineDirectory: temp))
        model.directory = temp
        defer { model.cancelWork() }
        func seed(_ resources: [MediaResource]) {
            model.analysis = MediaAnalysis(sourceURL: URL(string: base)!, title: "Fixture", resources: resources, warnings: [])
            model.selected = Set(resources.map(\.id))
        }
        func wait(_ condition: () -> Bool) async throws {
            let deadline = Date().addingTimeInterval(8)
            while !condition() {
                if Date() > deadline { throw Failure.timeout }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        seed([first, slow]); model.download()
        try await wait { model.rowDownloads["first"]?.phase == .completed && model.rowDownloads["second"]?.isActive == true }
        guard !model.files(for: "first").isEmpty else { throw Failure.invalidState("completed file unavailable during later download") }
        guard model.rowDownloads["second"]?.transfer?.resourceID == "second" else { throw Failure.invalidState("wrong row owns progress") }
        try await wait { !model.downloading }
        guard model.completedItemCount == 2, model.files(for: "second").count == 1 else { throw Failure.invalidState("completion paths missing") }
        let bytes = try Data(contentsOf: model.files(for: "first")[0])
        guard bytes == Data("first-file".utf8) else { throw Failure.invalidState("wrong completed file mapping") }

        seed([first, failed, slow]); model.download()
        try await wait { !model.downloading }
        guard model.rowDownloads["first"]?.phase == .completed, !model.files(for: "first").isEmpty,
              model.rowDownloads["failed"]?.phase == .failed, model.rowDownloads["second"]?.phase == .cancelled else {
            throw Failure.invalidState("partial failure lost completed file or wrong remaining states")
        }
        guard model.status == "下载失败，请稍后重试。" else { throw Failure.invalidState("technical download error leaked into UI") }

        seed([first, slow]); model.download()
        try await wait { model.rowDownloads["first"]?.phase == .completed && model.rowDownloads["second"]?.isActive == true }
        model.cancelWork()
        guard model.rowDownloads["first"]?.phase == .completed, !model.files(for: "first").isEmpty,
              model.rowDownloads["second"]?.phase == .cancelled else { throw Failure.invalidState("cancel lost completed file") }
        model.input = ""; model.inputChanged()
        try await Task.sleep(nanoseconds: 150_000_000)
        guard model.rowDownloads.isEmpty else { throw Failure.invalidState("late callback repopulated new input") }
        model.input = "not a valid link"
        model.inputChanged(immediately: true)
        try await wait { model.isError && !model.busy }
        guard model.status == "请输入有效的网页链接。" else { throw Failure.invalidState("technical validation error leaked into UI") }
        print("DownloaderModelTests: real downloads mapped to rows, completed files available mid-batch, partial failure/cancel preserved files, stale callbacks ignored")
    }
}

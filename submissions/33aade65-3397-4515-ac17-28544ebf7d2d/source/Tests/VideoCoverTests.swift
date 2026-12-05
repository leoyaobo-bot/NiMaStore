import AppKit
import SwiftUI

struct VideoCoverTests {
    @MainActor static func run() async throws {
        let fm = FileManager.default, folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        for (name, color) in [("red", NSColor.red), ("blue", NSColor.blue)] {
            let image = NSImage(size: NSSize(width: 120, height: 80))
            image.lockFocus(); color.setFill(); NSBezierPath(rect: NSRect(x: 0, y: 0, width: 120, height: 80)).fill(); image.unlockFocus()
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name + ".png"))
        }
        let server = Process(), output = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-u", "-c", "from http.server import HTTPServer,SimpleHTTPRequestHandler; import os,sys; os.chdir(sys.argv[1]); s=HTTPServer(('127.0.0.1',0),SimpleHTTPRequestHandler); print(s.server_port,flush=True); s.serve_forever()", folder.path]
        server.standardOutput = output; server.standardError = FileHandle.nullDevice
        try server.run(); defer { server.terminate(); server.waitUntilExit() }
        var port = Data()
        while true { let byte = output.fileHandleForReading.readData(ofLength: 1); if byte == Data([10]) { break }; guard !byte.isEmpty else { fatalError("cover server failed") }; port.append(byte) }
        let base = "http://127.0.0.1:" + String(decoding: port, as: UTF8.self)
        func row(_ name: String?) -> ResourceListRow {
            let source = URL(string: base)!
            let resource = MediaResource(id: "same-video", kind: .video, title: "Video cover", previewURL: name.flatMap { URL(string: base + "/" + $0 + ".png") }, downloadURL: source, originalURL: source, formats: [], headers: [:])
            return ResourceListRow(resource: resource, name: resource.title, selected: .constant(true), formatID: .constant(""))
        }
        let hosting = NSHostingView(rootView: row("red"))
        hosting.frame = NSRect(x: 0, y: 0, width: 596, height: 96)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = hosting; window.orderFront(nil)
        defer { window.orderOut(nil) }
        func pixels(_ red: Bool) -> Int {
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return 0 }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            var count = 0
            for y in 0..<bitmap.pixelsHigh { for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if red ? (color.redComponent > 0.6 && color.redComponent > color.greenComponent * 2 && color.redComponent > color.blueComponent * 2) : (color.blueComponent > 0.6 && color.blueComponent > color.redComponent * 2 && color.blueComponent > color.greenComponent * 2) { count += 1 }
            } }
            return count
        }
        for _ in 0..<60 { if pixels(true) > 100 { break }; try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(pixels(true) > 6_000, "video row must show a large, recognizable cover")
        hosting.rootView = row(nil)
        try await Task.sleep(nanoseconds: 200_000_000)
        precondition(pixels(true) < 100, "missing cover retained previous video's preview")
        hosting.rootView = row("blue")
        for _ in 0..<60 { if pixels(false) > 100 { break }; try await Task.sleep(nanoseconds: 50_000_000) }
        precondition(pixels(false) > 100 && pixels(true) < 100, "reused video row did not refresh its cover")
        precondition(hosting.fittingSize.height == 96, "cover enlarged video row")
        print("VideoCoverTests: actual HTTP preview displayed; same-ID URL/nil changes reset preview; larger preview verified")
    }
}

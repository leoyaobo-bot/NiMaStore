import AppKit
import SwiftUI

struct ListLayoutTests {
    @MainActor static func run() {
        let source = URL(string: "https://example.com/post/demo")!
        let video = MediaResource(id: "video", kind: .video, title: "周末的几个生活片段", previewURL: nil, downloadURL: nil, originalURL: source,
            formats: [MediaFormat(id: "1080", label: "1080 × 1920 · MP4", approximateBytes: 28_000_000)], headers: [:])
        let images = (1...8).map { MediaResource(id: "image-\($0)", kind: .image, title: "图片 \($0)", previewURL: nil, downloadURL: nil, originalURL: source, formats: [], headers: [:], approximateBytes: 860_000) }
        let cover = MediaResource(id: "cover", kind: .cover, title: "视频封面", previewURL: nil, downloadURL: nil, originalURL: source, formats: [], headers: [:], approximateBytes: 108_000)
        for width: CGFloat in [596, 376, 260] {
            let row = NSHostingView(rootView: ResourceListRow(resource: video, name: video.title, selected: .constant(true), formatID: .constant("")))
            row.frame = NSRect(x: 0, y: 0, width: width, height: 96)
            row.layoutSubtreeIfNeeded()
            precondition(row.fittingSize.width <= width, "resource row enlarged window")
            precondition(row.fittingSize.height == 96, "resource row enlarged row height")
        }
        func measuredHeight(title: String, count: Int) -> CGFloat {
            let fixture = DownloaderModel(service: MediaService(engineDirectory: URL(fileURLWithPath: "/unused-layout-fixture")))
            fixture.analysis = MediaAnalysis(sourceURL: source, title: title, resources: (1...count).map {
                MediaResource(id: "fixture-\($0)", kind: .image, title: "图片\($0)", previewURL: nil, downloadURL: nil, originalURL: source, formats: [], headers: [:])
            }, warnings: [])
            let view = NSHostingView(rootView: DownloaderView(model: fixture, quit: {}))
            view.frame = NSRect(x: 0, y: 0, width: 640, height: 720)
            view.layoutSubtreeIfNeeded()
            return view.fittingSize.height
        }
        let short = measuredHeight(title: "标题", count: 5)
        let long = measuredHeight(title: String(repeating: "很长的网页标题", count: 30), count: 5)
        precondition(abs(long - short) < 1, "title must stay on one line with tail ellipsis")
        let many = measuredHeight(title: "标题", count: 11)
        precondition(abs(many - short) < 1, "more than five rows must scroll instead of growing window")
        if let output = ProcessInfo.processInfo.environment["MEDIA_LIST_SNAPSHOT"] {
            let model = DownloaderModel(service: MediaService(engineDirectory: URL(fileURLWithPath: "/unused-layout-fixture")))
            model.input = source.absoluteString
            model.analysis = MediaAnalysis(sourceURL: source, title: String(repeating: "周末的几个生活片段，标题过长时自动省略", count: 4), resources: [video, MediaResource(id: "second-video", kind: .video, title: "很长的视频标题会在结尾自动显示省略号，避免挤压右侧大小和完成操作", previewURL: nil, downloadURL: nil, originalURL: source, formats: video.formats, headers: [:])] + images.enumerated().map { index, image in
                MediaResource(id: image.id, kind: .video, title: "视频 \(index + 3)", previewURL: nil, downloadURL: nil, originalURL: source, formats: video.formats, headers: [:])
            } + [cover], warnings: [])
            model.selected = Set(model.analysis!.orderedResources.map(\.id))
            if ProcessInfo.processInfo.environment["MEDIA_SHOW_TRANSFER"] == "1" {
                model.busy = true
                model.downloading = true
                model.status = "正在下载 1/3 项…"
                let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("media-list-completed-\(UUID().uuidString).mp4")
                try! Data(repeating: 0, count: 8192).write(to: fixture)
                model.rowDownloads["video"] = ResourceDownloadState(phase: .completed, files: [fixture])
                model.rowDownloads["second-video"] = ResourceDownloadState(phase: .transferring,
                    transfer: DownloadTransfer(downloadedBytes: 12_000_000, totalBytes: 28_000_000, bytesPerSecond: 2_400_000, scope: "当前文件", resourceID: "second-video"))
                for image in images { model.rowDownloads[image.id] = ResourceDownloadState(phase: .waiting) }
            }

            let hosting = NSHostingView(rootView: DownloaderView(model: model, quit: {}))
            hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
            hosting.layoutSubtreeIfNeeded()
            hosting.setFrameSize(NSSize(width: 640, height: hosting.fittingSize.height))
            hosting.layoutSubtreeIfNeeded()
            precondition(hosting.frame.height <= 720, "download progress pushed window past the content limit")
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.orderFront(nil)
            defer { window.orderOut(nil) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            hosting.layoutSubtreeIfNeeded()
            func scrollViews(_ view: NSView) -> [NSScrollView] {
                (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
            }
            let scroll = scrollViews(hosting).first { ($0.documentView?.frame.height ?? 0) > $0.contentSize.height + 1 }
            if scroll == nil {
                func types(_ view: NSView, depth: Int) {
                    guard depth < 6 else { return }
                    fputs(String(repeating: " ", count: depth) + String(describing: type(of: view)) + " \(view.frame)\n", stderr)
                    for child in view.subviews { types(child, depth: depth + 1) }
                }
                types(hosting, depth: 0)
            }
            precondition(scroll != nil, "long resource list must have a real scrollable native document")
            let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
            if let bottom = ProcessInfo.processInfo.environment["MEDIA_LIST_BOTTOM_SNAPSHOT"], let scroll, let document = scroll.documentView {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.height - scroll.contentSize.height))
                scroll.reflectScrolledClipView(scroll.contentView)
                hosting.layoutSubtreeIfNeeded()
                precondition(scroll.contentView.bounds.origin.y > 0, "native list did not scroll")
                let bottomBitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
                hosting.cacheDisplay(in: hosting.bounds, to: bottomBitmap)
                try! bottomBitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: bottom))
            }
            for state in model.rowDownloads.values where state.phase == .completed {
                for url in state.files { try? FileManager.default.removeItem(at: url) }
            }

        }
        print("ListLayoutTests: video row fits normal and narrow widths")
    }
}

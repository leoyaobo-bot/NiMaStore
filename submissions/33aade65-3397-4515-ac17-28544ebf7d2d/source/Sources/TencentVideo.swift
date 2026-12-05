import AppKit
import Foundation
import WebKit

enum TencentVideo {
    // A Mini Program Short Link is opaque. Only rewrite mobile web URLs that
    // name one concrete VID on a known Tencent playback route.
    static func mobilePage(_ url: URL) -> URL? {
        guard MediaService.isHTTP(url), url.host?.lowercased() == "m.v.qq.com",
              url.port == nil, ["/x/m/play", "/play/play.html"].contains(url.path),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems else { return nil }
        let vids = items.filter { $0.name == "vid" }
        guard vids.count == 1, let vid = vids[0].value, validID(vid) else { return nil }
        let cids = items.filter { $0.name == "cid" }
        guard cids.count <= 1 else { return nil }
        if let cid = cids.first?.value, !cid.isEmpty {
            guard cid.range(of: #"^[A-Za-z0-9]{1,32}$"#, options: .regularExpression) != nil else { return nil }
            return URL(string: "https://v.qq.com/x/cover/\(cid)/\(vid).html")
        }
        return URL(string: "https://v.qq.com/x/page/\(vid).html")
    }

    private static func validID(_ value: String) -> Bool {
        value.utf8.count == 11 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }
}

extension TencentVideo {
    private static func videoID(_ url: URL) -> String? {
        guard url.scheme == "https", url.host?.lowercased() == "v.qq.com",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.first == "x", parts.last?.hasSuffix(".html") == true,
              (parts.count == 3 && parts[1] == "page") || (parts.count == 4 && parts[1] == "cover") else { return nil }
        let id = String(parts.last!.dropLast(5))
        return validID(id) ? id : nil
    }

    private struct Snapshot: Decodable {
        struct Player: Decodable {
            let url: URL
            let duration: Double
            let width, height: Int
            let encrypted: Bool
        }
        let id, originalID, playingID, drm, title: String
        let paid, canDownload: Bool
        let duration: Double
        let cover: String?
        let players: [Player]
    }

    static func analysis(from data: Data, source: URL) -> MediaAnalysis? {
        guard let id = videoID(source), let item = try? JSONDecoder().decode(Snapshot.self, from: data),
              item.id == id, item.originalID == id, item.playingID == id,
              item.drm == "0", !item.paid, item.canDownload, item.duration > 0, !item.title.isEmpty,
              let player = item.players.first(where: {
                  !$0.encrypted && $0.width > 0 && $0.height > 0 && $0.duration > 0 &&
                  abs($0.duration - item.duration) <= 1 && isCDN($0.url, suffix: ".gtimg.com") &&
                  $0.url.pathExtension.lowercased() == "mp4"
              }) else { return nil }
        let cover = item.cover.flatMap(URL.init(string:)).flatMap {
            isCDN($0, suffix: ".qpic.cn") || isCDN($0, suffix: ".gtimg.com") ? $0 : nil
        }
        let quality = player.height > player.width ? "\(player.width) × \(player.height)" : "\(player.height)p"
        let format = MediaFormat(id: "tencent-public", label: quality + " · MP4", approximateBytes: nil, sourceURL: player.url)
        let video = MediaResource(id: "tencent-public-" + id, kind: .video, title: item.title, previewURL: cover,
                                  downloadURL: player.url, originalURL: source, formats: [format],
                                  headers: ["Referer": "https://v.qq.com/"], engineURL: player.url)
        return MediaAnalysis(sourceURL: source, title: item.title, resources: [video], warnings: [])
    }

    private static func isCDN(_ url: URL, suffix: String) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil &&
        url.host?.lowercased().hasSuffix(suffix) == true
    }

    // Read the metadata and current media element produced by the normal public player.
    // A preroll, a preview, an unexpected page, or an encrypted stream yields no result.
    private static let readPlayer = #"""
        (() => {
            const state = window.__VINFO_DATA__, info = state?.videoInfo, play = state?.playInfo;
            if (!info || !play) return null;
            return JSON.stringify({
                id: info.vid, originalID: play.originalVid, playingID: play.vid, drm: info.drm,
                paid: info.is_superdemand, canDownload: Array.isArray(info.downright) && info.downright.length > 0,
                title: info.title, duration: info.duration, cover: info.pic_url,
                players: [...document.querySelectorAll("video")].filter(v => v.readyState >= 1 &&
                    Number.isFinite(v.duration) && v.currentSrc.startsWith("https://")).slice(0,8).map(v => ({
                    url: v.currentSrc, duration: v.duration, width: v.videoWidth, height: v.videoHeight,
                    encrypted: v.mediaKeys != null || v.webkitKeys != null
                }))
            });
        })()
        """#

    @MainActor private final class PlayerNavigation: NSObject, WKNavigationDelegate {
        let id: String
        init(id: String) { self.id = id }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, let frame = action.targetFrame else { decisionHandler(.cancel); return }
            let allowed = frame.isMainFrame ? videoID(url) == id : ["https", "about"].contains(url.scheme)
            decisionHandler(allowed ? .allow : .cancel)
        }
    }

    @MainActor static func resolve(_ source: URL, check: () throws -> Void) async throws -> MediaAnalysis? {
        guard let id = videoID(source) else { return nil }
        try check()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 650), configuration: config)
        let navigation = PlayerNavigation(id: id)
        view.navigationDelegate = navigation
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer {
            view.stopLoading()
            window.contentView = nil
            withExtendedLifetime(navigation) {}
        }
        view.load(URLRequest(url: source))
        let deadline = ContinuousClock.now.advanced(by: .seconds(16))
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(350))
            try check()
            guard let page = view.url, videoID(page) == id,
                  let text = try? await view.evaluateJavaScript(readPlayer) as? String else { continue }
            try check()
            if let result = analysis(from: Data(text.utf8), source: source) { return result }
        }
        return nil
    }
}

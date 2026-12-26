import AVFoundation
import Foundation
import Darwin

private enum MediaError: LocalizedError {
    case message(String), unsupported
    var errorDescription: String? {
        if case .message(let value) = self { return value }
        return "Unsupported URL"
    }
}

private final class MediaOperation: @unchecked Sendable {
    let session: URLSession
    let tls12Session: URLSession
    private let lock = NSLock()
    private var cancelled = false
    private let cancellationLock = NSLock()
    private var process: Process?
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 1800
        session = URLSession(configuration: config)
        let compatibility = config.copy() as! URLSessionConfiguration
        compatibility.tlsMinimumSupportedProtocolVersion = .TLSv12
        compatibility.tlsMaximumSupportedProtocolVersion = .TLSv12
        tls12Session = URLSession(configuration: compatibility)
    }
    func check() throws {
        lock.lock(); let stopped = cancelled; lock.unlock()
        if stopped || Task.isCancelled { throw CancellationError() }
    }
    func attach(_ value: Process) throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw CancellationError() }
        process = value
        try value.run()
    }
    func cancel() {
        cancellationLock.lock(); defer { cancellationLock.unlock() }
        lock.lock(); cancelled = true; let running = process; lock.unlock()
        session.invalidateAndCancel(); tls12Session.invalidateAndCancel()
        guard let running, running.isRunning else { return }
        let root = running.processIdentifier
        // Stop the owned root before enumerating so it cannot create more workers.
        // libproc restricts traversal to this operation's descendants; no name-based kills.
        _ = kill(root, SIGSTOP)
        var owned: [pid_t] = [root]; var seen: Set<pid_t> = [root]
        var index = 0
        while index < owned.count && owned.count < 4096 {
            let parent = owned[index]; index += 1
            var buffer = [pid_t](repeating: 0, count: 4096)
            let count = buffer.withUnsafeMutableBytes { proc_listchildpids(parent, $0.baseAddress, Int32($0.count)) }
            if count > 0 {
                for child in buffer.prefix(min(Int(count), buffer.count)) where child > 1 && child != getpid() {
                    if seen.insert(child).inserted { _ = kill(child, SIGSTOP); owned.append(child) }
                }
            }
        }
        for pid in owned.reversed() { _ = kill(pid, SIGTERM); _ = kill(pid, SIGCONT) }
        // Bound cleanup synchronously so Esc can safely unmount bundled engines.
        let deadline = Date().addingTimeInterval(0.2)
        while Date() < deadline && owned.contains(where: { kill($0, 0) == 0 }) { Thread.sleep(forTimeInterval: 0.01) }
        for pid in owned.reversed() where kill(pid, 0) == 0 { _ = kill(pid, SIGKILL) }
        running.waitUntilExit()
    }
    deinit { session.invalidateAndCancel(); tls12Session.invalidateAndCancel() }
}

final class MediaService: @unchecked Sendable {
    private let engineDirectory: URL
    private let lock = NSLock()
    private var operation: MediaOperation?
    private var revision: UInt64 = 0
    init(engineDirectory: URL) { self.engineDirectory = engineDirectory }
    func cancel() { _ = invalidateRequest() }
    private func invalidateRequest() -> UInt64 {
        lock.lock(); revision &+= 1; let ticket = revision; let previous = operation; operation = nil; lock.unlock()
        previous?.cancel()
        return ticket
    }
    private func checkRequest(_ ticket: UInt64) throws {
        try Task.checkCancellation()
        lock.lock(); let valid = revision == ticket; lock.unlock()
        if !valid { throw CancellationError() }
    }
    private func begin() -> MediaOperation {
        let next = MediaOperation()
        lock.lock(); let previous = operation; operation = next; lock.unlock()
        previous?.cancel()
        return next
    }
    private func finish(_ current: MediaOperation) {
        lock.lock(); if operation === current { operation = nil }; lock.unlock()
    }
    private var engineArguments: [String] {
        ["--ignore-config", "--no-playlist", "--playlist-end", "50", "--no-warnings", "--no-progress", "--no-cache-dir", "--ffmpeg-location", engineDirectory.path, "--js-runtimes", "deno:" + engineDirectory.appendingPathComponent("deno").path]
    }
    func analyze(_ text: String, onRetry: @escaping (Int) -> Void = { _ in }) async throws -> MediaAnalysis {
        let ticket = invalidateRequest(), requestID = UUID().uuidString
        let candidates: [URL]
        do { candidates = try Self.analysisURLs(text) }
        catch {
            MediaDiagnostics.record(stage: "input", message: error.localizedDescription, requestID: requestID)
            if let inputFailure = error as? UserMediaFailure { throw inputFailure }
            throw error.localizedDescription.contains("多个") ? UserMediaFailure.multipleLinks : UserMediaFailure.invalidLink
        }
        let host = candidates.first?.host
        var failures = 0
        do {
            let result = try await AnalysisRetrier.run(onRetry: onRetry, onFailure: { attempt, error in
                failures = attempt
                MediaDiagnostics.record(stage: "analysis_attempt", message: error.localizedDescription, host: host, requestID: requestID, attempt: attempt)
            }, checkCancellation: { try self.checkRequest(ticket) }) {
                try await self.analyzeCandidates(candidates)
            }
            try checkRequest(ticket)
            if failures > 0 { MediaDiagnostics.record(stage: "analysis_recovered", message: "success", host: host, requestID: requestID, attempt: failures + 1) }
            for warning in result.warnings { MediaDiagnostics.record(stage: "analysis_warning", message: warning, host: host, requestID: requestID) }
            let warnings = result.warnings.isEmpty ? [] : [result.warnings.contains { $0.contains("过多") } ? "资源较多，仅展示部分内容。" : "部分资源未能解析，已展示可获取的内容。"]
            return MediaAnalysis(sourceURL: result.sourceURL, title: result.title, resources: result.resources, warnings: warnings)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            try checkRequest(ticket)
            if case MediaError.unsupported = error { throw UserMediaFailure.unsupported }
            throw UserMediaFailure.analysisFailed
        }
    }
    func analyzeCandidates(_ candidates: [URL]) async throws -> MediaAnalysis {
        var firstError: Error?
        var allUnsupported = !candidates.isEmpty
        for source in candidates {
            do { return try Self.preferredAnalysis(await analyzeURL(source)) }
            catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                if error.localizedDescription.contains("DRM") { throw error }
                if case MediaError.unsupported = error {} else { allUnsupported = false }
                if firstError == nil { firstError = error }
            }
        }
        if allUnsupported { throw MediaError.unsupported }
        let error = firstError ?? MediaError.message("未找到可解析的链接。")
        if candidates.count > 1 {
            throw MediaError.message(error.localizedDescription + "（已依次尝试 HTTPS 和 HTTP。）")
        }
        throw error
    }
    static func preferredAnalysis(_ analysis: MediaAnalysis) throws -> MediaAnalysis {
        let resources = analysis.orderedResources
        guard !resources.isEmpty else { throw MediaError.message("仅识别到封面，未找到可下载的视频或正文图片。") }
        if pageExpectsVideo(analysis.sourceURL) && !resources.contains(where: { $0.kind == .video }) {
            throw MediaError.message("Video page did not yield a video; image-only fallback rejected.")
        }
        return MediaAnalysis(sourceURL: analysis.sourceURL, title: analysis.title, resources: resources, warnings: analysis.warnings)
    }
    private func analyzeURL(_ source: URL) async throws -> MediaAnalysis {
        let op = begin(); defer { finish(op) }
        return try await withTaskCancellationHandler(operation: {
            if Self.kuaishouShare(source) {
                var page = source
                let file = try await fetch(source, headers: ["User-Agent": Self.mobileUserAgent], limit: 4 * 1024 * 1024, op: op, responseURL: { page = $0 })
                defer { try? FileManager.default.removeItem(at: file) }
                return try Self.parseKuaishou(String(contentsOf: file, encoding: .utf8), source: page)
            }
            do {
                let base = try await analyzeEngine(source, op: op)
                // Generic extractors frequently find video but omit the page's body images.
                // Enrichment is best effort; a failed HTML fetch never discards engine results.
                var enriched = base
                var expectsVideo = Self.pageExpectsVideo(source)
                do {
                    var resolvedSource = source
                    let temp = try await fetch(source, headers: Self.pageHeaders(source), limit: 4 * 1024 * 1024, op: op, responseURL: { resolvedSource = $0 })
                    defer { try? FileManager.default.removeItem(at: temp) }
                    if let html = String(data: try Data(contentsOf: temp), encoding: .utf8) {
                        expectsVideo = expectsVideo || Self.pageExpectsVideo(resolvedSource, html: html)
                        if let page = try? Self.parseHTML(html, source: resolvedSource) {
                            enriched = Self.merging(base, with: page)
                            enriched = MediaAnalysis(sourceURL: resolvedSource, title: enriched.title, resources: enriched.resources, warnings: enriched.warnings)
                        }
                    }
                } catch { try op.check() }
                try op.check()
                if expectsVideo && !enriched.resources.contains(where: { $0.kind == .video }) {
                    throw MediaError.message("Video page did not yield a video; image-only engine result rejected.")
                }
                return try Self.preferredAnalysis(enriched)
            } catch {
                try op.check()
                if (error as? MediaError)?.localizedDescription.contains("DRM") == true { throw error }
                var engineError = error
                var expectsVideo = Self.pageExpectsVideo(source)
                let reason = error.localizedDescription
                do {
                    if let native = try await TencentVideo.resolve(source, check: op.check) { return native }
                    if let native = try await douyinFallback(source, op: op) { return native }
                    if let native = try await bilibiliFallback(source, op: op) { return native }
                } catch {
                    try op.check()
                    MediaDiagnostics.record(stage: "native_fallback", message: error.localizedDescription, host: source.host)
                    if error.localizedDescription.contains("DRM") { throw error }
                }
                do {
                    var resolvedSource = source
                    let temp = try await fetch(source, headers: Self.pageHeaders(source), limit: 4 * 1024 * 1024, op: op, responseURL: { resolvedSource = $0 })
                    defer { try? FileManager.default.removeItem(at: temp) }
                    let html = String(data: try Data(contentsOf: temp), encoding: .utf8)
                    expectsVideo = expectsVideo || Self.pageExpectsVideo(resolvedSource, html: html)
                    if Self.douyinVideoID(resolvedSource) != nil {
                        do {
                            if let html, let mobile = try? Self.parseDouyinShare(html, source: resolvedSource) { return mobile }
                            if let mobile = try await douyinFallback(resolvedSource, op: op) { return mobile }
                        } catch {
                            try op.check()
                            MediaDiagnostics.record(stage: "douyin_mobile", message: error.localizedDescription, host: resolvedSource.host)
                        }
                    }
                    // Resolve any HTTP share link, then give the site's extractor the actual page URL.
                    if resolvedSource != source {
                        do {
                            let engineSource = TencentVideo.mobilePage(resolvedSource) ?? resolvedSource
                            let recovered = try await analyzeEngine(engineSource, op: op)
                            var merged = recovered
                            if let html {
                                if let page = try? Self.parseHTML(html, source: resolvedSource) { merged = Self.merging(recovered, with: page) }
                                if Self.pageExpectsVideo(resolvedSource, html: html) && !merged.resources.contains(where: { $0.kind == .video }) {
                                    throw MediaError.message("Resolved video page yielded images only.")
                                }
                            }
                            return try Self.preferredAnalysis(merged)
                        } catch {
                            try op.check()
                            engineError = error
                            MediaDiagnostics.record(stage: "resolved_engine", message: error.localizedDescription, host: resolvedSource.host)
                            if error.localizedDescription.contains("DRM") { throw error }
                        }
                    }
                    let tencentPage = TencentVideo.mobilePage(resolvedSource) ?? resolvedSource
                    if tencentPage != source, let native = try await TencentVideo.resolve(tencentPage, check: op.check) { return native }
                    // The original URL may be b23.tv; resolve it before choosing the native BV fallback.
                    if let resolved = Self.bilibiliVideoURL(resolvedSource), resolved != Self.bilibiliVideoURL(source) {
                        do {
                            if let native = try await bilibiliFallback(resolved, op: op) { return native }
                        } catch {
                            try op.check()
                            MediaDiagnostics.record(stage: "bilibili_resolved_fallback", message: error.localizedDescription, host: resolved.host)
                            if error.localizedDescription.contains("DRM") { throw error }
                        }
                    }
                    guard let html else { throw MediaError.message("网页不是可识别的 UTF-8 HTML。") }
                    let page = try Self.parseHTML(html, source: resolvedSource)
                    return try Self.htmlFallbackAnalysis(page, reason: reason, html: html)
                } catch {
                    try op.check()
                    MediaDiagnostics.record(stage: "html_fallback", message: error.localizedDescription, host: source.host)
                    if !expectsVideo, case MediaError.unsupported = engineError { throw engineError }
                    throw MediaError.message("视频解析未完成：" + reason + " 网页中也没有可直接获取的公开资源。")
                }
            }
        }, onCancel: { op.cancel() })
    }
    static func fallbackWarnings(_ page: MediaAnalysis, reason: String) -> [String] {
        page.resources.contains { $0.kind == .video } ? [] : ["仅找到正文图片，尚未获取视频。" + reason]
    }
    private func analyzeEngine(_ source: URL, op: MediaOperation) async throws -> MediaAnalysis {
        let output = try await run(engineArguments + ["--extractor-retries", "0", "--retries", "0", "--skip-download", "--dump-single-json", "--", source.absoluteString], op: op)
        return try Self.preferredAnalysis(Self.parseJSON(output, source: source))
    }
    static func htmlFallbackAnalysis(_ page: MediaAnalysis, reason: String, html: String? = nil) throws -> MediaAnalysis {
        if pageExpectsVideo(page.sourceURL, html: html) && !page.resources.contains(where: { $0.kind == .video }) {
            throw MediaError.message("Video page did not yield a video; image-only HTML fallback rejected.")
        }
        let accepted = try preferredAnalysis(page)
        return MediaAnalysis(sourceURL: accepted.sourceURL, title: accepted.title, resources: accepted.resources, warnings: fallbackWarnings(accepted, reason: reason))
    }
    static func pageExpectsVideo(_ source: URL, html: String? = nil) -> Bool {
        let host = source.host?.lowercased() ?? "", path = source.path.lowercased()
        if TencentVideo.mobilePage(source) != nil { return true }
        func site(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if bilibiliVideoURL(source) != nil { return true }
        if site("youtu.be") && path != "/" { return true }
        if site("youtube.com") && (path == "/watch" || path.hasPrefix("/shorts/") || path.hasPrefix("/live/")) { return true }
        if (site("douyin.com") || site("iesdouyin.com")) && (path.hasPrefix("/video/") || path.hasPrefix("/share/video/")) { return true }
        if site("tiktok.com") && path.contains("/video/") { return true }
        if kuaishouShare(source) || (site("kuaishou.com") && path.hasPrefix("/short-video/")) { return true }
        if site("v.qq.com") && (path.hasPrefix("/x/cover/") || path.hasPrefix("/x/page/")) { return true }
        if site("iqiyi.com") && (path.hasPrefix("/v_") || path.hasPrefix("/w_")) { return true }
        if site("iq.com") && (path.hasPrefix("/play/") || path.hasPrefix("/short/")) { return true }
        if site("youku.com") && path.hasPrefix("/v_show/") { return true }
        guard let html else { return false }
        let patterns = [
            #"<video\b"#,
            #"<meta\b(?=[^>]*(?:property|name)\s*=\s*["'](?:og:type|twitter:card)["'])(?=[^>]*content\s*=\s*["'](?:video(?:\.[^"']*)?|player)["'])[^>]*>"#,
            #"["']@type["']\s*:\s*(?:\[\s*)?["']VideoObject["']"#
        ]
        if patterns.contains(where: { html.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }) { return true }
        if let note = publicInitialState(html)?["note"] as? [String: Any], let map = note["noteDetailMap"] as? [String: Any] {
            let id = (note["currentNoteId"] as? String) ?? (note["firstNoteId"] as? String)
            if let id, let entry = map[id] as? [String: Any], let item = entry["note"] as? [String: Any] {
                return (item["type"] as? String)?.lowercased() == "video"
            }
        }
        return false
    }
    static func shouldRetryTLS12(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSURLErrorDomain && error.code == URLError.secureConnectionFailed.rawValue
    }
    private static func kuaishouShare(_ url: URL) -> Bool {
        let host = url.host?.lowercased()
        return (host == "v.kuaishou.com" && url.path.count > 1) ||
            (host == "v.m.chenzhongtech.com" && url.path.hasPrefix("/fw/photo/"))
    }

    static func parseKuaishou(_ html: String, source: URL) throws -> MediaAnalysis {
        typealias Object = [String: Any]
        let unavailable = MediaError.message("未找到可下载的快手公开视频。")
        guard kuaishouShare(source), source.path.hasPrefix("/fw/photo/"),
              let marker = html.range(of: #"window\.INIT_STATE\s*=\s*"#, options: .regularExpression),
              let end = html[marker.upperBound...].range(of: "</script>") else { throw unavailable }
        let json = html[marker.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ";")))
        let id = source.lastPathComponent
        guard let state = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object,
              let photo = state.values.compactMap({ ($0 as? Object)?["photo"] as? Object }).first(where: {
                  let info = $0["share_info"] as? String ?? ""
                  return info.split(separator: "&").contains("photoId=\(id)")
              }), photo["photoType"] as? String == "VIDEO" else { throw unavailable }

        func address(_ entry: Object) -> URL? {
            guard let raw = entry["url"] as? String, let url = URL(string: raw),
                  isHTTP(url), url.scheme == "https", let host = url.host?.lowercased(),
                  [".kwimgs.com", ".yximgs.com", ".ndcimgs.com", ".kwaicdn.com", ".kuaishou.com"].contains(where: { host.hasSuffix($0) }) else { return nil }
            return url
        }
        let main = (photo["mainMvUrls"] as? [Object] ?? []).compactMap(address).filter { $0.pathExtension.lowercased() == "mp4" }
        let sets = (photo["manifest"] as? Object)?["adaptationSet"] as? [Object] ?? []
        let best = sets.flatMap { $0["representation"] as? [Object] ?? [] }.filter {
            $0["hidden"] as? Bool != true && $0["mute"] as? Bool != true && address($0)?.pathExtension.lowercased() == "mp4"
        }.max {
            ($0["height"] as? Int ?? 0, $0["avgBitrate"] as? Int ?? 0) <
            ($1["height"] as? Int ?? 0, $1["avgBitrate"] as? Int ?? 0)
        }
        let stream = best.flatMap(address)
        guard let video = main.first(where: { $0.lastPathComponent == stream?.lastPathComponent }) ?? stream ?? main.first else { throw unavailable }
        let caption = (photo["caption"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let author = photo["userName"] as? String ?? "快手"
        let title = ["", "...", "…"].contains(caption) ? "\(author) - \(id)" : caption
        let cover = (photo["coverUrls"] as? [Object] ?? []).compactMap(address).first
        let size = (best?["fileSize"] as? NSNumber)?.int64Value
        let width = best?["width"] as? Int ?? photo["width"] as? Int ?? 0
        let height = best?["height"] as? Int ?? photo["height"] as? Int ?? 0
        let label = (width > 0 && height > 0 ? "\(width) × \(height) · " : "") + "MP4"
        let resource = MediaResource(id: "kuaishou-" + id, kind: .video, title: title, previewURL: cover, downloadURL: video, originalURL: source,
            formats: [MediaFormat(id: "kuaishou-public", label: label, approximateBytes: size, sourceURL: video)],
            headers: ["User-Agent": mobileUserAgent, "Referer": "https://v.m.chenzhongtech.com/"], engineURL: video, approximateBytes: size)
        return MediaAnalysis(sourceURL: source, title: title, resources: [resource], warnings: [])
    }

    private static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Version/17.0 Mobile/15E148 Safari/604.1"
    private static func pageHeaders(_ source: URL) -> [String: String] {
        let host = source.host?.lowercased() ?? ""
        return ["douyin.com", "iesdouyin.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) ? ["User-Agent": mobileUserAgent] : [:]
    }
    static func douyinVideoID(_ source: URL) -> String? {
        guard isHTTP(source) else { return nil }
        let host = source.host?.lowercased() ?? "", path = source.pathComponents
        let index: Int
        if ["douyin.com", "www.douyin.com"].contains(host), path.count == 3, path[1] == "video" { index = 2 }
        else if ["iesdouyin.com", "www.iesdouyin.com"].contains(host), path.count == 4, path[1] == "share", path[2] == "video" { index = 3 }
        else { return nil }
        let id = path[index]
        return id.range(of: "^[0-9]{1,25}$", options: .regularExpression) != nil ? id : nil
    }
    private func douyinFallback(_ source: URL, op: MediaOperation) async throws -> MediaAnalysis? {
        guard let id = Self.douyinVideoID(source) else { return nil }
        let page = URL(string: "https://www.iesdouyin.com/share/video/" + id + "/")!
        let file = try await fetch(page, headers: Self.pageHeaders(page), limit: 4 * 1024 * 1024, op: op)
        defer { try? FileManager.default.removeItem(at: file) }
        let html = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        return try Self.parseDouyinShare(html, source: page)
    }
    static func parseDouyinShare(_ html: String, source: URL) throws -> MediaAnalysis {
        guard let id = douyinVideoID(source),
              let root = publicInitialState(html, variable: "_ROUTER_DATA"),
              let loaders = root["loaderData"] as? [String: Any],
              let page = loaders["video_(id)/page"] as? [String: Any],
              let response = page["videoInfoRes"] as? [String: Any] else {
            throw MediaError.message("Douyin mobile share response has no videoInfoRes.")
        }
        guard (response["status_code"] as? NSNumber)?.intValue == 0,
              let items = response["item_list"] as? [[String: Any]],
              let item = items.first(where: { ($0["aweme_id"] as? String) == id }),
              let video = item["video"] as? [String: Any] else {
            throw MediaError.message("Douyin mobile share missing requested video; status=\(response["status_code"] as? NSNumber ?? -1), items=\((response["item_list"] as? [Any])?.count ?? 0).")
        }
        for object in [item, video] {
            for flag in ["is_drm", "is_preview", "is_private"] where (object[flag] as? NSNumber)?.boolValue == true {
                throw MediaError.message("DRM or restricted Douyin video rejected.")
            }
        }
        guard let play = video["play_addr"] as? [String: Any],
              let address = (play["url_list"] as? [String])?.compactMap({ URL(string: $0) }).first(where: isHTTP) else {
            throw MediaError.message("Douyin share has no public play address.")
        }
        let title = (item["desc"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "抖音视频"
        let bytes = (play["data_size"] as? NSNumber)?.int64Value
        let size = bytes.flatMap { $0 > 0 ? $0 : nil }
        let width = (video["width"] as? NSNumber)?.intValue ?? 0, height = (video["height"] as? NSNumber)?.intValue ?? 0
        let label = (width > 0 && height > 0 ? "\(width) × \(height) · " : "") + "MP4 · 含音频"
        let cover = (video["cover"] as? [String: Any])?["url_list"] as? [String] ?? []
        let preview = cover.compactMap { URL(string: $0) }.first(where: isHTTP)
        let resource = MediaResource(id: "douyin-public-" + id, kind: .video, title: title, previewURL: preview, downloadURL: address, originalURL: source,
            formats: [MediaFormat(id: "douyin-public", label: label, approximateBytes: size, sourceURL: address)],
            headers: ["User-Agent": mobileUserAgent, "Referer": "https://www.iesdouyin.com/"], engineURL: address, approximateBytes: size)
        return MediaAnalysis(sourceURL: source, title: title, resources: [resource], warnings: [])
    }
    static func bilibiliVideoURL(_ source: URL) -> URL? {
        guard ["http", "https"].contains(source.scheme?.lowercased() ?? ""),
              ["www.bilibili.com", "bilibili.com"].contains(source.host?.lowercased() ?? "") else { return nil }
        let path = source.pathComponents
        guard path.count >= 3, path[1] == "video", path[2].range(of: "^BV[A-Za-z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        var parts = URLComponents(url: source, resolvingAgainstBaseURL: false)
        parts?.host = "www.bilibili.com"
        return parts?.url
    }
    private func bilibiliFallback(_ input: URL, op: MediaOperation) async throws -> MediaAnalysis? {
        guard let source = Self.bilibiliVideoURL(input) else { return nil }
        let bvid = source.pathComponents[2]
        let headers = ["Referer": "https://www.bilibili.com/", "User-Agent": "Mozilla/5.0"]
        func api(_ path: String, query: [URLQueryItem]) async throws -> [String: Any] {
            var parts = URLComponents(string: "https://api.bilibili.com" + path)!
            parts.queryItems = query
            let file = try await fetch(parts.url!, headers: headers, limit: 4 * 1024 * 1024, op: op)
            defer { try? FileManager.default.removeItem(at: file) }
            guard let response = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
                  (response["code"] as? NSNumber)?.intValue == 0, let data = response["data"] as? [String: Any] else {
                throw MediaError.message("B站公开接口当前不可用。")
            }
            return data
        }
        let view = try await api("/x/web-interface/view", query: [URLQueryItem(name: "bvid", value: bvid)])
        let pages = view["pages"] as? [[String: Any]] ?? []
        let pageText = URLComponents(url: source, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "p" }?.value
        let pageNumber = pageText.flatMap(Int.init) ?? 1
        guard pageNumber > 0, let page = pages.first(where: { ($0["page"] as? NSNumber)?.intValue == pageNumber }), let cid = page["cid"] as? NSNumber else {
            throw MediaError.message("B站视频分P不存在或不可用。")
        }
        let play = try await api("/x/player/playurl", query: [URLQueryItem(name: "bvid", value: bvid), URLQueryItem(name: "cid", value: cid.stringValue), URLQueryItem(name: "qn", value: "80"), URLQueryItem(name: "fnval", value: "0"), URLQueryItem(name: "fnver", value: "0")])
        var selectedView = view
        selectedView["duration"] = page["duration"] ?? view["duration"]
        if pages.count > 1, let part = page["part"] as? String { selectedView["title"] = (view["title"] as? String ?? "B站视频") + " · " + part }
        return try Self.parseBilibiliPublic(view: selectedView, play: play, source: source)
    }
    static func parseBilibiliPublic(view: [String: Any], play: [String: Any], source: URL) throws -> MediaAnalysis {
        let rights = view["rights"] as? [String: Any] ?? [:]
        guard (rights["pay"] as? NSNumber)?.intValue ?? 0 == 0,
              (rights["ugc_pay"] as? NSNumber)?.intValue ?? 0 == 0,
              (play["is_preview"] as? NSNumber)?.boolValue != true,
              (play["is_drm"] as? NSNumber)?.boolValue != true else {
            throw MediaError.message("B站内容受付费、试看或DRM限制，不提供下载。")
        }
        let segments = play["durl"] as? [[String: Any]] ?? []
        guard segments.count == 1, let segment = segments.first,
              let address = segment["url"] as? String, let url = URL(string: address), isHTTP(url),
              let length = (segment["length"] as? NSNumber)?.doubleValue, length > 0,
              let duration = (view["duration"] as? NSNumber)?.doubleValue,
              duration <= 0 || length / 1000 >= duration - 3 else {
            throw MediaError.message("B站公开接口未返回完整的单文件视频。")
        }
        let title = view["title"] as? String ?? "B站视频"
        let headers = ["Referer": "https://www.bilibili.com/", "User-Agent": "Mozilla/5.0"]
        let quality = (play["quality"] as? NSNumber)?.intValue ?? 0
        let qualities = (play["accept_quality"] as? [NSNumber])?.map(\.intValue) ?? []
        let descriptions = play["accept_description"] as? [String] ?? []
        let label = qualities.firstIndex(of: quality).flatMap { $0 < descriptions.count ? descriptions[$0] : nil } ?? "公开可用质量"
        let size = (segment["size"] as? NSNumber)?.int64Value
        let cover = (view["pic"] as? String).flatMap(URL.init(string:)).flatMap { isHTTP($0) ? $0 : nil }
        var resources = [MediaResource(id: "bilibili-public-video", kind: .video, title: title, previewURL: cover, downloadURL: url, originalURL: source,
            formats: [MediaFormat(id: "public-\(quality)", label: label + " · MP4", approximateBytes: size, sourceURL: url)], headers: headers, engineURL: url, approximateBytes: size)]
        if let cover { resources.append(MediaResource(id: "bilibili-cover", kind: .cover, title: title, previewURL: cover, downloadURL: cover, originalURL: source, formats: [], headers: headers)) }
        return MediaAnalysis(sourceURL: source, title: title, resources: resources, warnings: [])
    }
    func download(_ selections: [DownloadSelection], to directory: URL, didSave: @escaping (String, [URL]) async -> Void = { _, _ in }, transfer: @escaping (DownloadTransfer) -> Void = { _ in }, progress: @escaping (String) -> Void) async throws -> [URL] {
        cancel()
        let op = begin(); defer { finish(op) }
        return try await withTaskCancellationHandler(operation: {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else { throw MediaError.message("请选择有效的保存文件夹。") }
            var files: [URL] = []
            for (index, selection) in selections.enumerated() {
                try op.check()
                progress("正在下载 \(index + 1)/\(selections.count) 项…")
                let resource = selection.resource
                let firstFile = files.count
                func report(_ frame: DownloadTransfer) {
                    var tagged = frame
                    tagged.resourceID = resource.id
                    transfer(tagged)
                }
                report(DownloadTransfer(downloadedBytes: 0, totalBytes: nil, bytesPerSecond: nil, scope: "当前文件"))
                let singletonDirect = resource.kind == .video && resource.engineURL != nil && !Self.isManifest(resource.engineURL!)
                if resource.kind == .video && !resource.formats.isEmpty && !singletonDirect {
                    let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: staging) }
                    let selected = selection.formatID ?? "bestvideo+bestaudio/best"
                    guard selection.formatID == nil || resource.formats.contains(where: { $0.id == selected }) else { throw MediaError.message("所选视频格式已失效，请重新解析。") }
                    let videoOnly = resource.formats.first(where: { $0.id == selected })?.label.contains("合并音频") == true
                    let format = resource.engineURL != nil ? "bestvideo+bestaudio/best" : (videoOnly ? selected + "+bestaudio/" + selected : selected)
                    var args = engineArguments + ["--no-part", "--no-overwrites", "--max-filesize", "4G", "--format", format, "--merge-output-format", "mp4", "--output", staging.appendingPathComponent("media.%(ext)s").path]
                    if resource.engineURL == nil, let entry = resource.entryID {
                        guard !entry.isEmpty, entry.range(of: "^[A-Za-z0-9_.:-]+$", options: .regularExpression) != nil else { throw MediaError.message("该资源的条目标识无法安全定位，请使用独立视频链接。") }
                        args += ["--match-filter", "id = '\(entry)'"]
                    }
                    for (key, value) in resource.headers where Self.validHeader(key, value) { args += ["--add-headers", key + ":" + value] }
                    args += ["--progress", "--newline", "--progress-delta", "0.2", "--progress-template",
                        #"download:NIUMA_TRANSFER {"downloaded":"%(progress.downloaded_bytes|0)s","total":"%(progress.total_bytes|0)s","estimate":"%(progress.total_bytes_estimate|0)s","speed":"%(progress.speed|0)s","status":"%(progress.status)s"}"#,
                        "--progress-template", "postprocess:NIUMA_POSTPROCESS %(progress.status)s"]
                    _ = try await run(args + ["--", (resource.engineURL ?? resource.originalURL).absoluteString], op: op, transfer: report)
                    try op.check()
                    let candidates = try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil).filter { !$0.lastPathComponent.hasSuffix(".part") && !$0.lastPathComponent.hasSuffix(".ytdl") }
                    guard !candidates.isEmpty else { throw MediaError.message("引擎未生成可保存的视频。") }
                    for file in candidates {
                        let name = Self.safeFilename(resource.title, fallback: "video") + "." + file.pathExtension
                        files.append(try await saveDownloadedFile(file, resource: resource, directory: directory, name: name, op: op, transfer: report))
                    }
                } else {
                    guard let url = resource.engineURL ?? resource.downloadURL, Self.isHTTP(url) else { throw MediaError.message("资源缺少可下载的公开链接。") }
                    let temp = try await fetch(url, headers: resource.headers, limit: resource.kind == .video ? 4 * 1024 * 1024 * 1024 : 200 * 1024 * 1024, op: op, mediaOnly: true, transfer: report)
                    defer { try? FileManager.default.removeItem(at: temp) }
                    try op.check()
                    let ext = temp.pathExtension.isEmpty ? url.pathExtension.lowercased() : temp.pathExtension
                    let safeExt = !ext.isEmpty && ext.count <= 6 && ext.allSatisfy({ $0.isLetter || $0.isNumber }) ? ext : (resource.kind == .video ? "mp4" : "jpg")
                    let name = Self.safeFilename(resource.title, fallback: resource.kind.rawValue) + "." + safeExt
                    files.append(try await saveDownloadedFile(temp, resource: resource, directory: directory, name: name, op: op, transfer: report))
                }
                await didSave(resource.id, Array(files.dropFirst(firstFile)))
                try op.check()
            }
            progress("已保存 \(files.count) 个文件")
            return files
        }, onCancel: { op.cancel() })
    }
    private func saveDownloadedFile(_ file: URL, resource: MediaResource, directory: URL, name: String,
                                    op: MediaOperation, transfer: (DownloadTransfer) -> Void) async throws -> URL {
        try op.check()
        if resource.kind == .video, resource.originalURL.host?.lowercased() == "v.qq.com",
           (name as NSString).pathExtension.lowercased() == "mp4" {
            let asset = AVURLAsset(url: file)
            if try await !asset.load(.isPlayable),
               let track = try await asset.loadTracks(withMediaType: .video).first,
               let format = try await track.load(.formatDescriptions).first,
               CMFormatDescriptionGetMediaSubType(format) == 0x68657631 { // hev1
                guard try await !asset.load(.hasProtectedContent) else { throw MediaError.message("DRM protected media.") }
                transfer(DownloadTransfer(downloadedBytes: 0, totalBytes: nil, bytesPerSecond: nil, scope: "", processing: true))
                let remuxed = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
                defer { try? FileManager.default.removeItem(at: remuxed) }
                _ = try await run(["-nostdin", "-v", "error", "-n", "-protocol_whitelist", "file", "-i", file.path,
                                   "-map", "0", "-c", "copy", "-tag:v:0", "hvc1", "-movflags", "+faststart", remuxed.path],
                                  op: op, tool: "ffmpeg")
                guard try await AVURLAsset(url: remuxed).load(.isPlayable) else { throw MediaError.message("视频封装失败。") }
                try op.check()
                return try Self.moveWithoutOverwrite(remuxed, directory: directory, name: name)
            }
        }
        try op.check()
        return try Self.moveWithoutOverwrite(file, directory: directory, name: name)
    }

    private func run(_ arguments: [String], op: MediaOperation, tool: String = "yt-dlp", transfer: ((DownloadTransfer) -> Void)? = nil) async throws -> Data {
        try op.check()
        let executable = engineDirectory.appendingPathComponent(tool)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw MediaError.message("下载引擎不可用，请重新打开应用。") }
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                let err = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                FileManager.default.createFile(atPath: out.path, contents: nil)
                FileManager.default.createFile(atPath: err.path, contents: nil)
                defer { try? FileManager.default.removeItem(at: out); try? FileManager.default.removeItem(at: err) }
                do {
                    let stdout = try FileHandle(forWritingTo: out); let stderr = try FileHandle(forWritingTo: err)
                    defer { try? stdout.close(); try? stderr.close() }
                    let process = Process(); process.executableURL = executable; process.arguments = arguments
                    process.environment = ["PATH": self.engineDirectory.path + ":/usr/bin:/bin", "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8"]
                    process.standardOutput = stdout; process.standardError = stderr
                    let progressOut = try FileHandle(forReadingFrom: out)
                    let progressErr = try FileHandle(forReadingFrom: err)
                    defer { try? progressOut.close(); try? progressErr.close() }
                    var outBuffer = Data(), errBuffer = Data()
                    func drain(_ handle: FileHandle, buffer: inout Data) throws {
                        guard let transfer else { return }
                        buffer.append(try handle.readToEnd() ?? Data())
                        while let newline = buffer.firstIndex(of: 10) {
                            let line = String(decoding: buffer[..<newline], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                            buffer.removeSubrange(...newline)
                            if let frame = DownloadTransfer.parseEngineLine(line) { transfer(frame) }
                        }
                    }
                    try op.attach(process)
                    let deadline = Date().addingTimeInterval(arguments.contains("--dump-single-json") ? 120 : 3600)
                    while process.isRunning {
                        do { try op.check() } catch { op.cancel(); throw error }
                        if Date() > deadline { op.cancel(); throw MediaError.message("解析或下载超时，请稍后重试。") }
                        let size = max((try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, (try? err.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                        if size > 20 * 1024 * 1024 { op.cancel(); throw MediaError.message("解析结果过大，已停止。") }
                        try drain(progressOut, buffer: &outBuffer)
                        try drain(progressErr, buffer: &errBuffer)
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                    process.waitUntilExit(); try op.check()
                    try drain(progressOut, buffer: &outBuffer)
                    try drain(progressErr, buffer: &errBuffer)
                    guard process.terminationStatus == 0 else {
                        let diagnostic = (try? String(contentsOf: err, encoding: .utf8)) ?? ""
                        MediaDiagnostics.record(stage: "engine_failure", message: "exit=\(process.terminationStatus) " + diagnostic, host: arguments.last.flatMap { URL(string: $0)?.host })
                        if diagnostic.lowercased().contains("unsupported url") { throw MediaError.unsupported }
                        throw MediaError.message(Self.engineFailure(diagnostic))
                    }
                    continuation.resume(returning: try Data(contentsOf: out))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
    private func fetch(_ url: URL, headers: [String: String], limit: Int, op: MediaOperation, mediaOnly: Bool = false, responseURL: ((URL) -> Void)? = nil, transfer: ((DownloadTransfer) -> Void)? = nil) async throws -> URL {
        guard Self.isHTTP(url) else { throw MediaError.message("仅支持 HTTP/HTTPS 公开资源。") }
        try op.check()
        var request = URLRequest(url: url)
        for (key, value) in headers where Self.validHeader(key, value) { request.setValue(value, forHTTPHeaderField: key) }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do { (bytes, response) = try await op.session.bytes(for: request) }
        catch {
            try op.check()
            guard Self.shouldRetryTLS12(error) else { throw error }
            MediaDiagnostics.record(stage: "tls12_fallback", message: "secureConnectionFailed; retry with verified TLS1.2", host: url.host)
            (bytes, response) = try await op.tls12Session.bytes(for: request)
        }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), Self.isHTTP(http.url ?? url) else {
            MediaDiagnostics.record(stage: "http_failure", message: "status=\((response as? HTTPURLResponse)?.statusCode ?? 0)", host: url.host)
            throw MediaError.message("资源请求失败或没有访问权限。")
        }
        if let url = http.url { responseURL?(url) }
        let mime = response.mimeType?.lowercased() ?? ""
        if mediaOnly && http.value(forHTTPHeaderField: "Content-Type") != nil && (mime.hasPrefix("text/") || mime.contains("json") || mime.contains("xml")) { throw MediaError.message("服务器返回网页或错误文本，未保存为媒体文件。") }
        guard response.expectedContentLength <= limit else { throw MediaError.message("资源超过大小限制。") }
        let extensions = ["image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/gif": "gif", "image/avif": "avif", "image/heic": "heic", "video/mp4": "mp4", "video/webm": "webm", "video/quicktime": "mov"]
        var temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if mediaOnly, let ext = extensions[mime] { temp.appendPathExtension(ext) }
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        let handle = try FileHandle(forWritingTo: temp)
        var succeeded = false
        defer { try? handle.close(); if !succeeded { try? FileManager.default.removeItem(at: temp) } }
        var buffer = Data(); var total = 0
        let started = ProcessInfo.processInfo.systemUptime
        var lastTime = started, lastBytes = 0
        let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased()
        let expected: Int64? = response.expectedContentLength > 0 && (encoding == nil || encoding == "identity") ? response.expectedContentLength : nil
        transfer?(DownloadTransfer(downloadedBytes: 0, totalBytes: expected, bytesPerSecond: nil, scope: "当前文件"))
        for try await byte in bytes {
            buffer.append(byte); total += 1
            if buffer.count >= 65536 {
                try op.check(); try handle.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true)
                let now = ProcessInfo.processInfo.systemUptime
                if transfer != nil, now - lastTime >= 0.2 {
                    transfer?(DownloadTransfer(downloadedBytes: Int64(total), totalBytes: expected,
                        bytesPerSecond: Double(total - lastBytes) / (now - lastTime), scope: "当前文件"))
                    lastTime = now; lastBytes = total
                }
            }
            if total > limit { throw MediaError.message("资源超过大小限制，已停止下载。") }
        }
        try op.check()
        guard total > 0 else { throw MediaError.message("服务器返回空资源。") }
        try handle.write(contentsOf: buffer); succeeded = true
        transfer?(DownloadTransfer(downloadedBytes: Int64(total), totalBytes: expected,
            bytesPerSecond: Double(total) / max(0.001, ProcessInfo.processInfo.systemUptime - started), scope: "当前文件"))
        return temp
    }
    static func engineFailure(_ diagnostic: String) -> String {
        let text = diagnostic.lowercased()
        if text.contains("drm") { return "该资源受 DRM 保护，无法下载。" }
        if ["not a bot", "confirm you’re human", "confirm you're human", "captcha"].contains(where: { text.contains($0) }) {
            return "平台触发了人机验证（反爬风控），不代表视频必须登录才能观看。请先在浏览器确认链接可播放，稍后重试或检查当前网络出口。"
        }
        if text.contains("fresh cookies") { return "平台访问校验未通过，不代表视频必须登录观看。" }
        if ["login", "log in", "sign in", "registered users", "authentication", "cookies"].contains(where: { text.contains($0) }) { return "该页面需要登录状态或登录校验；本工具未读取浏览器账号。" }
        if ["ip is blocked", "ip blocked", "access denied", "forbidden", "http error 403", "rate limit", "geo-restricted", "not available in your country"].contains(where: { text.contains($0) }) { return "平台存在访问限制（IP、地区或请求频率）。" }
        if ["ssl", "certificate", "tls"].contains(where: { text.contains($0) }) { return "网络 TLS 连接或证书校验失败。" }
        if ["unavailable", "not available", "not found", "http error 404", "removed", "deleted"].contains(where: { text.contains($0) }) { return "该资源已失效或当前不可用。" }
        if ["timed out", "timeout", "connection", "unable to download webpage"].contains(where: { text.contains($0) }) { return "网络连接失败或请求超时。" }
        return "解析引擎暂不支持该页面或未找到可用视频。"
    }
    private static func normalizedLinkText(_ text: String) -> String {
        text.replacingOccurrences(of: #"https\://"#, with: "https://")
            .replacingOccurrences(of: #"http\://"#, with: "http://")
    }
    static func analysisURLs(_ text: String) throws -> [URL] {
        let normalized = normalizedLinkText(text)
        let source = try extractURL(normalized)
        // Only infer both protocols when the author omitted one; preserve explicit HTTPS.
        guard normalized.range(of: "https?://", options: [.regularExpression, .caseInsensitive]) == nil,
              var components = URLComponents(url: source, resolvingAgainstBaseURL: false) else { return [source] }
        components.scheme = "http"
        guard let fallback = components.url else { return [source] }
        return [source, fallback]
    }
    static func extractURL(_ input: String) throws -> URL {
        let text = normalizedLinkText(input)
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let links = detector.matches(in: text, range: range).compactMap { match -> URL? in
            guard let range = Range(match.range, in: text) else { return nil }
            let value = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: "。，、；！？）】》」』\"'.,;!"))
            guard let detected = match.url, isHTTP(detected) else { return nil }
            let hasProtocol = value.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil
            guard let url = URL(string: hasProtocol ? value : "https://" + value), isHTTP(url) else { return nil }
            if url.host?.lowercased() == "bilibili.com", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                parts.host = "www.bilibili.com"
                return parts.url
            }
            return TencentVideo.mobilePage(url) ?? url
        }
        let unique = Array(Set(links))
        if unique.isEmpty && text.contains("#小程序://") { throw UserMediaFailure.miniProgramLink }
        guard unique.count == 1 else { throw MediaError.message(unique.isEmpty ? "请粘贴一个有效的 HTTP/HTTPS 分享链接。" : "检测到多个不同链接，请每次只解析一个。") }
        return unique[0]
    }
    static func isManifest(_ url: URL) -> Bool { ["m3u8", "mpd"].contains(url.pathExtension.lowercased()) }
    static func isHTTP(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil && url.user == nil && url.password == nil }
    private static func validHeader(_ key: String, _ value: String) -> Bool { !key.contains("\n") && !key.contains("\r") && !value.contains("\n") && !value.contains("\r") }
    static func safeFilename(_ value: String, fallback: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let cleaned = value.components(separatedBy: forbidden).joined(separator: "_").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var name = String((cleaned.isEmpty ? fallback : cleaned).prefix(120))
        // macOS limits each path component in bytes, not Chinese/emoji characters.
        while name.utf8.count > 180 { name.removeLast() }
        return name.isEmpty ? "resource" : name
    }
    private static func moveWithoutOverwrite(_ source: URL, directory: URL, name: String) throws -> URL {
        let base = (name as NSString).deletingPathExtension; let ext = (name as NSString).pathExtension
        for index in 0..<10000 {
            let candidate = directory.appendingPathComponent(index == 0 ? name : base + " (\(index))." + ext)
            do { try FileManager.default.moveItem(at: source, to: candidate); return candidate }
            catch { if FileManager.default.fileExists(atPath: candidate.path) { continue }; throw error }
        }
        throw MediaError.message("同名文件过多，请选择其他保存位置。")
    }
    static func merging(_ base: MediaAnalysis, with page: MediaAnalysis) -> MediaAnalysis {
        let bodyIDs = Set(page.resources.filter { $0.kind == .image }.compactMap { $0.downloadURL.map(imageIdentity) })
        var resources = base.resources.filter { resource in
            !(resource.kind == .cover && resource.downloadURL.map { bodyIDs.contains(imageIdentity($0)) } == true)
        }
        var seen = Set(resources.compactMap { resource in resource.downloadURL.map { resource.kind == .video ? $0.absoluteString : imageIdentity($0) } })
        for resource in resources { for format in resource.formats { if let url = format.sourceURL { seen.insert(url.absoluteString) } } }
        for resource in page.resources {
            guard resources.count < 200, let url = resource.downloadURL, seen.insert(resource.kind == .video ? url.absoluteString : imageIdentity(url)).inserted else { continue }
            resources.append(MediaResource(id: "page-" + resource.id, kind: resource.kind, title: resource.title, previewURL: resource.previewURL, downloadURL: url, originalURL: base.sourceURL, formats: resource.formats, headers: resource.headers, engineURL: resource.engineURL, entryID: resource.entryID))
        }
        return MediaAnalysis(sourceURL: base.sourceURL, title: page.title == page.sourceURL.host ? base.title : page.title, resources: resources, warnings: base.warnings)
    }
    static func parseJSON(_ data: Data, source: URL) throws -> MediaAnalysis {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MediaError.message("解析结果无效。") }
        var resources: [MediaResource] = []; var seen = Set<String>(); var count = 0; var truncated = false
        func address(_ value: Any?) -> URL? {
            guard let text = value as? String, let url = URL(string: text, relativeTo: source)?.absoluteURL, isHTTP(url) else { return nil }; return url
        }
        func addImage(_ url: URL, kind: ResourceKind, title: String, original: URL, headers: [String: String]) {
            guard seen.insert(url.absoluteString).inserted else { return }
            resources.append(MediaResource(id: "\(kind.rawValue)-\(resources.count)", kind: kind, title: title, previewURL: url, downloadURL: url, originalURL: original, formats: [], headers: headers))
        }
        func visit(_ item: [String: Any], depth: Int) throws {
            guard depth <= 4, count < 50 else { truncated = true; return }; count += 1
            if item["has_drm"] as? Bool == true { throw MediaError.message("该资源受 DRM 保护，无法下载。") }
            let title = item["title"] as? String ?? root["title"] as? String ?? "公开资源"
            let original = address(item["webpage_url"]) ?? source
            let headers = item["http_headers"] as? [String: String] ?? [:]
            let thumbnail = address(item["thumbnail"]) ?? (item["thumbnails"] as? [[String: Any]])?.reversed().compactMap { address($0["url"]) }.first
            let rawFormats = item["formats"] as? [[String: Any]] ?? []
            let formats = rawFormats.compactMap { format -> MediaFormat? in
                guard let id = format["format_id"] as? String, format["has_drm"] as? Bool != true,
                      let codec = format["vcodec"] as? String, codec != "none", codec != "images", format["ext"] as? String != "mhtml" else { return nil }
                let height = (format["height"] as? NSNumber)?.intValue
                let width = (format["width"] as? NSNumber)?.intValue
                let resolution: String
                if let width, let height, width > 0, height > width { resolution = "\(width) × \(height) · " }
                else { resolution = height.map { "\($0)p · " } ?? "" }
                let ext = format["ext"] as? String ?? "video"
                return MediaFormat(id: id, label: resolution + ext.uppercased() + (format["acodec"] as? String == "none" ? " · 合并音频" : ""), approximateBytes: (format["filesize"] as? NSNumber ?? format["filesize_approx"] as? NSNumber)?.int64Value, sourceURL: address(format["url"]))
            }
            if !rawFormats.isEmpty && rawFormats.allSatisfy({ $0["has_drm"] as? Bool == true }) { throw MediaError.message("该资源受 DRM 保护，无法下载。") }
            let direct = address(item["url"])
            let ext = item["ext"] as? String ?? ""
            let imageExts = ["jpg", "jpeg", "png", "webp", "gif", "avif", "heic"]
            let video = !formats.isEmpty || (direct != nil && ["mp4", "webm", "mkv", "mov", "m3u8", "flv", "avi", "m4v"].contains(ext) && (item["vcodec"] as? String != "none") && !["url", "url_transparent", "playlist"].contains(item["_type"] as? String ?? ""))
            if video {
                let key = "video:" + original.absoluteString + ":" + (item["id"] as? String ?? "")
                if seen.insert(key).inserted {
                    let preciseDirect = formats.count <= 1 && !formats.contains(where: { $0.label.contains("合并音频") }) ? (direct ?? formats.first?.sourceURL) : nil
                    let isDirectFile = preciseDirect.map { ["mp4", "webm", "mov", "mkv", "flv", "avi", "m4v", "m3u8", "mpd"].contains($0.pathExtension.lowercased()) } ?? false
                    resources.append(MediaResource(id: "video-\(resources.count)", kind: .video, title: title, previewURL: thumbnail, downloadURL: direct ?? formats.first?.sourceURL, originalURL: original, formats: formats.isEmpty ? [MediaFormat(id: "bestvideo+bestaudio/best", label: "最佳可用质量", approximateBytes: nil)] : formats, headers: headers, engineURL: isDirectFile ? preciseDirect : nil, entryID: depth > 0 ? item["id"] as? String : nil, approximateBytes: (item["filesize"] as? NSNumber ?? item["filesize_approx"] as? NSNumber)?.int64Value))
                }
            }
            // Reserve the cover URL first so it never appears again as a body image.
            if let thumbnail { addImage(thumbnail, kind: .cover, title: title + " · 封面", original: original, headers: headers) }
            var images = item["images"] as? [[String: Any]] ?? []
            images += (item["images"] as? [String] ?? []).map { ["url": $0] }
            for image in images {
                if let url = address(image["url"] ?? image["src"]) { addImage(url, kind: .image, title: title + " · 图片 \(resources.filter { $0.kind == .image }.count + 1)", original: original, headers: headers) }
            }
            if !video, let direct, imageExts.contains(ext) { addImage(direct, kind: .image, title: title, original: original, headers: headers) }
            for child in (item["entries"] as? [[String: Any]] ?? []).prefix(50) { try visit(child, depth: depth + 1) }
            if (item["entries"] as? [Any])?.count ?? 0 > 50 { truncated = true }
        }
        try visit(root, depth: 0)
        guard !resources.isEmpty else { throw MediaError.message("页面没有可识别的公开视频或图片。") }
        return MediaAnalysis(sourceURL: source, title: root["title"] as? String ?? "公开资源", resources: resources, warnings: truncated ? ["页面资源过多，仅显示前 50 项。"] : [])
    }
    // Parse only a JSON-shaped assignment; no JavaScript is evaluated.
    static func publicInitialState(_ html: String, variable: String = "__INITIAL_STATE__") -> [String: Any]? {
        guard let expression = try? NSRegularExpression(pattern: "window\\." + NSRegularExpression.escapedPattern(for: variable) + "\\s*=\\s*"), let match = expression.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)), let range = Range(match.range, in: html) else { return nil }
        let bytes = Array(html[range.upperBound...].utf8.prefix(4 * 1024 * 1024))
        guard bytes.first == 123 else { return nil }
        var output = Data(); var depth = 0; var quoted = false; var escaped = false; var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if quoted {
                output.append(byte)
                if escaped { escaped = false } else if byte == 92 { escaped = true } else if byte == 34 { quoted = false }
            } else if byte == 34 { quoted = true; output.append(byte) }
            else if byte == 123 || byte == 91 { depth += 1; output.append(byte) }
            else if byte == 125 || byte == 93 {
                depth -= 1; output.append(byte)
                if depth == 0 { return (try? JSONSerialization.jsonObject(with: output)) as? [String: Any] }
            } else if byte == 117 && index + 9 <= bytes.count && Array(bytes[index..<(index + 9)]) == Array("undefined".utf8) {
                output.append(contentsOf: "null".utf8); index += 8
            } else { output.append(byte) }
            index += 1
        }
        return nil
    }
    static func pageReferer(_ source: URL) -> String {
        var components = URLComponents(url: source, resolvingAgainstBaseURL: true)
        components?.query = nil; components?.fragment = nil
        return components?.url?.absoluteString ?? source.absoluteString
    }
    static func imageIdentity(_ url: URL) -> String {
        if url.host?.lowercased().hasSuffix(".xhscdn.com") == true {
            return "xhscdn:" + (url.path.split(separator: "!", maxSplits: 1).first.map(String.init) ?? url.path)
        }
        return url.absoluteString
    }
    static func parseHTML(_ html: String, source: URL) throws -> MediaAnalysis {
        func decode(_ text: String) -> String {
            text.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
        }
        func matches(_ expression: String, _ text: String) -> [[String]] {
            guard let regex = try? NSRegularExpression(pattern: expression, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
            return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { result in (0..<result.numberOfRanges).map { index in Range(result.range(at: index), in: text).map { String(text[$0]) } ?? "" } }
        }
        let htmlTitle = matches("<title[^>]*>(.*?)</title>", html).first.map { decode($0[1]).trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        var title = htmlTitle ?? source.host ?? "网页资源"
        let tags = matches("<(meta|img|video|source)\\b([^>]*)>", html)
        var candidates: [(ResourceKind, String)] = []
        var bodyImageIDs = Set<String>()
        if let note = publicInitialState(html)?["note"] as? [String: Any], let map = note["noteDetailMap"] as? [String: Any] {
            let current = (note["currentNoteId"] as? String).flatMap { map[$0] } ?? (note["firstNoteId"] as? String).flatMap { map[$0] }
            let entries = current.map { [$0] } ?? Array(map.values.prefix(50))
            for entry in entries {
                guard let item = (entry as? [String: Any])?["note"] as? [String: Any] else { continue }
                for image in (item["imageList"] as? [[String: Any]] ?? []).prefix(200) {
                    let info = image["infoList"] as? [[String: Any]] ?? []
                    let preferred = info.first { ($0["imageScene"] as? String ?? "").contains("DFT") }?["url"] as? String
                    let choices = [image["urlDefault"] as? String, preferred, image["urlPre"] as? String] + info.map { $0["url"] as? String }
                    if let url = choices.compactMap({ $0.flatMap { URL(string: $0, relativeTo: source)?.absoluteURL } }).first(where: { isHTTP($0) }) {
                        bodyImageIDs.insert(imageIdentity(url)); candidates.append((.image, url.absoluteString))
                    }
                }
            }
        }
        for tag in tags.prefix(1000) {
            var attrs: [String: String] = [:]
            for match in matches("([a-zA-Z_:][-a-zA-Z0-9_:.]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", tag[2]) {
                attrs[match[1].lowercased()] = decode(match.dropFirst(2).first(where: { !$0.isEmpty }) ?? "")
            }
            let name = tag[1].lowercased()
            if name == "meta" {
                let key = (attrs["property"] ?? attrs["name"] ?? "").lowercased()
                if key == "og:title", htmlTitle == nil, let value = attrs["content"] { title = value }
                if ["og:image", "og:image:url", "twitter:image"].contains(key), let value = attrs["content"] { candidates.append((.cover, value)) }
                if ["og:video", "og:video:url", "og:video:secure_url"].contains(key), let value = attrs["content"] { candidates.append((.video, value)) }
            } else if let value = attrs["src"] ?? attrs["data-src"] {
                if name == "img" {
                    let classes = (attrs["class"] ?? "").lowercased().split(whereSeparator: { !$0.isLetter })
                    if classes.contains(where: { ["icon", "avatar", "logo", "emoji"].contains(String($0)) }) { continue }
                    if let width = Int(attrs["width"] ?? ""), width <= 96 { continue }
                    if let height = Int(attrs["height"] ?? ""), height <= 96 { continue }
                }
                if name == "source" {
                    let type = attrs["type"]?.lowercased() ?? ""
                    let ext = URL(string: value)?.pathExtension.lowercased() ?? ""
                    guard type.hasPrefix("video/") || ["mp4", "webm", "mov", "m3u8", "m4v"].contains(ext) else { continue }
                }
                candidates.append((name == "img" ? .image : .video, value))
            }
        }
        var resources: [MediaResource] = []; var seen = Set<String>()
        // Covers take precedence even when an img appeared earlier in the HTML.
        candidates.sort { ($0.0 == .cover ? 0 : 1) < ($1.0 == .cover ? 0 : 1) }
        for (kind, value) in candidates {
            guard let url = URL(string: value, relativeTo: source)?.absoluteURL, isHTTP(url) else { continue }
            if kind == .video && (["html", "htm", "php"].contains(url.pathExtension.lowercased()) || url.host?.lowercased().hasPrefix("player.") == true || url.path.lowercased().contains("/embed/")) { continue }
            let identity = kind == .video ? url.absoluteString : imageIdentity(url)
            if kind == .cover && bodyImageIDs.contains(identity) { continue }
            guard seen.insert(identity).inserted else { continue }
            if resources.count >= 200 { break }
            resources.append(MediaResource(id: "html-\(resources.count)", kind: kind, title: title + " · " + (kind == .cover ? "封面" : kind == .video ? "视频" : "图片") + " \(resources.count + 1)", previewURL: kind == .video ? nil : url, downloadURL: url, originalURL: source, formats: kind == .video && isManifest(url) ? [MediaFormat(id: "bestvideo+bestaudio/best", label: "最佳可用质量 · 合并流媒体", approximateBytes: nil)] : [], headers: ["Referer": Self.pageReferer(source)], engineURL: kind == .video && isManifest(url) ? url : nil))
        }
        guard !resources.isEmpty else { throw MediaError.message("网页中没有可直接下载的公开资源。") }
        return MediaAnalysis(sourceURL: source, title: title, resources: resources, warnings: ["使用网页公开资源扫描；动态加载、登录内容及受保护资源可能无法识别。"])
    }
}

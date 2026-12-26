import Foundation
import Darwin

@main struct MediaServiceTests {
    static func main() async throws {
        DownloadTransferTests.run()
        try await AnalysisRetryTests.run()
        let share = try MediaService.extractURL(#"https\://v.kuaishou.com/Example @作者 发了一个快手作品"#)
        precondition(MediaService.pageExpectsVideo(share))
        precondition(!MediaService.pageExpectsVideo(URL(string: "https://v.kuaishou.com.example.org/Example")!))
        let ksPage = URL(string: "https://v.m.chenzhongtech.com/fw/photo/example")!
        let ksHTML = """
        <script>window.INIT_STATE = {"entry":{"photo":{
          "photoType":"VIDEO","share_info":"userId=demo&photoId=example","caption":"...","userName":"作者",
          "coverUrls":[{"url":"https://p.yximgs.com/image.jpg"}],
          "mainMvUrls":[{"url":"https://v.kwimgs.com/high.mp4?sig=test"}],
          "manifest":{"adaptationSet":[{"representation":[
            {"url":"https://a.ndcimgs.com/high.mp4","height":720,"width":980,"avgBitrate":934,"fileSize":12345},
            {"url":"https://a.ndcimgs.com/low.mp4","height":720,"avgBitrate":584},
            {"url":"https://a.ndcimgs.com/hidden.mp4","height":1080,"hidden":true}
          ]}]}
        }}};</script>
        """
        let ks = try MediaService.parseKuaishou(ksHTML, source: ksPage)
        precondition(ks.resources.count == 1 && ks.title == "作者 - example")
        let clip = ks.resources[0]
        precondition(clip.kind == .video && clip.previewURL?.lastPathComponent == "image.jpg")
        precondition(clip.downloadURL?.absoluteString == "https://v.kwimgs.com/high.mp4?sig=test")
        precondition(clip.approximateBytes == 12345 && clip.engineURL == clip.downloadURL)
        for invalid in ["<html></html>", ksHTML.replacingOccurrences(of: "photoId=example", with: "photoId=example2"),
                        ksHTML.replacingOccurrences(of: "VIDEO", with: "IMAGE"),
                        ksHTML.replacingOccurrences(of: ".com/", with: ".com.invalid/")] {
            precondition((try? MediaService.parseKuaishou(invalid, source: ksPage)) == nil)
        }
        let url = URL(string: "https://example.com/post/1")!
        for playable in ["https://www.iq.com/short/trailer-id", "https://www.iq.com/play/trailer-id", "https://www.iqiyi.com/w_demo.html"] {
            precondition(MediaService.pageExpectsVideo(URL(string: playable)!), "Known iQIYI video returned a cover as the result")
        }
        precondition(!MediaService.pageExpectsVideo(URL(string: "https://www.iq.com.evil.example/play/demo")!))
        let mobileShare = URL(string: "https://m.v.qq.com/x/m/play?cid=mzc00200t3nn676&vid=b4101ti8pe7&url_from=share")!
        let tencentPage = try MediaService.extractURL(mobileShare.absoluteString)
        precondition(tencentPage.absoluteString == "https://v.qq.com/x/cover/mzc00200t3nn676/b4101ti8pe7.html",
                     "Tencent mobile share must resolve to the specified video")
        try await TencentVideoTests.run()
        let mixed = #"{"title":"Mixed","thumbnail":"https://cdn.example/cover.jpg","formats":[{"format_id":"137","vcodec":"avc1","acodec":"none","height":1080,"ext":"mp4"}],"images":[{"url":"https://cdn.example/photo.jpg"},{"url":"https://cdn.example/photo.jpg"},{"url":"https://cdn.example/cover.jpg"}]}"#
        let result = try MediaService.parseJSON(Data(mixed.utf8), source: url)
        precondition(result.resources.filter { $0.kind == .video }.count == 1)
        precondition(result.resources.filter { $0.kind == .image }.count == 1)
        precondition(result.resources.filter { $0.kind == .cover }.count == 1)
        precondition(result.resources.first { $0.kind == .video }!.formats.first!.id == "137")
        precondition(result.orderedResources.map(\.kind) == [.video], "videos must hide both body images and covers")
        let policyImages = MediaAnalysis(sourceURL: url, title: "images", resources: result.resources.filter { $0.kind != .video }, warnings: [])
        precondition(policyImages.orderedResources.map(\.kind) == [.image], "image-only results must exclude covers")
        let coversOnly = MediaAnalysis(sourceURL: url, title: "cover", resources: result.resources.filter { $0.kind == .cover }, warnings: [])
        precondition(coversOnly.orderedResources.isEmpty, "cover-only page must not become a downloadable result")
        let finalVideo = try MediaService.preferredAnalysis(result)
        precondition(finalVideo.resources.map(\.kind) == [.video])
        let finalImages = try MediaService.preferredAnalysis(policyImages)
        precondition(finalImages.resources.map(\.kind) == [.image])
        do { _ = try MediaService.preferredAnalysis(coversOnly); fatalError("cover-only analysis accepted") } catch {}

        // A Bilibili video page must not be accepted as image-only after engine failure.
        let biliURL = URL(string: "https://www.bilibili.com/video/BV17V1Tz2EKS?p=1")!
        let biliImagePage = try MediaService.parseHTML("<title>Video page</title><img src='https://cdn.example/icon.jpg'>", source: biliURL)
        do { _ = try MediaService.htmlFallbackAnalysis(biliImagePage, reason: "TLS"); fatalError("Bilibili video page incorrectly accepted as images") } catch {}
        let genericImages = try MediaService.htmlFallbackAnalysis(policyImages, reason: "TLS")
        precondition(genericImages.resources.count == 1)
        precondition(MediaService.bilibiliVideoURL(URL(string: "https://bilibili.com/video/BV17V1Tz2EKS?p=2")!)?.host == "www.bilibili.com")
        precondition(MediaService.bilibiliVideoURL(URL(string: "https://b23.tv/xJtlBO4")!) == nil)
        precondition(MediaService.bilibiliVideoURL(URL(string: "https://www.bilibili.com/read/cv123")!) == nil)
        precondition(MediaService.bilibiliVideoURL(URL(string: "https://www.bilibili.com.evil.example/video/BV17V1Tz2EKS")!) == nil)

        let videoRoutes = ["https://www.youtube.com/watch?v=demo", "https://youtu.be/demo", "https://www.douyin.com/video/123", "https://www.tiktok.com/@user/video/123", "https://www.kuaishou.com/short-video/demo", "https://v.qq.com/x/page/demo.html", "https://www.iqiyi.com/v_demo.html", "https://v.youku.com/v_show/id_demo.html"]
        for address in videoRoutes {
            let source = URL(string: address)!
            let page = try MediaService.parseHTML("<img src='https://cdn.example/logo.jpg'>", source: source)
            do { _ = try MediaService.htmlFallbackAnalysis(page, reason: "TLS"); fatalError("video route accepted as image: \(source.host!)") } catch {}
        }
        precondition(MediaService.pageExpectsVideo(url, html: "<meta content='video.other' property='og:type'>"))
        precondition(MediaService.pageExpectsVideo(url, html: "<script type='application/ld+json'>{\"@type\":\"VideoObject\"}</script>"))
        precondition(!MediaService.pageExpectsVideo(URL(string: "https://www.youtube.com.evil.example/watch?v=demo")!))
        let noteURL = URL(string: "https://www.xiaohongshu.com/explore/note")!
        precondition(!MediaService.pageExpectsVideo(noteURL, html: "<meta property='og:type' content='article'>"))

        let douyinSource = URL(string: "https://www.iesdouyin.com/share/video/7710025897592691066/")!
        let douyinItem: [String: Any] = ["aweme_id":"7710025897592691066", "desc":"Douyin public fixture", "video":["width":1080,"height":1920,"cover":["url_list":["javascript:alert(1)","https://cdn.example/douyin-cover.jpg"]],"play_addr":["url_list":["file:///etc/passwd","https://cdn.example/douyin.mp4"],"data_size":12345]]]
        func douyinHTML(_ item: [String: Any], status: Int = 0) throws -> String {
            let state: [String:Any] = ["loaderData":["video_(id)/page":["videoInfoRes":["status_code":status,"item_list":[item]]]]]
            return "<script>window._ROUTER_DATA = " + String(data:try JSONSerialization.data(withJSONObject:state),encoding:.utf8)! + ";</script>"
        }
        let mobile = try MediaService.parseDouyinShare(douyinHTML(douyinItem), source:douyinSource)
        precondition(mobile.resources.map(\.kind) == [.video] && mobile.title == "Douyin public fixture")
        precondition(mobile.resources[0].downloadURL?.host == "cdn.example" && mobile.resources[0].approximateBytes == 12345)
        precondition(mobile.resources[0].previewURL?.absoluteString == "https://cdn.example/douyin-cover.jpg", "mobile video cover missing")
        precondition(mobile.resources[0].engineURL == mobile.resources[0].downloadURL, "public mobile video must download directly")
        precondition(MediaService.douyinVideoID(URL(string:"https://www.douyin.com/video/7710025897592691066")!) == "7710025897592691066")
        precondition(MediaService.douyinVideoID(URL(string:"https://www.douyin.com.evil.example/video/7710025897592691066")!) == nil)
        for item in [douyinItem.merging(["aweme_id":"999"]) {_,b in b}, douyinItem.merging(["is_drm":true]) {_,b in b}, douyinItem.merging(["video":["play_addr":["url_list":["file:///etc/passwd"]]]]) {_,b in b}] {
            do { _ = try MediaService.parseDouyinShare(douyinHTML(item), source:douyinSource); fatalError("invalid Douyin share accepted") } catch {}
        }
        do { _ = try MediaService.parseDouyinShare(douyinHTML(douyinItem,status:403), source:douyinSource); fatalError("blocked Douyin state accepted") } catch {}
        precondition(MediaService.shouldRetryTLS12(URLError(.secureConnectionFailed)))
        precondition(!MediaService.shouldRetryTLS12(URLError(.serverCertificateUntrusted)))
        precondition(!MediaService.shouldRetryTLS12(CancellationError()))
        precondition(MediaService.engineFailure("Fresh cookies (not necessarily logged in) are needed").contains("访问校验"))

        let portraitJSON = #"{"title":"Portrait","formats":[{"format_id":"portrait","vcodec":"avc1","acodec":"aac","width":1080,"height":1920,"ext":"mp4"}]}"#
        let portrait = try MediaService.parseJSON(Data(portraitJSON.utf8), source: url)
        precondition(portrait.resources[0].formats[0].label.contains("1080 × 1920"), "portrait must show width and height, not misleading 1920p")

        precondition(MediaService.engineFailure("fresh cookies needed https://x.test/?token=secret").contains("访问校验"))
        for diagnostic in ["Sign in to confirm you’re not a bot. Use --cookies-from-browser for authentication.", "Sign in to confirm you're not a bot."] {
            let message = MediaService.engineFailure(diagnostic)
            precondition(message.contains("人机验证"), "bot challenge incorrectly classified as login-only content")
            precondition(!message.contains("本工具未读取浏览器账号"))
        }
        precondition(MediaService.engineFailure("Sign in to confirm your age").contains("登录"))
        precondition(MediaService.engineFailure("Your IP is blocked").contains("访问限制"))
        precondition(MediaService.engineFailure("Video unavailable").contains("不可用"))
        precondition(MediaService.engineFailure("SSL CERTIFICATE_VERIFY_FAILED").contains("TLS"))
        precondition(!MediaService.engineFailure("https://x.test/?token=secret").contains("secret"))
        let view: [String: Any] = ["title": "Public video", "duration": 100, "pic": "https://cdn.example/cover.jpg"]
        let play: [String: Any] = ["quality": 64, "accept_quality": [64], "accept_description": ["720P"], "durl": [["url": "https://cdn.example/movie.mp4", "size": 1024000, "length": 100000]]]
        let publicVideo = try MediaService.parseBilibiliPublic(view: view, play: play, source: url)
        precondition(publicVideo.resources.first?.kind == .video && publicVideo.resources.first?.approximateBytes == 1024000)
        precondition(publicVideo.resources.first!.sizeLabel().contains("约 "))
        precondition(!publicVideo.resources.first!.sizeLabel().contains("未知"))
        precondition(MediaService.fallbackWarnings(publicVideo, reason: "TLS").isEmpty)
        let imagesOnly = MediaAnalysis(sourceURL: url, title: "images", resources: publicVideo.resources.filter { $0.kind == .cover }, warnings: [])
        precondition(MediaService.fallbackWarnings(imagesOnly, reason: "TLS").first!.contains("尚未获取视频"))
        precondition(imagesOnly.resources.first!.sizeLabel() == "大小未知")
        for invalid: [String: Any] in [play.merging(["is_preview": true]) { _, b in b }, play.merging(["is_drm": true]) { _, b in b }, play.merging(["durl": [["url": "https://cdn.example/part.mp4", "length": 5000]]]) { _, b in b }] {
            do { _ = try MediaService.parseBilibiliPublic(view: view, play: invalid, source: url); fatalError("restricted or incomplete Bilibili video accepted") } catch {}
        }
        let shared = try MediaService.extractURL("分享 https://example.com/post/1。")
        precondition(shared == url)
        do { _ = try MediaService.extractURL("https://a.example/x https://b.example/y"); fatalError("multiple URLs accepted") } catch {}
        do { _ = try MediaService.extractURL("file:///etc/passwd"); fatalError("file accepted") } catch {}
        let bare = "bilibili.com/video/BV12myDzEEjs/?trackid=demo&spm_id_from=333.1007"
        let bareURL = try MediaService.extractURL(bare)
        precondition(bareURL.absoluteString == "https://www." + bare, "bare domain must preserve path/query and default to HTTPS")
        let candidates = try MediaService.analysisURLs(bare)
        precondition(candidates.map(\.scheme) == ["https", "http"])
        precondition(candidates[1].absoluteString == "http://www." + bare)
        let explicit = try MediaService.analysisURLs("https://" + bare)
        precondition(explicit == [bareURL], "explicit HTTPS must not silently downgrade")
        let unrelated = try MediaService.extractURL("https://api.bilibili.com/x")
        precondition(unrelated.host == "api.bilibili.com")
        let lookalike = try MediaService.extractURL("https://bilibili.com.example.org/video")
        precondition(lookalike.host == "bilibili.com.example.org")


        let sharedBare = try MediaService.extractURL("看看这个 bilibili.com/video/BV12myDzEEjs/。")
        precondition(sharedBare.absoluteString == "https://www.bilibili.com/video/BV12myDzEEjs/")
        let escaped = try MediaService.extractURL(#"分享 https\://v.douyin.com/t-5jxIkyjkY/ 看看"#)
        precondition(escaped.absoluteString == "https://v.douyin.com/t-5jxIkyjkY/")
        do { _ = try MediaService.extractURL("a.example/video b.example/video"); fatalError("multiple bare domains accepted") } catch {}

        let html = #"<title>A &amp; B</title><meta property="og:image" content="/cover.jpg"><img src="/photo.jpg"><img src="/photo.jpg"><video src="/clip.mp4"></video><img src="javascript:bad">"#
        let page = try MediaService.parseHTML(html, source: url)
        precondition(page.resources.count == 3)
        let stateHTML = #"<title>Note</title><meta property="og:image" content="https://sns-webpic-qc.xhscdn.com/path/image!nd_prv"><meta property="og:video" content="https://player.bilibili.com/player.html?bvid=test"><script>window.__INITIAL_STATE__={"ignored":undefined,"text":"undefined inside string","note":{"currentNoteId":"n1","noteDetailMap":{"n1":{"note":{"imageList":[{"urlPre":"https://sns-webpic-qc.xhscdn.com/path/image!nd_prv","urlDefault":"https://sns-webpic-qc.xhscdn.com/path/image!nd_dft","infoList":[{"imageScene":"WB_DFT","url":"https://sns-webpic-qc.xhscdn.com/path/image!nd_dft"}]}]}}}}};</script>"#
        let statePage = try MediaService.parseHTML(stateHTML, source: url)
        precondition(statePage.resources.count == 1 && statePage.resources[0].kind == .image, "public note image absent or duplicate cover")
        precondition(statePage.resources[0].downloadURL!.absoluteString.hasSuffix("!nd_dft"))
        let stateCover = try MediaService.parseJSON(Data(#"{"thumbnail":"https://sns-webpic-qc.xhscdn.com/path/image!different_size"}"#.utf8), source: url)
        precondition(MediaService.merging(stateCover, with: statePage).resources.count == 1, "cover variant duplicated body image")
        do { _ = try MediaService.parseHTML("<meta property='og:video' content='https://player.bilibili.com/player.html?x=1'>", source: url); fatalError("HTML embed treated as downloadable video") } catch {}
        let formatted = try MediaService.parseJSON(Data(#"{"title":"Formats","formats":[{"format_id":"v","vcodec":"avc1","acodec":"aac","url":"https://example.com/clip.mp4"}]}"#.utf8), source: url)
        let duplicate = try MediaService.parseHTML("<video src='/clip.mp4'></video><video src='/other.mp4'></video>", source: url)
        precondition(MediaService.merging(formatted, with: duplicate).resources.filter { $0.kind == .video }.count == 2)
        let manifest = try MediaService.parseHTML("<video src='/stream.m3u8'></video>", source: url)
        precondition(!manifest.resources[0].formats.isEmpty, "HLS treated as a bare file")
        let titles = try MediaService.parseHTML("<title>Actual Page</title><meta property='og:title' content='Share Card'><img src='/photo.jpg'>", source: url)
        precondition(titles.title == "Actual Page")
        let merged = MediaService.merging(result, with: page)
        precondition(merged.resources.filter { $0.kind == .video }.count == 2)
        precondition(merged.resources.filter { $0.kind == .image }.count == 2)
        precondition(merged.resources.filter { $0.kind == .cover }.count == 2)
        precondition(merged.title == "A & B")
        precondition(page.resources.first { $0.kind == .image }!.downloadURL!.absoluteString == "https://example.com/photo.jpg")
        do { _ = try MediaService.parseHTML("<p>Nothing</p>", source: url); fatalError("empty accepted") } catch {}
        do { _ = try MediaService.parseJSON(Data(#"{"has_drm":true,"url":"https://cdn.example/v.mp4"}"#.utf8), source: url); fatalError("DRM accepted") } catch {}
        precondition(MediaService.safeFilename("../a/b:*?", fallback: "image") == "_a_b___")
        precondition(MediaService.safeFilename(String(repeating: "字", count: 200), fallback: "image").utf8.count <= 180, "UTF-8 file name exceeds safe byte limit")
        let drmFormats = #"{"url":"https://cdn.example/encrypted.mp4","ext":"mp4","formats":[{"format_id":"drm","vcodec":"avc1","has_drm":true}]}"#
        do { _ = try MediaService.parseJSON(Data(drmFormats.utf8), source: url); fatalError("encrypted format accepted") } catch {}
        do { _ = try MediaService.parseHTML("<audio><source src='/music.mp3' type='audio/mpeg'></audio>", source: url); fatalError("audio labeled video") } catch {}
        let nested = #"{"entries":[{"title":"Photo","images":[{"url":"https://cdn.example/p.jpg"}]}]}"#
        let nestedResult = try MediaService.parseJSON(Data(nested.utf8), source: url)
        precondition(nestedResult.resources.count == 1)
        try await integration()
        print("PASS: mixed JSON, image dedup, cover distinction, URL validation, HTML fallback, no resources, DRM, safe names, nested entries, HTTP downloads + Referer, non-overwrite, HTML rejection, descendant cancellation")
    }
    static func urlForTest(_ port: Data) -> URL { URL(string: "http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/mixed")! }
    static func integration() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let realEngine = CommandLine.arguments.count > 1 ? URL(fileURLWithPath: CommandLine.arguments[1]) : nil
        let movie = temp.appendingPathComponent("video.mp4")
        if let realEngine {
            let generator = Process(); generator.executableURL = realEngine.appendingPathComponent("ffmpeg")
            generator.arguments = ["-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=blue:s=160x120:d=1", "-c:v", "mpeg4", movie.path]
            generator.standardOutput = FileHandle.nullDevice; try generator.run(); generator.waitUntilExit()
            precondition(generator.terminationStatus == 0)
        }
        let movie2 = temp.appendingPathComponent("video2.mp4")
        if let realEngine {
            let generator = Process(); generator.executableURL = realEngine.appendingPathComponent("ffmpeg")
            generator.arguments = ["-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=red:s=160x120:d=1", "-c:v", "mpeg4", movie2.path]
            generator.standardOutput = FileHandle.nullDevice; try generator.run(); generator.waitUntilExit()
            precondition(generator.terminationStatus == 0)
        }
        let stream = temp.appendingPathComponent("stream.ts")
        if let realEngine {
            let generator = Process(); generator.executableURL = realEngine.appendingPathComponent("ffmpeg")
            generator.arguments = ["-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=green:s=160x120:d=1", "-c:v", "mpeg4", "-f", "mpegts", stream.path]
            generator.standardOutput = FileHandle.nullDevice; try generator.run(); generator.waitUntilExit()
            precondition(generator.terminationStatus == 0)
        }
        let serverFile = temp.appendingPathComponent("server.py")
        let serverCode = """
        from http.server import HTTPServer, BaseHTTPRequestHandler
        import sys, time
        retry_visits = 0
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args): pass
            def do_GET(self):
                global retry_visits
                if self.path == '/retry-page':
                    retry_visits += 1
                    if retry_visits <= 3:
                        self.send_response(503); self.end_headers(); return
                if self.path == '/share-video-fail':
                    self.send_response(302); self.send_header('Location', '/declared-video'); self.end_headers(); return
                if self.path in ('/share', '/share-hop'):
                    self.send_response(302)
                    self.send_header('Location', '/share-hop' if self.path == '/share' else '/resolved-video?p=2')
                    self.end_headers(); return
                if self.path == '/always-fail':
                    self.send_response(503); self.end_headers(); return
                data = b'<title>Fixture</title><img src="/photo.jpg">' if self.path == '/page' else b'fixture-image'
                if self.path == '/retry-page': data = b'<title>Recovered</title><img src="/photo.jpg">'
                if self.path == '/declared-video': data = b'<title>Missing video</title><meta property="og:type" content="video.other"><img src="/photo.jpg">'
                if self.path.startswith('/resolved-video'): data = b'<title>Redirected Video</title><meta property="og:type" content="video.other"><img src="/photo.jpg">'
                if self.path == '/mixed': data = b'<title>Mixed Real</title><meta property="og:title" content="Share Card"><meta property="og:image" content="/cover.jpg"><video src="/video.mp4" controls></video><video src="/video2.mp4" controls></video><img src="/photo.jpg"><img src="/icon.jpg" width="32">'
                if self.path == '/video.mp4': data = open(sys.argv[1], 'rb').read()
                if self.path == '/video2.mp4': data = open(sys.argv[2], 'rb').read()
                if self.path == '/stream.ts': data = open(sys.argv[3], 'rb').read()
                if self.path == '/stream.m3u8': data = b'#EXTM3U\\n#EXT-X-VERSION:3\\n#EXT-X-TARGETDURATION:2\\n#EXT-X-MEDIA-SEQUENCE:0\\n#EXTINF:1.0,\\nstream.ts\\n#EXT-X-ENDLIST\\n'
                if self.path == '/photo.jpg' and not self.headers.get('Referer'):
                    self.send_response(403); self.end_headers(); return
                slow = self.path in ('/slow-known.bin', '/slow-unknown.bin')
                if slow: data = b'X' * 1048576
                self.send_response(200)
                if self.path != '/slow-unknown.bin': self.send_header('Content-Length', str(len(data)))
                if self.path == '/fake.jpg': self.send_header('Content-Type', 'text/html')
                self.end_headers()
                if slow:
                    for start in range(0, len(data), 65536):
                        self.wfile.write(data[start:start+65536]); self.wfile.flush(); time.sleep(0.025)
                else: self.wfile.write(data)
        server = HTTPServer(('127.0.0.1', 0), Handler)
        print(server.server_port, flush=True)
        server.serve_forever()
        """
        try serverCode.write(to: serverFile, atomically: true, encoding: .utf8)
        let server = Process(); server.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); server.arguments = [serverFile.path, movie.path, movie2.path, stream.path]
        let pipe = Pipe(); server.standardOutput = pipe; server.standardError = FileHandle.nullDevice
        try server.run(); defer { server.terminate(); server.waitUntilExit() }
        var port = Data()
        while true { let byte = pipe.fileHandleForReading.readData(ofLength: 1); if byte == Data([10]) || byte.isEmpty { break }; port.append(byte) }
        if let realEngine {
            let real = MediaService(engineDirectory: realEngine)
            let analysis = try await real.analyze("http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/mixed")
            precondition(analysis.resources.filter { $0.kind == .video }.count == 2)
            precondition(analysis.resources.allSatisfy { $0.kind == .video }, "real mixed page leaked images or covers to analysis result")
            precondition(analysis.title == "Mixed Real")
            let videos = analysis.resources.filter { $0.kind == .video }
            let video = videos.first { $0.downloadURL?.lastPathComponent == "video2.mp4" }!
            let saved = try await real.download([DownloadSelection(resource: video, formatID: nil)], to: temp, progress: { _ in })
            precondition(!saved.isEmpty)
            let size = try saved[0].resourceValues(forKeys: [.fileSizeKey]).fileSize!
            precondition(size > 100)
            let downloaded = try Data(contentsOf: saved[0]); let expected = try Data(contentsOf: movie2); let other = try Data(contentsOf: movie)
            precondition(downloaded == expected && downloaded != other, "selected second video downloaded wrong bytes")
            let hlsSource = URL(string: "http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/hls-page")!
            let hls = try MediaService.parseHTML("<video src='/stream.m3u8'></video>", source: hlsSource)
            let engineProgress = TransferCapture()
            let hlsFiles = try await real.download([DownloadSelection(resource: hls.resources[0], formatID: nil)], to: temp, transfer: { engineProgress.append($0) }, progress: { _ in })
            precondition(engineProgress.frames.contains { $0.scope == "当前视频/音轨" && $0.downloadedBytes > 0 }, "real yt-dlp emitted no parsed byte progress")
            let probe = Process(); probe.executableURL = realEngine.appendingPathComponent("ffprobe")
            probe.arguments = ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=codec_type", "-of", "csv=p=0", hlsFiles[0].path]
            let probePipe = Pipe(); probe.standardOutput = probePipe; try probe.run()
            let probeOutput = probePipe.fileHandleForReading.readDataToEndOfFile(); probe.waitUntilExit()
            precondition(probe.terminationStatus == 0 && String(data: probeOutput, encoding: .utf8)!.contains("video"))
            precondition(hlsFiles[0].pathExtension != "m3u8")
            print("PASS: official yt-dlp two-video mixed HTML, exact second-video bytes, HLS download + ffprobe")
        }
        let engine = temp.appendingPathComponent("yt-dlp")
        try "#!/bin/sh\nexit 1\n".write(to: engine, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
        let redirectedEngine = """
        #!/usr/bin/python3
        import json,sys
        from urllib.parse import urlparse
        url=sys.argv[-1]
        if urlparse(url).path != '/resolved-video' or urlparse(url).query != 'p=2':
            sys.stderr.write('ERROR: Unsupported URL'); sys.exit(1)
        print(json.dumps({'title':'Redirected Video', 'url':url.replace('/resolved-video?p=2','/video.mp4'), 'ext':'mp4', 'vcodec':'avc1','acodec':'aac'}))
        """
        try redirectedEngine.write(to: engine, atomically: true, encoding: .utf8)
        let redirectService = MediaService(engineDirectory: temp)
        let redirectResult = try await redirectService.analyze("http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/share")
        precondition(redirectResult.resources.map(\.kind) == [.video] && redirectResult.warnings.isEmpty, "redirected engine was not retried before image fallback")
        precondition(redirectResult.sourceURL.path == "/resolved-video" && redirectResult.sourceURL.query == "p=2")
        try "#!/bin/sh\nexit 1\n".write(to: engine, atomically: true, encoding: .utf8)
        print("PASS: platform-independent multi-hop redirect engine recovery, final path/query preserved")
        let service = MediaService(engineDirectory: temp)
        let localAddress = "127.0.0.1:\(String(data: port, encoding: .utf8)!)/page"
        let inferred = try await service.analyzeCandidates([URL(string: "https://" + localAddress)!, URL(string: "http://" + localAddress)!])
        precondition(inferred.sourceURL.scheme == "http" && inferred.resources.count == 1, "failed HTTPS did not fall back to working HTTP")
        let analysis = try await service.analyze("http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/page")
        precondition(analysis.resources.count == 1)
        precondition(analysis.warnings == ["部分资源未能解析，已展示可获取的内容。"])
        let retryEvents = RetryCapture()
        let retryURL = "http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/retry-page"
        let recovered = try await service.analyze(retryURL, onRetry: { retryEvents.append($0) })
        precondition(recovered.title == "Recovered" && retryEvents.attempts == [1, 2, 3], "full analysis did not recover on fourth round")
        let counter = temp.appendingPathComponent("analysis-attempts.txt")
        let unsupported = """
        #!/usr/bin/python3
        from pathlib import Path
        import sys
        p = Path(\(String(reflecting: counter.path)))
        p.write_text(str(int(p.read_text()) + 1) if p.exists() else '1')
        sys.stderr.write('ERROR: Unsupported URL: https://site.example/path?token=fixture-secret')
        sys.exit(1)
        """
        try unsupported.write(to: engine, atomically: true, encoding: .utf8)
        do {
            _ = try await service.analyze("http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/unsupported")
            fatalError("unsupported link accepted")
        } catch { precondition(error.localizedDescription == "暂不支持该网站，请尝试其他链接。") }
        let exhaustedAttempts = try String(contentsOf: counter, encoding: .utf8)
        precondition(exhaustedAttempts == "4")
        try FileManager.default.removeItem(at: counter)
        let videoRetries = RetryCapture()
        do {
            _ = try await service.analyze("http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/share-video-fail", onRetry: { videoRetries.append($0) })
            fatalError("redirected video failure accepted as images")
        } catch { precondition(error.localizedDescription == "解析失败，请稍后重试。") }
        precondition(videoRetries.attempts == [1, 2, 3])
        let videoFailureAttempts = try String(contentsOf: counter, encoding: .utf8)
        precondition(videoFailureAttempts == "8", "each of four rounds must try both share and final URLs")
        try FileManager.default.removeItem(at: counter)
        let cancelRetries = RetryCapture()
        let retrying = Task { try await service.analyze("http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/always-fail", onRetry: { cancelRetries.append($0) }) }
        for _ in 0..<200 {
            if !cancelRetries.attempts.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(cancelRetries.attempts == [1])
        service.cancel()
        do { _ = try await retrying.value; fatalError("cancel during retry backoff accepted") }
        catch { precondition(error is CancellationError) }
        let cancelledAttempts = try String(contentsOf: counter, encoding: .utf8)
        precondition(cancelledAttempts == "1", "cancel during backoff retried a request")
        try "#!/bin/sh\nexit 1\n".write(to: engine, atomically: true, encoding: .utf8)
        print("PASS: full analysis recovered on fourth round, unsupported exhausted exactly4 attempts, cancellation during backoff stopped further requests")
        let localPlay: [String: Any] = ["quality": 64, "durl": [["url": "http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/video2.mp4", "size": 2048, "length": 1000]]]
        let localBili = try MediaService.parseBilibiliPublic(view: ["title": "Native video", "duration": 1], play: localPlay, source: urlForTest(port))
        let nativeSaved = try await service.download([DownloadSelection(resource: localBili.resources[0], formatID: "public-64")], to: temp, progress: { _ in })
        let nativeBytes = try Data(contentsOf: nativeSaved[0])
        let nativeExpected = try Data(contentsOf: movie2)
        precondition(nativeBytes == nativeExpected, "public Bilibili direct video incorrectly routed back through failed engine")

        for known in [true, false] {
            let address = "http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/slow-\(known ? "known" : "unknown").bin"
            let link = URL(string: address)!
            let resource = MediaResource(id: "slow", kind: .image, title: "Measured download", previewURL: nil, downloadURL: link, originalURL: link, formats: [], headers: [:])
            let capture = TransferCapture()
            let measured = try await service.download([DownloadSelection(resource: resource, formatID: nil)], to: temp, transfer: { capture.append($0) }, progress: { _ in })
            let received = try Data(contentsOf: measured[0])
            precondition(received == Data(repeating: 88, count: 1048576), "progress instrumentation changed downloaded bytes")
            let frames = capture.frames
            precondition(frames.last?.downloadedBytes == 1048576)
            precondition(frames.contains { ($0.bytesPerSecond ?? 0) > 0 && $0.downloadedBytes < 1048576 }, "no in-flight measured speed")
            if known { precondition(frames.last?.totalBytes == 1048576 && frames.last?.fraction == 1) }
            else { precondition(frames.allSatisfy { $0.totalBytes == nil && $0.fraction == nil }) }
        }
        print("PASS: real HTTP known/unknown length, in-flight bytes/speed and exact saved bytes")
        let invalidEntry = MediaResource(id: "invalid-entry", kind: .video, title: "invalid", previewURL: nil, downloadURL: nil, originalURL: urlForTest(port), formats: [MediaFormat(id: "v", label: "video", approximateBytes: nil)], headers: [:], entryID: "bad' or id")
        do { _ = try await service.download([DownloadSelection(resource: invalidEntry, formatID: nil)], to: temp, progress: { _ in }); fatalError("unsafe entry id accepted") }
        catch { precondition(error.localizedDescription.contains("条目标识")) }
        let selection = DownloadSelection(resource: analysis.resources[0], formatID: nil)
        let first = try await service.download([selection], to: temp, progress: { _ in })
        let second = try await service.download([selection], to: temp, progress: { _ in })
        precondition(first[0] != second[0])
        let bytes = try Data(contentsOf: first[0]); precondition(bytes == Data("fixture-image".utf8))
        let fakeURL = URL(string: "http://127.0.0.1:\(String(data: port, encoding: .utf8)!)/fake.jpg")!
        let fake = MediaResource(id: "fake", kind: .image, title: "fake", previewURL: fakeURL, downloadURL: fakeURL, originalURL: fakeURL, formats: [], headers: [:])
        do { _ = try await service.download([DownloadSelection(resource: fake, formatID: nil)], to: temp, progress: { _ in }); fatalError("HTML saved as image") } catch {}
        // A real child process must not outlive cancellation.
        let pidFile = temp.appendingPathComponent("child.pid")
        let slow = "#!/bin/sh\n/bin/sh -c '/bin/sleep 30 & echo $! > \"$1\"; wait' sh '" + pidFile.path + "' &\nwait\n"
        try slow.write(to: engine, atomically: true, encoding: .utf8)
        let pending = Task { try await service.analyze("https://example.com/slow") }
        for _ in 0..<250 {
            if fm.fileExists(atPath: pidFile.path) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let child = Int32(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
        service.cancel()
        do { _ = try await pending.value; fatalError("cancelled analysis succeeded") } catch {}
        try await Task.sleep(nanoseconds: 1_300_000_000)
        let alive = kill(child, 0) == 0
        if alive { _ = kill(child, SIGKILL) }
        precondition(!alive, "cancel left a child process running")
    }

}

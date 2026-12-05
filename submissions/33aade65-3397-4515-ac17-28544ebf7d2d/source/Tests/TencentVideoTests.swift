import Foundation
enum TencentVideoTests {
    static func run() async throws {
        let mobile = "https://m.v.qq.com/x/m/play?vid=q326831cny0"
        let page = URL(string: "https://v.qq.com/x/page/q326831cny0.html")!
        precondition(try! MediaService.extractURL(mobile) == page)
        precondition(TencentVideo.mobilePage(URL(string: "https://m.v.qq.com/play/play.html?vid=q326831cny0")!) == page)
        for invalid in [mobile + "&vid=b4101ti8pe7", mobile + "&cid=a%2Fb",
                        "https://m.v.qq.com.evil.example/x/m/play?vid=q326831cny0",
                        "https://m.v.qq.com/search?vid=q326831cny0", "https://m.v.qq.com/x/m/play?cid=album"] {
            precondition(TencentVideo.mobilePage(URL(string: invalid)!) == nil)
        }
        let publicVideo = URL(string: "https://cdn.gtimg.com/sample.mp4")!
        let player: [String: Any] = ["url": publicVideo.absoluteString, "duration": 59.9, "width": 1280, "height": 720, "encrypted": false]
        let base: [String: Any] = ["id": "q326831cny0", "originalID": "q326831cny0", "playingID": "q326831cny0",
                                  "drm": "0", "paid": false, "canDownload": true, "duration": 60,
                                  "title": "Test video", "players": [player]]
        func result(_ change: [String: Any] = [:], source: URL = page) throws -> MediaAnalysis? {
            let data = try JSONSerialization.data(withJSONObject: base.merging(change) { _, new in new })
            return TencentVideo.analysis(from: data, source: source)
        }
        let video = try result()?.resources.first
        precondition(video?.downloadURL == publicVideo && video?.formats.first?.label.contains("720p") == true)
        for change: [String: Any] in [["id": "b4101ti8pe7"], ["originalID": "b4101ti8pe7"], ["playingID": "b4101ti8pe7"],
                                     ["drm": "1"], ["paid": true], ["canDownload": false], ["duration": 300]] {
            precondition(try! result(change) == nil)
        }
        for change: [String: Any] in [["url": "https://cdn.gtimg.com.evil.example/test.mp4"], ["url": "http://cdn.gtimg.com/test.mp4"],
                                     ["url": "https://user@cdn.gtimg.com/test.mp4"], ["url": "blob:fake"], ["encrypted": true], ["duration": 7], ["height": 0]] {
            precondition(try! result(["players": [player.merging(change) { _, new in new }]]) == nil)
        }
        precondition(try! result(source: URL(string: "https://v.qq.com.evil.example/x/page/q326831cny0.html")!) == nil)
        let service = MediaService(engineDirectory: FileManager.default.temporaryDirectory)
        do {
            _ = try await service.analyze("#小程序://腾讯视频/zxxFNmOxaL8b7Zj")
            fatalError("Mini program token unexpectedly accepted")
        } catch {
            precondition(error.localizedDescription.contains("小程序") && error.localizedDescription.contains("网页"))
        }
        precondition(try! MediaService.extractURL("#小程序://腾讯视频/zxxFNmOxaL8b7Zj " + mobile) == page)
        print("PASS Tencent share, identity, preview, DRM, media origin and mini program input")
    }
}

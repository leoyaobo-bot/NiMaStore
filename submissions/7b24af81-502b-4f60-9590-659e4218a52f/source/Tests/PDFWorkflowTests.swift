import Foundation
import ImageIO
import PDFKit

@main
struct PDFWorkflowTests {
    static func main() throws {
        if CommandLine.arguments[1] == "--check-localization" {
            let english = CommandLine.arguments[2] == "en"
            precondition(L10n.text("选择文件") == (english ? "Choose File" : "选择文件"))
            precondition(L10n.text("防止休眠") == (english ? "Keep Awake" : "防止休眠"))
            precondition(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                         == (english ? "PDF Conversion Tool" : "PDF转换工具"))
            let message = L10n.text("已将「%@」保存到「%@」。", "example.pdf", "Output")
            precondition(message == (english ? "Saved “example.pdf” to “Output”." : "已将「example.pdf」保存到「Output」。"))
            precondition(L10n.text("正在导出 %@，第 %lld / %lld 页", "example.pdf", 2, 8)
                         == (english ? "Exporting example.pdf · Page 2 of 8" : "正在导出 example.pdf，第 2 / 8 页"))
            print("Bundle localization passed: \(CommandLine.arguments[2])")
            return
        }
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        precondition(try! PDFExportOptions.pageIndexes("2,1-2", count: 2) == [0, 1])
        do {
            _ = try PDFExportOptions.pageIndexes("3", count: 2)
            fatalError("Out-of-range pages must fail")
        } catch {}
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = WordPDFEngine.local()
        try testChineseWord(engine: engine, fixtures: source.deletingLastPathComponent(), root: root)
        try testNativeInputs(root: root)
        try testNavigation(engine: engine, root: root)
        try testSplit(engine: engine, fixture: source, root: root)
        var samples = CommandLine.arguments.dropFirst(2).makeIterator()
        let samplesOutput = ProcessInfo.processInfo.environment["NIUMA_PDF_SAMPLES_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        while let path = samples.next(), let count = samples.next() {
            let file = URL(fileURLWithPath: path)
            let preview = try engine.convert(file, in: root)
            let output = try engine.export(preview, name: file.deletingPathExtension().lastPathComponent, to: root, options: PDFExportOptions())
            guard let document = PDFDocument(url: output), let expected = Int(count), document.pageCount == expected else {
                throw PDFWorkflowError("Unexpected page count for \(file.lastPathComponent)")
            }
            if let samplesOutput {
                try FileManager.default.copyItem(at: output, to: samplesOutput.appendingPathComponent(output.lastPathComponent))
            }
            print("\(file.lastPathComponent): \(document.pageCount) pages")
        }
        do {
            let file = source
            let preview = try engine.convert(file, in: root)
            precondition(PDFDocument(url: preview)?.pageCount == 2)
            var options = PDFExportOptions()
            options.range = "2"
            let output = try engine.export(preview, name: "导出", to: root, options: options)
            let result = PDFDocument(url: output)
            precondition(result?.pageCount == 1 && result?.string?.contains("Second page") == true)
            options.scanned = true
            let scanned = try engine.export(preview, name: "导出", to: root, options: options)
            precondition(scanned != output && FileManager.default.fileExists(atPath: output.path))
            let image = PDFDocument(url: scanned)
            precondition(image?.pageCount == 1 && (image?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            options.scanned = false
            options.watermark = "内部测试"
            let stamped = try engine.export(preview, name: "水印", to: root, options: options)
            let stampedText = PDFDocument(url: stamped)?.string ?? ""
            precondition(stampedText.contains("内部测试") && stampedText.contains("Second page"))
            var timestampOptions = PDFExportOptions()
            precondition(timestampOptions.resolvedWatermark(at: Date()) == "")
            timestampOptions.watermarkTimestamp = true
            let date = Date(timeIntervalSince1970: 0)
            let utc = TimeZone(secondsFromGMT: 0)!
            precondition(timestampOptions.resolvedWatermark(at: date, timeZone: utc) == "1970/01/01")
            timestampOptions.watermarkTimestampFormat = .dateAndTime
            timestampOptions.watermark = "  内部测试  "
            precondition(timestampOptions.resolvedWatermark(at: date, timeZone: utc) == "内部测试 1970/01/01 00:00:00")
            timestampOptions.watermark = ""
            timestampOptions.diagonalWatermark = false
            let timestamped = try engine.export(preview, name: "时间水印", to: root, options: timestampOptions)
            let timestampPattern = #"[0-9]{4}/[0-9]{2}/[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}"#
            let timestampedPDF = PDFDocument(url: timestamped)
            let timestamps = (0..<2).compactMap { index -> String? in
                guard let text = timestampedPDF?.page(at: index)?.string,
                      let match = text.range(of: timestampPattern, options: .regularExpression) else { return nil }
                return String(text[match])
            }
            precondition(timestamps.count == 2 && Set(timestamps).count == 1)
            if let samplePath = ProcessInfo.processInfo.environment["NIUMA_PDF_SAMPLE_OUTPUT"] {
                let sample = URL(fileURLWithPath: samplePath)
                if !FileManager.default.fileExists(atPath: sample.path) {
                    try FileManager.default.copyItem(at: stamped, to: sample)
                }
            }
        }
        print("DOCX, page range, PDF navigation, scanned PDF, watermark, and collision checks passed")
    }

    private static func testSplit(engine: WordPDFEngine, fixture: URL, root: URL) throws {
        var selection = PDFPageSelection(pageCount: 8)
        precondition(selection.allSelected && selection.pages == Set(0..<8))
        selection.toggleAll()
        precondition(!selection.allSelected && selection.pages.isEmpty)
        selection.setSelected(true, page: 3)
        precondition(!selection.allSelected && selection.pages == [3])
        selection.toggleAll()
        precondition(selection.allSelected)
        let groups = try PDFSplit.groups("2；1，2", pageCount: 2)
        precondition(groups == [[1], [0, 1]])
        for invalid in ["", "1;", "3", "2-1", "1,,2"] {
            do {
                _ = try PDFSplit.groups(invalid, pageCount: 2)
                fatalError("Accepted invalid split range: \(invalid)")
            } catch is PDFWorkflowError {}
        }
        let source = try engine.convert(fixture, in: root)
        let existing = root.appendingPathComponent("切分_1.pdf")
        let original = Data("existing".utf8)
        try original.write(to: existing)
        let outputs = try PDFSplit.export(source, groups: groups, name: "切分.pdf", numbered: true, to: root)
        precondition(outputs.map(\.lastPathComponent) == ["切分_1 (2).pdf", "切分_2.pdf"])
        let existingContents = try Data(contentsOf: existing)
        precondition(existingContents == original)
        precondition(PDFDocument(url: outputs[0])?.pageCount == 1)
        precondition(PDFDocument(url: outputs[0])?.page(at: 0)?.string?.contains("Second page") == true)
        precondition(PDFDocument(url: outputs[1])?.pageCount == 2)
        precondition(PDFDocument(url: source)?.pageCount == 2)
        let merged = try PDFSplit.export(source, groups: [[0, 1]], name: "合并", numbered: false, to: root)
        precondition(merged.map(\.lastPathComponent) == ["合并.pdf"])
        let mergedDocument = PDFDocument(url: merged[0])
        precondition(mergedDocument?.page(at: 0)?.string?.contains("First page") == true)
        precondition(mergedDocument?.page(at: 1)?.string?.contains("Second page") == true)
        var splitOptions = PDFExportOptions()
        splitOptions.watermark = "内部测试"
        let stamped = try PDFSplit.export(source, groups: [[1]], name: "切分页水印", numbered: true,
                                          to: root, options: splitOptions)
        let stampedText = PDFDocument(url: stamped[0])?.string ?? ""
        precondition(stampedText.contains("Second page") && stampedText.contains("内部测试"))
        do {
            _ = try PDFSplit.export(source, groups: [[0], [2]], name: "无效", numbered: true, to: root)
            fatalError("Accepted out-of-range split group")
        } catch is PDFWorkflowError {}
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("无效_1.pdf").path))
        print("PDF split ranges, page order, source preservation, and file name collisions passed")
    }

    private static func testChineseWord(engine: WordPDFEngine, fixtures: URL, root: URL) throws {
        let preview = try engine.convert(fixtures.appendingPathComponent("chinese.docx"), in: root)
        let output = try engine.export(preview, name: "Chinese Word", to: root, options: PDFExportOptions())
        for file in [preview, output] {
            let document = PDFDocument(url: file)
            precondition(document?.string?.contains("中文合同测试甲乙丙丁") == true, "Chinese text must remain selectable")
            guard let page = document?.page(at: 0) else { fatalError("Missing Chinese page") }
            precondition(inkPixelCount(page) > 120, "Chinese glyphs must be visible in \(file.lastPathComponent)")
        }
        print("Chinese DOCX renders visible and selectable text in preview and export")
    }

    private static func testNativeInputs(root: URL) throws {
        let engine = WordPDFEngine(component: OfflineOfficeComponent(image: nil))
        let content = "中文合同测试甲乙丙丁"
        for (name, data) in [
            ("utf8.txt", Data(content.utf8)),
            ("utf16.txt", content.data(using: .utf16)!),
            ("legacy.txt", Data([0xD6, 0xD0, 0xCE, 0xC4]))
        ] {
            let file = root.appendingPathComponent(name)
            try data.write(to: file)
            precondition(WordPDFEngine.supports(file))
            let preview = try engine.convert(file, in: root)
            let output = try engine.export(preview, name: name, to: root, options: PDFExportOptions())
            let document = PDFDocument(url: output)
            precondition(document?.string?.contains(name == "legacy.txt" ? "中文" : content) == true)
        }
        let long = root.appendingPathComponent("pages.txt")
        try (String(repeating: "普通正文，用于检查文本分页。\n", count: 180) + "末页标记").write(to: long, atomically: true, encoding: .utf8)
        let longPDF = PDFDocument(url: try engine.convert(long, in: root))
        precondition((longPDF?.pageCount ?? 0) > 1 && longPDF?.string?.contains("末页标记") == true)

        let bitmap = CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 120, height: 60))
        for (extensionName, type) in [("PNG", "public.png"), ("jpg", "public.jpeg"), ("jpeg", "public.jpeg")] {
            let file = root.appendingPathComponent("image.\(extensionName)")
            let destination = CGImageDestinationCreateWithURL(file as CFURL, type as CFString, 1, nil)!
            let rotated = extensionName == "jpg"
            CGImageDestinationAddImage(destination, bitmap.makeImage()!,
                                       [kCGImagePropertyOrientation: rotated ? 6 : 1] as CFDictionary)
            precondition(CGImageDestinationFinalize(destination))
            precondition(WordPDFEngine.supports(file))
            let preview = try engine.convert(file, in: root)
            let output = try engine.export(preview, name: extensionName, to: root, options: PDFExportOptions())
            let document = PDFDocument(url: output)
            guard let page = document?.page(at: 0) else { fatalError("Missing image page") }
            let bounds = page.bounds(for: .mediaBox)
            precondition(rotated ? bounds.height > bounds.width : bounds.width > bounds.height)
            withExtendedLifetime(document) {
                precondition(inkPixelCount(page) > 1_000, "Image must render")
            }
        }
        print("UTF-8, UTF-16, GB18030, text pagination, PNG and JPEG export with EXIF orientation passed")
    }

    private static func inkPixelCount(_ page: PDFPage) -> Int {
        let side = 384
        let bitmap = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let bounds = page.bounds(for: .mediaBox)
        bitmap.scaleBy(x: CGFloat(side) / bounds.width, y: CGFloat(side) / bounds.height)
        page.draw(with: .mediaBox, to: bitmap)
        return UnsafeBufferPointer(start: bitmap.data!.assumingMemoryBound(to: UInt8.self), count: side * side)
            .filter { $0 < 192 }.count
    }

    private static func testNavigation(engine: WordPDFEngine, root: URL) throws {
        let fixture = root.appendingPathComponent("navigation.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 200, height: 280)
        guard let context = CGContext(fixture as CFURL, mediaBox: &bounds, nil) else { fatalError("No PDF context") }
        for index in 1...3 {
            context.beginPDFPage(nil)
            context.addDestination("page-\(index)" as CFString, at: CGPoint(x: 10, y: 20))
            if index == 2 {
                context.setDestination("page-1" as CFString, for: CGRect(x: 10, y: 15, width: 25, height: 20))
                context.setDestination("page-3" as CFString, for: CGRect(x: 10, y: 50, width: 25, height: 20))
            }
            context.endPDFPage()
        }
        let bookmarks = (1...3).map { [kCGPDFOutlineTitle as String: "Page \($0)", kCGPDFOutlineDestination as String: $0] }
        CGPDFContextSetOutline(context, [kCGPDFOutlineChildren as String: bookmarks] as CFDictionary)
        context.closePDF()
        let snapshot = try WordPDFEngine(component: OfflineOfficeComponent(image: nil)).convert(fixture, in: root)
        precondition(snapshot != fixture && (try! Data(contentsOf: snapshot)) == (try! Data(contentsOf: fixture)))
        guard let original = PDFDocument(url: fixture),
              original.outlineRoot?.numberOfChildren == 3,
              original.page(at: 1)?.annotations.filter({ $0.type == "Link" }).count == 2
        else { fatalError("Navigation fixture is invalid") }
        for watermark in ["", "Watermark"] {
            var options = PDFExportOptions()
            options.range = "2-3"
            options.watermark = watermark
            let file = try engine.export(snapshot, name: "selection", to: root, options: options)
            let document = PDFDocument(url: file)
            precondition(document?.outlineRoot?.numberOfChildren == 2, "Bookmarks should survive range selection (watermark: \(watermark))")
            precondition(document?.outlineRoot?.child(at: 0)?.label == "Page 2", "Removed bookmark should be dropped")
            precondition(document?.page(at: 0)?.annotations.filter({ $0.type == "Link" }).count == 1,
                         "Link to an omitted page should be dropped (watermark: \(watermark), links: \(document?.page(at: 0)?.annotations.count ?? -1))")
            let link = document?.page(at: 0)?.annotations.first(where: { $0.type == "Link" })
            let target = (link?.action as? PDFActionGoTo)?.destination.page ?? link?.destination?.page
            let targetIndex = target.flatMap { document?.index(for: $0) }
            precondition(targetIndex == 1, "Wrong kept link (watermark: \(watermark), index: \(String(describing: targetIndex)))")
        }
    }
}

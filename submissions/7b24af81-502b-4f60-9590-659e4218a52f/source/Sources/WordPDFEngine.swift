import AppKit
import CoreText
import ImageIO
import PDFKit
import UniformTypeIdentifiers

struct PDFWorkflowError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum PDFImageQuality: String, CaseIterable, Identifiable {
    case high = "高清", standard = "标准", compact = "低"
    var id: Self { self }
    var dpi: Int {
        switch self {
        case .high: 300
        case .standard: 150
        case .compact: 96
        }
    }
    var jpegQuality: Double {
        switch self {
        case .high: 0.94
        case .standard: 0.8
        case .compact: 0.58
        }
    }
}

enum WatermarkTimestampFormat: String, CaseIterable {
    case dateOnly = "年月日"
    case dateAndTime = "年月日 时间"

    var pattern: String { self == .dateOnly ? "yyyy/MM/dd" : "yyyy/MM/dd HH:mm:ss" }
}

struct PDFExportOptions {
    var range = ""
    var scanned = false
    var quality = PDFImageQuality.high
    var comments = false
    var metadata = true
    var links = true
    var noteLinks = true
    var bookmarks = true
    var watermark = ""
    var watermarkTimestamp = false
    var watermarkTimestampFormat = WatermarkTimestampFormat.dateOnly
    var watermarkSize = 36.0
    var watermarkOpacity = 0.18
    var watermarkColor = NSColor.darkGray
    var tiledWatermark = false
    var diagonalWatermark = true

    func resolvedWatermark(at date: Date, timeZone: TimeZone = .current) -> String {
        let text = watermark.trimmingCharacters(in: .whitespacesAndNewlines)
        guard watermarkTimestamp else { return text }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = watermarkTimestampFormat.pattern
        let timestamp = formatter.string(from: date)
        return text.isEmpty ? timestamp : "\(text) \(timestamp)"
    }

    func watermarkStyle(text: String) -> PDFWatermark {
        PDFWatermark(text: text, size: watermarkSize,
                     color: watermarkColor.withAlphaComponent(watermarkOpacity),
                     tiled: tiledWatermark, diagonal: diagonalWatermark)
    }

    static func pageIndexes(_ input: String, count: Int) throws -> [Int] {
        let range = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if range.isEmpty { return Array(0..<count) }
        var pages = Set<Int>()
        for entry in range.replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "–", with: "-").split(separator: ",", omittingEmptySubsequences: false) {
            let bounds = entry.split(separator: "-", omittingEmptySubsequences: false)
                .map { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            guard (1...2).contains(bounds.count), let first = bounds.first ?? nil,
                  let last = bounds.last ?? nil, first >= 1, last <= count, first <= last else {
                throw PDFWorkflowError(L10n.text("页码范围无效。请输入 1–%lld 页内的页码，例如 1,3-5。", count))
            }
            pages.formUnion((first - 1)..<last)
        }
        return pages.sorted()
    }
}

struct WordPDFEngine: @unchecked Sendable {
    let component: OfflineOfficeComponent

    static func local() -> Self {
        Self(component: OfflineOfficeComponent(
            image: Bundle.main.url(forResource: "OfflineOffice", withExtension: "dmg"),
            legacyImage: Bundle.main.url(forResource: "LegacyOffice", withExtension: "dmg")
        ))
    }

    static let officeExtensions = ["docx", "pptx"] + OfflineOfficeComponent.legacyFormats
    static let imageExtensions = ["png", "jpg", "jpeg"]
    static let supportedExtensions = ["pdf"] + officeExtensions + ["txt"] + imageExtensions
    static var formatDescription: String { L10n.text("PDF、DOC、DOCX、PPT、PPTX、TXT、PNG、JPG、JPEG") }

    static func supports(_ source: URL) -> Bool {
        source.isFileURL && !source.hasDirectoryPath && supportedExtensions.contains(source.pathExtension.lowercased())
    }

    func convert(_ source: URL, in workspace: URL, quality: PDFImageQuality = .high) throws -> URL {
        guard Self.supports(source) else { throw PDFWorkflowError(L10n.text("支持的格式为 %@。", Self.formatDescription)) }
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: source.path),
              (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false else {
            throw PDFWorkflowError(L10n.text("文件无法读取或已被移动。"))
        }
        let job = workspace.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: job, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var keep = false
        defer { if !keep { try? fm.removeItem(at: job) } }

        let type = source.pathExtension.lowercased()
        if !Self.officeExtensions.contains(type) {
            let output = job.appendingPathComponent("preview.pdf")
            if type == "pdf" {
                try fm.copyItem(at: source.resolvingSymlinksInPath(), to: output)
                guard let pdf = PDFDocument(url: output) else { throw PDFWorkflowError(L10n.text("无法读取这个 PDF。")) }
                guard !pdf.isLocked else { throw PDFWorkflowError(L10n.text("这个 PDF 需要打开密码。请先解锁文件，再重新导入。")) }
                guard pdf.pageCount > 0 else { throw PDFWorkflowError(L10n.text("这个 PDF 没有可导出的页面。")) }
            } else if type == "txt" {
                try renderText(source, to: output)
            } else {
                try renderImage(source, to: output, quality: quality)
            }
            keep = true
            return output
        }

        let output = job.appendingPathComponent("preview.pdf")
        try component.convert(source, format: type, to: output, workspace: job)
        guard let pdf = PDFDocument(url: output), pdf.pageCount > 0 else {
            throw PDFWorkflowError(L10n.text("转换组件未生成可读取的 PDF。"))
        }
        keep = true
        return output
    }

    private func renderText(_ source: URL, to output: URL) throws {
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        let legacyChinese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let decoded: String?
        if data.starts(with: [0xFF, 0xFE, 0, 0]) || data.starts(with: [0, 0, 0xFE, 0xFF]) {
            decoded = String(data: data, encoding: .utf32)
        } else if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            decoded = String(data: data, encoding: .utf16)
        } else {
            decoded = String(data: data, encoding: .utf8) ?? String(data: data, encoding: legacyChinese)
        }
        guard var text = decoded, !text.contains("\0") else {
            throw PDFWorkflowError(L10n.text("无法识别 TXT 编码。请将文件保存为 UTF-8、带字节顺序标记的 UTF-16 或 GB18030 后重试。"))
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.black
        ]
        let content = NSAttributedString(string: text, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(content)
        var bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
        let path = CGPath(rect: bounds.insetBy(dx: 48, dy: 48), transform: nil)
        guard let context = CGContext(output as CFURL, mediaBox: &bounds, nil) else {
            throw PDFWorkflowError(L10n.text("无法创建 TXT 预览。"))
        }
        defer { context.closePDF() }
        var offset = 0
        repeat {
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), path, nil)
            let length = CTFrameGetVisibleStringRange(frame).length
            guard length > 0 || content.length == 0 else { throw PDFWorkflowError(L10n.text("TXT 排版失败。")) }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            context.endPDFPage()
            offset += length
        } while offset < content.length
    }

    private func renderImage(_ source: URL, to output: URL, quality: PDFImageQuality) throws {
        let readOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(842.0 * Double(quality.dpi) / 72.0)
        ] as CFDictionary
        guard let input = CGImageSourceCreateWithURL(source as CFURL, readOptions),
              let image = CGImageSourceCreateThumbnailAtIndex(input, 0, thumbnailOptions) else {
            throw PDFWorkflowError(L10n.text("图片无法读取，请确认文件完整且格式正确。"))
        }
        let landscape = image.width > image.height
        var bounds = CGRect(x: 0, y: 0, width: landscape ? 842 : 595, height: landscape ? 595 : 842)
        let available = bounds.insetBy(dx: 24, dy: 24)
        let scale = min(available.width / CGFloat(image.width), available.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let rect = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                          width: size.width, height: size.height)
        guard let context = CGContext(output as CFURL, mediaBox: &bounds, nil) else {
            throw PDFWorkflowError(L10n.text("无法创建图片预览。"))
        }
        context.beginPDFPage(nil)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: rect)
        context.endPDFPage()
        context.closePDF()
    }

    func export(_ input: URL, name: String, to destination: URL, options: PDFExportOptions,
                pageProgress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> URL {
        var options = options
        options.watermark = options.resolvedWatermark(at: Date())
        guard let source = PDFDocument(url: input), source.pageCount > 0 else {
            throw PDFWorkflowError(L10n.text("预览文件已失效，请重新导入。"))
        }
        let pages = try PDFExportOptions.pageIndexes(options.range, count: source.pageCount)
        let base = try Self.exportBaseName(name)
        let fm = FileManager.default
        let stage = destination.appendingPathComponent(".niuma-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let output = stage.appendingPathComponent("document.pdf")

        let result: PDFDocument
        if options.scanned || !options.watermark.isEmpty {
            result = try redraw(source, pages: pages, to: stage.appendingPathComponent("rendered.pdf"),
                                options: options, pageProgress: pageProgress)
        } else {
            result = source
            if pages.count != source.pageCount { selectPages(pages, in: source, keepBookmarks: options.bookmarks) }
        }
        if !options.scanned {
            for index in 0..<result.pageCount {
                guard let page = result.page(at: index) else { continue }
                for annotation in page.annotations where annotation.type == "Link" {
                    let internalLink = annotation.destination != nil || annotation.action is PDFActionGoTo
                    if (internalLink && !options.noteLinks) || (!internalLink && !options.links) {
                        page.removeAnnotation(annotation)
                    }
                }
            }
        }
        if !options.bookmarks || options.scanned { result.outlineRoot = nil }
        result.documentAttributes = options.metadata ? source.documentAttributes : [:]
        guard result.write(to: output) else { throw PDFWorkflowError(L10n.text("无法写入 PDF。")) }
        return try Self.movePDF(output, base: base, to: destination)
    }

    static func exportBaseName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.lowercased().hasSuffix(".pdf")
            ? String(trimmed.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        guard !base.isEmpty, base != ".", base != "..",
              !base.contains("/"), !base.contains(":"), !base.contains("\0") else {
            throw PDFWorkflowError(L10n.text("请输入有效的输出文件名。"))
        }
        return base
    }

    static func movePDF(_ output: URL, base: String, to destination: URL) throws -> URL {
        let fm = FileManager.default
        for index in 1...10_000 {
            let suffix = index == 1 ? "" : " (\(index))"
            let target = destination.appendingPathComponent(base + suffix + ".pdf")
            if fm.fileExists(atPath: target.path) { continue }
            do {
                try fm.moveItem(at: output, to: target)
                return target
            } catch {
                if (error as NSError).code == NSFileWriteFileExistsError { continue }
                throw error
            }
        }
        throw PDFWorkflowError(L10n.text("同名文件过多，请修改输出文件名。"))
    }

    private func selectPages(_ indexes: [Int], in source: PDFDocument, keepBookmarks: Bool) {
        let retained = Set(indexes)
        func destination(_ original: PDFDestination) -> PDFDestination? {
            guard let page = original.page, retained.contains(source.index(for: page)) else { return nil }
            return original
        }
        for index in indexes {
            guard let page = source.page(at: index) else { continue }
            for annotation in page.annotations where annotation.type == "Link" {
                if let target = (annotation.action as? PDFActionGoTo)?.destination ?? annotation.destination,
                   destination(target) == nil {
                    page.removeAnnotation(annotation)
                }
            }
        }
        if keepBookmarks, let outline = source.outlineRoot {
            pruneOutline(outline, destination: destination)
        }
        for index in (0..<source.pageCount).reversed() where !retained.contains(index) {
            source.removePage(at: index)
        }
    }

    private func pruneOutline(_ node: PDFOutline, destination: (PDFDestination) -> PDFDestination?) {
        for index in (0..<node.numberOfChildren).reversed() {
            guard let child = node.child(at: index) else { continue }
            pruneOutline(child, destination: destination)
            if let target = child.destination ?? (child.action as? PDFActionGoTo)?.destination,
               destination(target) == nil {
                if let first = child.child(at: 0) {
                    child.action = first.action
                    if let target = first.destination { child.destination = target }
                } else {
                    child.removeFromParent()
                }
            }
        }
    }

    private func renderedOutline(_ source: PDFDocument, pages: [Int],
                                 transforms: [Int: CGAffineTransform]) -> CFDictionary? {
        let childrenKey = kCGPDFOutlineChildren as String
        let destinationKey = kCGPDFOutlineDestination as String
        let rectKey = kCGPDFOutlineDestinationRect as String
        guard let reference = source.documentRef,
              let outline = reference.outline as? [String: Any],
              let entries = outline[childrenKey] as? [[String: Any]] else { return nil }
        let pageNumbers = Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($0.element, $0.offset + 1) })
        func remap(_ nodes: [[String: Any]]) -> [[String: Any]] {
            nodes.flatMap { node -> [[String: Any]] in
                var updated = node
                let children = remap(node[childrenKey] as? [[String: Any]] ?? [])
                updated[childrenKey] = children.isEmpty ? nil : children
                if let number = node[destinationKey] as? Int {
                    let oldIndex = number - 1
                    guard let replacement = pageNumbers[oldIndex] else { return children }
                    updated[destinationKey] = replacement
                    if let rawRect = node[rectKey] as? NSDictionary,
                       let rect = CGRect(dictionaryRepresentation: rawRect),
                       let transform = transforms[oldIndex] {
                        updated[rectKey] = rect.applying(transform).dictionaryRepresentation
                    }
                }
                return [updated]
            }
        }
        let remaining = remap(entries)
        return remaining.isEmpty ? nil : [childrenKey: remaining] as CFDictionary
    }

    private func redraw(_ source: PDFDocument, pages: [Int], to output: URL, options: PDFExportOptions,
                        pageProgress: (Int, Int) -> Void) throws -> PDFDocument {
        guard let context = CGContext(output as CFURL, mediaBox: nil, nil) else {
            throw PDFWorkflowError(L10n.text("无法创建 PDF 渲染上下文。"))
        }
        var annotations: [[PDFAnnotation]] = []
        var transforms: [Int: CGAffineTransform] = [:]
        var links: [Int: [(name: String, bounds: CGRect)]] = [:]
        var destinations: [Int: [(name: String, point: CGPoint)]] = [:]
        if !options.scanned && options.noteLinks {
            let retained = Set(pages)
            for index in pages {
                for annotation in source.page(at: index)?.annotations ?? [] where annotation.type == "Link" {
                    let target = (annotation.action as? PDFActionGoTo)?.destination ?? annotation.destination
                    guard let target, let page = target.page else { continue }
                    let targetIndex = source.index(for: page)
                    guard retained.contains(targetIndex) else { continue }
                    let name = "niuma-\(index)-\(links[index]?.count ?? 0)"
                    links[index, default: []].append((name, annotation.bounds))
                    destinations[targetIndex, default: []].append((name, target.point))
                }
            }
        }
        do {
            for (offset, index) in pages.enumerated() {
                try autoreleasepool {
                    guard let page = source.page(at: index)?.pageRef else {
                        throw PDFWorkflowError(L10n.text("无法读取第 %lld 页。", index + 1))
                    }
                    let box = page.getBoxRect(.cropBox)
                    let rotated = abs(page.rotationAngle) % 180 == 90
                    let bounds = CGRect(origin: .zero, size: rotated ? CGSize(width: box.height, height: box.width) : box.size)
                    let transform = page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true)
                    if !options.scanned {
                        transforms[index] = transform
                        annotations.append(source.page(at: index)?.annotations.compactMap { annotation in
                            if annotation.type == "Link" &&
                                (annotation.action is PDFActionGoTo || annotation.destination != nil) { return nil }
                            guard let copy = annotation.copy() as? PDFAnnotation else { return nil }
                            copy.bounds = annotation.bounds.applying(transform)
                            return copy
                        } ?? [])
                    }
                    var pageBox = bounds
                    let media = NSData(bytes: &pageBox, length: MemoryLayout<CGRect>.size)
                    context.beginPDFPage([kCGPDFContextMediaBox: media] as CFDictionary)
                    if options.scanned {
                        let image = try rasterize(page, bounds: bounds, options: options)
                        context.draw(image, in: bounds)
                    } else {
                        draw(page, in: context, bounds: bounds, options: options)
                        for target in destinations[index] ?? [] {
                            context.addDestination(target.name as CFString, at: target.point.applying(transform))
                        }
                        for link in links[index] ?? [] {
                            context.setDestination(link.name as CFString, for: link.bounds.applying(transform))
                        }
                    }
                    context.endPDFPage()
                }
                pageProgress(offset + 1, pages.count)
            }
            if options.bookmarks && !options.scanned,
               let outline = renderedOutline(source, pages: pages, transforms: transforms) {
                CGPDFContextSetOutline(context, outline)
            }
            context.closePDF()
        } catch {
            context.closePDF()
            throw error
        }
        guard let pdf = PDFDocument(url: output) else { throw PDFWorkflowError(L10n.text("渲染结果无法读取。")) }
        if !options.scanned {
            for (index, items) in annotations.enumerated() {
                for item in items {
                    pdf.page(at: index)?.addAnnotation(item)
                }
            }
        }
        return pdf
    }

    private func rasterize(_ page: CGPDFPage, bounds: CGRect, options: PDFExportOptions) throws -> CGImage {
        let scale = min(Double(options.quality.dpi) / 72, 4096 / max(bounds.width, bounds.height))
        guard scale.isFinite, scale > 0,
              let context = CGContext(data: nil, width: max(1, Int(ceil(bounds.width * scale))),
                                      height: max(1, Int(ceil(bounds.height * scale))), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PDFWorkflowError(L10n.text("页面过大或页面尺寸无效。"))
        }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(bounds)
        draw(page, in: context, bounds: bounds, options: options)
        guard let image = context.makeImage() else { throw PDFWorkflowError(L10n.text("无法生成页面图片。")) }
        let bytes = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PDFWorkflowError(L10n.text("无法编码页面图片。"))
        }
        CGImageDestinationAddImage(encoder, image, [kCGImageDestinationLossyCompressionQuality: options.quality.jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(encoder),
              let source = CGDataProvider(data: bytes),
              let jpeg = CGImage(jpegDataProviderSource: source, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw PDFWorkflowError(L10n.text("无法编码页面图片。"))
        }
        return jpeg
    }

    private func draw(_ page: CGPDFPage, in context: CGContext, bounds: CGRect, options: PDFExportOptions) {
        context.saveGState()
        context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        context.restoreGState()
        options.watermarkStyle(text: options.watermark).draw(in: context, bounds: bounds)
    }
}

struct PDFWatermark: Equatable {
    let text: String
    let size: CGFloat
    let color: NSColor
    let tiled: Bool
    let diagonal: Bool

    func draw(in context: CGContext, bounds: CGRect) {
        guard !text.isEmpty else { return }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .medium),
            .foregroundColor: color
        ]))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let rows: [CGFloat] = tiled ? [0.23, 0.5, 0.77] : [0.5]
        for row in rows {
            context.saveGState()
            context.translateBy(x: bounds.midX, y: bounds.minY + bounds.height * row)
            if diagonal { context.rotate(by: .pi / 6) }
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: -width / 2, y: 0)
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
}

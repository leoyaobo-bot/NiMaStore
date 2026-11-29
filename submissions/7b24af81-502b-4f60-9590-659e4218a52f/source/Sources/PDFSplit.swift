import Foundation
import PDFKit

struct PDFPageSelection {
    let pageCount: Int
    private(set) var pages: Set<Int>

    init(pageCount: Int) {
        self.pageCount = pageCount
        pages = Set(0..<pageCount)
    }

    var allSelected: Bool { pages.count == pageCount }

    mutating func toggleAll() {
        pages = allSelected ? [] : Set(0..<pageCount)
    }

    mutating func setSelected(_ selected: Bool, page: Int) {
        guard (0..<pageCount).contains(page) else { return }
        if selected { pages.insert(page) } else { pages.remove(page) }
    }
}

enum PDFSplit {
    static func groups(_ input: String, pageCount: Int) throws -> [[Int]] {
        let normalized = input.replacingOccurrences(of: "；", with: ";")
            .replacingOccurrences(of: "、", with: ",")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "－", with: "-")
        return try normalized.components(separatedBy: ";").map { part in
            guard !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PDFWorkflowError(L10n.text("请输入页码范围，例如 1-3；5,7-8。"))
            }
            return try PDFExportOptions.pageIndexes(part, count: pageCount)
        }
    }

    static func pageLabel(_ pages: [Int]) -> String {
        var runs: [ClosedRange<Int>] = []
        for index in pages {
            let page = index + 1
            if let last = runs.last, last.upperBound + 1 == page {
                runs[runs.count - 1] = last.lowerBound...page
            } else {
                runs.append(page...page)
            }
        }
        return runs.map { $0.lowerBound == $0.upperBound
            ? String($0.lowerBound) : "\($0.lowerBound)-\($0.upperBound)"
        }.joined(separator: ",")
    }

    static func outputName(_ base: String, index: Int, numbered: Bool) -> String {
        numbered ? "\(base)_\(index + 1)" : base
    }

    static func export(_ source: URL, groups: [[Int]], name: String, numbered: Bool, to destination: URL,
                       options: PDFExportOptions = PDFExportOptions(),
                       progress: @Sendable (Int) -> Void = { _ in }) throws -> [URL] {
        let base = try WordPDFEngine.exportBaseName(name)
        guard let pdf = PDFDocument(url: source), !pdf.isLocked, pdf.pageCount > 0,
              !groups.isEmpty, numbered || groups.count == 1,
              groups.allSatisfy({ !$0.isEmpty && $0.allSatisfy { (0..<pdf.pageCount).contains($0) } }) else {
            throw PDFWorkflowError(L10n.text("PDF 或切分范围无效。"))
        }
        let fm = FileManager.default
        let stage = destination.appendingPathComponent(".niuma-split-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let engine = WordPDFEngine.local()
        let prepared = try groups.enumerated().map { index, pages in
            var settings = options
            settings.range = pageLabel(Array(Set(pages)).sorted())
            let output = try engine.export(source, name: "part-\(index)", to: stage, options: settings)
            progress(index + 1)
            return output
        }
        var outputs: [URL] = []
        do {
            for (index, output) in prepared.enumerated() {
                outputs.append(try WordPDFEngine.movePDF(output, base: outputName(base, index: index, numbered: numbered),
                                                       to: destination))
            }
        } catch {
            let remaining = outputs.filter { url in
                do { try fm.removeItem(at: url); return false }
                catch { return fm.fileExists(atPath: url.path) }
            }
            if !remaining.isEmpty {
                throw PDFWorkflowError(L10n.text("导出未全部完成。以下文件已写入：%@", remaining.map(\.lastPathComponent).joined(separator: ", ")))
            }
            throw error
        }
        return outputs
    }
}

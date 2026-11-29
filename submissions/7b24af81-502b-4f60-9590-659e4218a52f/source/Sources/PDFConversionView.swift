import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

private typealias ViewState<Value> = SwiftUI.State<Value>

private struct ConversionFile: Identifiable {
    let id = UUID()
    let source: URL
    var name: String
    var selection = PDFPageSelection(pageCount: 0)
    var preview: URL?
    var pageCount: Int?
    var outputs: [URL] = []
    var error: String?
}

@MainActor
final class PDFConversionModel: ObservableObject {
    @Published fileprivate var files: [ConversionFile] = []
    @Published var selectedID: UUID?
    @Published var options = PDFExportOptions()
    @Published var outputDirectory: URL?
    @Published var useSourceFolder = true
    @Published var alertMessage: String?
    @Published var exportedPDFs: [URL] = []
    @Published private(set) var status = ""
    @Published private(set) var importing = false
    @Published private(set) var exporting = false
    @Published private(set) var finished = 0
    @Published private(set) var total = 0
    @Published private(set) var pageProgress = 0.0
    @Published private(set) var showResults = false
    private var pending: [UUID] = []
    private var retryAfterImport: Set<UUID>?
    private var activeExportID: UUID?
    private let workspace = FileManager.default.temporaryDirectory
        .appendingPathComponent("NiuMa-PDF-\(UUID().uuidString)", isDirectory: true)

    deinit { try? FileManager.default.removeItem(at: workspace) }

    func cleanUp() { try? FileManager.default.removeItem(at: workspace) }

    var selectedIndex: Int? { files.firstIndex { $0.id == selectedID } }

    var canEditPreview: Bool {
        guard let selectedIndex else { return false }
        return !exporting && files[selectedIndex].preview != nil
    }

    @discardableResult
    func add(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, !importing, !exporting else { return false }
        guard urls.count == 1, let source = urls.first else {
            alertMessage = L10n.text("一次只能导入一个文件，请单独拖入。")
            return false
        }
        let canonical = source.standardizedFileURL
        guard WordPDFEngine.supports(canonical) else {
            alertMessage = L10n.text("支持的格式为 %@。", WordPDFEngine.formatDescription)
            return false
        }
        guard FileManager.default.isReadableFile(atPath: canonical.path),
              (try? canonical.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false else {
            alertMessage = L10n.text("文件无法读取或已被移动。")
            return false
        }

        removeFile()
        let file = ConversionFile(source: canonical, name: canonical.deletingPathExtension().lastPathComponent)
        files = [file]
        selectedID = file.id
        pending.append(file.id)
        processQueue()
        return true
    }

    func removeFile() {
        guard !importing, !exporting, let file = files.first else { return }
        if let preview = file.preview { removeJob(for: preview) }
        files.removeAll()
        selectedID = nil
        showResults = false
        exportedPDFs = []
    }

    func chooseFile() {
        guard files.isEmpty, !importing, !exporting else { return }
        let panel = NSOpenPanel()
        panel.message = L10n.text("支持 %@", WordPDFEngine.formatDescription)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = WordPDFEngine.supportedExtensions.compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func chooseOutput() {
        let panel = NSOpenPanel()
        panel.message = L10n.text("选择 PDF 输出文件夹")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = outputDirectory
        if panel.runModal() == .OK {
            outputDirectory = panel.url
            useSourceFolder = false
        }
    }

    func retryImports() {
        guard !importing, !exporting else { return }
        for index in files.indices where files[index].preview == nil && WordPDFEngine.supports(files[index].source) {
            files[index].pageCount = nil
            files[index].error = nil
            pending.append(files[index].id)
        }
        processQueue()
    }

    private func removeJob(for preview: URL) {
        let job = preview.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: job)
    }

    private func processQueue() {
        guard !importing, !exporting, !pending.isEmpty else { return }
        importing = true
        let engine = WordPDFEngine.local()
        let workspace = workspace
        Task {
            while !pending.isEmpty {
                let id = pending.removeFirst()
                guard let item = files.first(where: { $0.id == id }) else { continue }
                let result = await Task.detached(priority: .userInitiated) {
                    Result { () -> (URL, Int) in
                        let url = try engine.convert(item.source, in: workspace)
                        return (url, PDFDocument(url: url)?.pageCount ?? 0)
                    }
                }.value
                guard let index = files.firstIndex(where: { $0.id == id }) else { continue }
                switch result {
                case .success(let (url, count)):
                    files[index].preview = url
                    files[index].pageCount = count
                    files[index].selection = PDFPageSelection(pageCount: count)
                case .failure(let error):
                    files[index].error = error.localizedDescription
                }
            }
            importing = false
            if let retry = retryAfterImport {
                retryAfterImport = nil
                export(only: retry)
            }
        }
    }

    var canExport: Bool {
        !importing && !exporting && files.contains { $0.preview != nil && !$0.selection.pages.isEmpty } && (useSourceFolder || outputDirectory != nil)
    }

    var canRetryFailed: Bool {
        !importing && !exporting && (useSourceFolder || outputDirectory != nil)
            && files.contains { $0.error != nil && WordPDFEngine.supports($0.source) && ($0.preview == nil || !$0.selection.pages.isEmpty) }
    }

    func retryFailed() {
        guard canRetryFailed else { return }
        let failed = files.filter { $0.error != nil && WordPDFEngine.supports($0.source) }
        let ids = Set(failed.map(\.id))
        if failed.contains(where: { $0.preview == nil }) {
            retryAfterImport = ids
            retryImports()
        } else {
            export(only: ids)
        }
    }

    func export(only ids: Set<UUID>? = nil) {
        guard canExport else { return }
        let items = files.filter { $0.preview != nil && !$0.selection.pages.isEmpty && (ids?.contains($0.id) ?? true) }
        guard !items.isEmpty else { return }
        let engine = WordPDFEngine.local()
        let globalOptions = options
        let destination = useSourceFolder ? nil : outputDirectory
        let workspace = workspace
        finished = 0
        total = items.count
        exporting = true
        showResults = false
        exportedPDFs = []
        for item in items {
            if let index = files.firstIndex(where: { $0.id == item.id }) {
                files[index].error = nil
                files[index].outputs = []
            }
        }
        Task { [self] in
            var completedPDFs: [URL] = []
            for item in items {
                activeExportID = item.id
                pageProgress = 0
                status = L10n.text("正在导出 %@", item.source.lastPathComponent)
                var settings = globalOptions
                settings.range = item.selection.allSelected ? "" : PDFSplit.pageLabel(item.selection.pages.sorted())
                let type = item.source.pathExtension.lowercased()
                let exportOptions = settings
                let progress: @Sendable (Int, Int) -> Void = { [weak self] page, pageCount in
                    Task { @MainActor in
                        guard let self, self.activeExportID == item.id else { return }
                        self.pageProgress = min(0.95, Double(page) / Double(pageCount))
                        self.status = L10n.text("正在导出 %@，第 %lld / %lld 页", item.source.lastPathComponent, page, pageCount)
                    }
                }
                let result = await Task.detached(priority: .userInitiated) {
                    Result { () -> [URL] in
                        guard let preview = item.preview else { throw PDFWorkflowError(L10n.text("没有可导出的预览。")) }
                        let needsRender = WordPDFEngine.imageExtensions.contains(type)
                            && !exportOptions.scanned && exportOptions.quality != .high
                        let source = needsRender
                            ? try engine.convert(item.source, in: workspace, quality: exportOptions.quality)
                            : preview
                        defer {
                            if needsRender {
                                try? FileManager.default.removeItem(at: source.deletingLastPathComponent())
                            }
                        }
                        let target = destination ?? item.source.deletingLastPathComponent()
                        return [try engine.export(source, name: item.name, to: target,
                                                  options: exportOptions, pageProgress: progress)]
                    }
                }.value
                if let index = files.firstIndex(where: { $0.id == item.id }) {
                    switch result {
                    case .success(let urls):
                        files[index].outputs = urls
                        completedPDFs += urls
                    case .failure(let error): files[index].error = error.localizedDescription
                    }
                }
                activeExportID = nil
                pageProgress = 0
                finished += 1
            }
            exporting = false
            status = ""
            showResults = true
            exportedPDFs = completedPDFs
            processQueue()
        }
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func openExports(_ urls: [URL]) {
        let failures = urls.filter { !NSWorkspace.shared.open($0) }
        if !failures.isEmpty { alertMessage = L10n.text("有 %lld 个导出的 PDF 无法打开。", failures.count) }
    }

    func openExportFolder(_ url: URL) {
        if !NSWorkspace.shared.open(url.deletingLastPathComponent()) {
            alertMessage = L10n.text("无法打开导出文件夹。")
        }
    }
}

struct PDFConversionView: View {
    @ObservedObject var model: PDFConversionModel
    @ViewState private var dropTarget = false
    @ViewState private var watermarkExpanded = true

    private var selectedIndex: Int? { model.selectedIndex }
    private var isBusy: Bool { model.importing || model.exporting }
    private var showsDropTarget: Bool { dropTarget && !isBusy }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                workspace
                    .contentShape(Rectangle())
                    .dropDestination(for: URL.self, action: importDroppedFiles) { dropTarget = $0 }
                    .overlay {
                        if showsDropTarget && !model.files.isEmpty {
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .padding(3)
                                .allowsHitTesting(false)
                        }
                    }
                Divider()
                optionsPanel.frame(width: 315)
            }
            Divider()
            footer
        }
        .frame(minWidth: 870, minHeight: 600)
        .alert(L10n.text("操作提示"), isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button(L10n.text("好"), role: .cancel) {}
        } message: {
            Text(model.alertMessage ?? "")
        }
        .alert(L10n.text("导出完成"), isPresented: Binding(
            get: { !model.exportedPDFs.isEmpty },
            set: { if !$0 { model.exportedPDFs = [] } }
        ), presenting: model.exportedPDFs) { files in
            Button(files.count == 1 ? L10n.text("打开文件") : L10n.text("打开全部文件")) { model.openExports(files) }
                .keyboardShortcut(.defaultAction)
            Button(L10n.text("打开文件夹")) {
                if let first = files.first { model.openExportFolder(first) }
            }
            Button(L10n.text("关闭"), role: .cancel) {}
        } message: { files in
            if let first = files.first {
                let folder = first.deletingLastPathComponent().lastPathComponent
                Text(files.count == 1 ? L10n.text("已将「%@」保存到「%@」。", first.lastPathComponent, folder)
                     : L10n.text("已将 %lld 个 PDF 保存到「%@」。", files.count, folder))
            }
        }
    }

    private func importDroppedFiles(_ urls: [URL], at _: CGPoint) -> Bool {
        guard urls.allSatisfy(\.isFileURL) else { return false }
        return model.add(urls)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.badge.plus")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 56, height: 56)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(L10n.text("选择或拖入一个文件"))
                    .font(.title2.weight(.semibold))
                Text(L10n.text("支持 %@", WordPDFEngine.formatDescription))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(L10n.text("选择文件"), action: model.chooseFile)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 6))
                .controlSize(.large)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color(nsColor: .windowBackgroundColor)
                .overlay(showsDropTarget ? Color.accentColor.opacity(0.08) : Color.clear)
        }
        .contentShape(Rectangle())
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(showsDropTarget ? Color.accentColor : Color.secondary.opacity(0.35),
                              style: StrokeStyle(lineWidth: 1, dash: [6, 6]))
                .padding(26)
                .allowsHitTesting(false)
        }
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            if let file = model.files.first {
                fileRow(file)
                Divider()
                previewPane
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func fileRow(_ file: ConversionFile) -> some View {
        HStack(spacing: 9) {
            let isImage = WordPDFEngine.imageExtensions.contains(file.source.pathExtension.lowercased())
            Image(systemName: isImage ? "photo" : "doc.text")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(file.source.lastPathComponent)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(file.source.lastPathComponent)
            Spacer()
            Group {
                if file.error != nil {
                    Label(L10n.text("失败"), systemImage: "exclamationmark.circle").foregroundStyle(Color(nsColor: .systemRed))
                } else if !file.outputs.isEmpty {
                    Label(L10n.text("已导出"), systemImage: "checkmark.circle").foregroundStyle(Color(nsColor: .systemGreen))
                } else if let pages = file.pageCount {
                    Text(L10n.text("%lld 页", pages)).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text(L10n.text("解析中")).foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .fixedSize()
            Button(action: model.removeFile) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(isBusy ? Color(nsColor: .disabledControlTextColor) : Color(nsColor: .systemRed))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("移除文件"))
            .help(L10n.text("从转换列表移除"))
            .disabled(isBusy)
        }
        .font(.callout)
        .padding(.horizontal, 15)
        .padding(.vertical, 8)
    }

    private var previewPane: some View {
        VStack(spacing: 0) {
            if let index = selectedIndex {
                let file = model.files[index]
                if let preview = file.preview {
                    DocumentPreview(url: preview, selection: $model.files[index].selection,
                                    exporting: model.exporting, options: model.options).id(file.id)
                    if let error = file.error { fileError(error) }
                    if let output = file.outputs.first {
                        HStack {
                            Text(file.outputs.count == 1 ? output.lastPathComponent : L10n.text("已导出 %lld 个 PDF", file.outputs.count))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(output.path)
                            Spacer()
                            Button(L10n.text("在 Finder 中显示")) { model.reveal(output) }.fixedSize()
                        }
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                } else if let error = file.error {
                    Spacer()
                    fileError(error)
                    if WordPDFEngine.supports(file.source) {
                        Button(L10n.text("重试解析")) { model.retryImports() }.disabled(model.importing || model.exporting)
                    }
                    Spacer()
                } else {
                    Spacer()
                    ProgressView(L10n.text("正在准备预览"))
                    Spacer()
                }
            } else {
                Spacer()
                Text(L10n.text("选中文件以预览")).foregroundStyle(.secondary)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func fileError(_ error: String) -> some View {
        Label {
            Text(error)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(Color(nsColor: .systemRed))
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .systemRed).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var optionsPanel: some View {
        ScrollView {
            previewOptions
                .padding(16)
                .textFieldStyle(.roundedBorder)
                .disabled(!model.canEditPreview)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var previewOptions: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("当前文件")).font(.headline).accessibilityAddTraits(.isHeader)
                LabeledContent(L10n.text("输出名称")) {
                    if let index = selectedIndex {
                        TextField(L10n.text("文件名"), text: $model.files[index].name).labelsHidden()
                    } else {
                        TextField(L10n.text("文件名"), text: .constant("")).labelsHidden()
                    }
                }

            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text(L10n.text("导出设置")).font(.headline).accessibilityAddTraits(.isHeader)
                Picker(L10n.text("输出类型"), selection: $model.options.scanned) {
                    Text(L10n.text("普通 PDF")).tag(false)
                    Text(L10n.text("扫描型 PDF")).tag(true)
                }
                Picker(L10n.text("图片质量"), selection: $model.options.quality) {
                    ForEach(PDFImageQuality.allCases) { quality in Text(L10n.text(quality.rawValue)).tag(quality) }
                }
                Toggle(L10n.text("保留文档信息"), isOn: $model.options.metadata)
                Group {
                    Toggle(L10n.text("保留超链接"), isOn: $model.options.links)
                    Toggle(L10n.text("保留文档内跳转链接"), isOn: $model.options.noteLinks)
                    Toggle(L10n.text("保留导出引擎生成的书签"), isOn: $model.options.bookmarks)
                }.disabled(model.options.scanned)
            }
            Divider()
            watermarkSection
        }
    }

    private var watermarkSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                watermarkExpanded.toggle()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: watermarkExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 11)
                        .accessibilityHidden(true)
                    Text(L10n.text("文字水印"))
                        .font(.headline)
                        .foregroundStyle(model.canEditPreview ? Color.primary : Color(nsColor: .disabledControlTextColor))
                    Spacer()
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(watermarkExpanded ? L10n.text("已展开") : L10n.text("已收起"))

            if watermarkExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(L10n.text("输入水印文字"), text: $model.options.watermark)
                    Toggle(L10n.text("添加时间戳"), isOn: $model.options.watermarkTimestamp)
                    if model.options.watermarkTimestamp {
                        Picker(L10n.text("时间格式"), selection: $model.options.watermarkTimestampFormat) {
                            ForEach(WatermarkTimestampFormat.allCases, id: \.self) { format in
                                Text(L10n.text(format.rawValue)).tag(format)
                            }
                        }
                    }
                    HStack {
                        ColorPicker(L10n.text("颜色"), selection: Binding(
                            get: { Color(nsColor: model.options.watermarkColor) },
                            set: { model.options.watermarkColor = NSColor($0) }
                        ), supportsOpacity: false)
                        Stepper("\(Int(model.options.watermarkSize)) pt", value: $model.options.watermarkSize, in: 8...96, step: 2)
                    }
                    HStack {
                        Text(L10n.text("透明度"))
                        Slider(value: $model.options.watermarkOpacity, in: 0.05...1)
                        Text("\(Int(model.options.watermarkOpacity * 100))%").monospacedDigit()
                    }
                    Toggle(L10n.text("倾斜"), isOn: $model.options.diagonalWatermark)
                    Toggle(L10n.text("多行"), isOn: $model.options.tiledWatermark)
                }.padding(.top, 8)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.exporting {
                ProgressView(value: Double(model.finished) + model.pageProgress, total: Double(max(1, model.total))) {
                    Text(model.status)
                } currentValueLabel: {
                    Text("\(model.finished) / \(model.total)")
                }
            }
            if model.showResults {
                let success = model.files.reduce(0) { $0 + $1.outputs.count }
                let failureCount = model.files.filter { $0.error != nil }.count
                HStack {
                    Text(L10n.text("已导出 %lld 个，失败 %lld 个", success, failureCount)).font(.callout)
                    if model.canRetryFailed { Button(L10n.text("重试失败项"), action: model.retryFailed) }
                }
            }
            HStack(spacing: 9) {
                Toggle(L10n.text("输出到源文件夹"), isOn: $model.useSourceFolder)
                .disabled(!model.canEditPreview)
                if !model.useSourceFolder {
                    Text(model.outputDirectory?.lastPathComponent ?? L10n.text("未选择目录"))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(model.outputDirectory?.path ?? L10n.text("未选择目录"))
                }
                Button(L10n.text("选择目录"), action: model.chooseOutput)
                    .disabled(!model.canEditPreview)
                Spacer()
                Button(L10n.text("开始导出")) { model.export() }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 6))
                    .controlSize(.large)
                    .disabled(!model.canExport)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct DocumentPreview: View {
    let url: URL
    @Binding var selection: PDFPageSelection
    let exporting: Bool
    let options: PDFExportOptions
    @ViewState private var page = 0
    @ViewState private var total = 0
    @ViewState private var document: PDFDocument?
    @ViewState private var hoveredPage: Int?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Toggle(L10n.text("全选"), isOn: Binding(
                    get: { selection.allSelected },
                    set: { selected in
                        if selected != selection.allSelected { selection.toggleAll() }
                    }
                ))
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .disabled(exporting)
                Divider()
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(0..<selection.pageCount, id: \.self) { index in
                                thumbnailRow(index).id(index)
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: page) { _, index in scroll.scrollTo(index) }
                }
            }
            .frame(width: 116)
            Divider()
            pagePreview
        }
        .task { document = PDFDocument(url: url) }
    }

    private func thumbnailRow(_ index: Int) -> some View {
        let included = selection.pages.contains(index)
        return Button {
            page = index
            selection.setSelected(!included, page: index)
        } label: {
            VStack(spacing: 3) {
                PDFPageThumbnail(document: document, index: index)
                Text("\(index + 1)").monospacedDigit()
            }
            .frame(maxWidth: .infinity)
            .padding(4)
            .background(included || (!exporting && hoveredPage == index) ? Color.accentColor.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .topTrailing) {
                if included {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .background(Color(nsColor: .controlBackgroundColor), in: Circle())
                        .padding(4)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { hoveredPage = index }
            else if hoveredPage == index { hoveredPage = nil }
        }
        .disabled(exporting)
        .accessibilityLabel(L10n.text("第 %lld 页", index + 1))
        .accessibilityValue(page == index ? L10n.text("当前预览") : "")
        .accessibilityAddTraits(included ? .isSelected : [])
    }

    private var pagePreview: some View {
        VStack(spacing: 0) {
            TimelineView(.animation(minimumInterval: options.watermarkTimestampFormat == .dateOnly ? 60 : 1,
                                    paused: !options.watermarkTimestamp)) { _ in
                preview(at: .now)
            }
                .frame(minHeight: 240, maxHeight: .infinity)
                .padding(10)
            Divider()
            HStack {
                Button { page -= 1 } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel(L10n.text("上一页"))
                    .help(L10n.text("上一页"))
                    .disabled(page == 0)
                Text("\(min(page + 1, total)) / \(total)")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 52)
                    .accessibilityLabel(L10n.text("第 %lld 页，共 %lld 页", min(page + 1, total), total))
                Button { page += 1 } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel(L10n.text("下一页"))
                    .help(L10n.text("下一页"))
                    .disabled(page + 1 >= total)
            }
            .padding(8)
        }
    }

    private func preview(at date: Date) -> PDFPreview {
        PDFPreview(url: url, page: $page, total: $total,
                   watermark: options.watermarkStyle(text: options.resolvedWatermark(at: date)))
    }
}

private struct PDFPageThumbnail: View {
    let document: PDFDocument?
    let index: Int
    @ViewState private var thumbnail: NSImage?

    var body: some View {
        Group {
            if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFit() }
            else { Image(systemName: "doc").foregroundStyle(.secondary) }
        }
        .frame(width: 48, height: 60)
        .accessibilityHidden(true)
        .task(id: document.map(ObjectIdentifier.init)) {
            thumbnail = document?.page(at: index)?.thumbnail(of: NSSize(width: 96, height: 120), for: .cropBox)
        }
    }
}

private struct PDFPreview: NSViewRepresentable {
    let url: URL
    @Binding var page: Int
    @Binding var total: Int
    let watermark: PDFWatermark

    func makeCoordinator() -> Coordinator { Coordinator(page: $page) }

    func makeNSView(context: Context) -> WatermarkedPDFView {
        let view = WatermarkedPDFView()
        // Let the enclosing workspace handle Finder file drops in every preview state.
        view.unregisterDraggedTypes()
        view.displayMode = .singlePage
        view.backgroundColor = .windowBackgroundColor
        view.autoScales = true
        context.coordinator.observe(view)
        return view
    }

    func updateNSView(_ view: WatermarkedPDFView, context: Context) {
        context.coordinator.page = $page
        view.watermark = watermark
        if view.document?.documentURL != url {
            view.document = PDFDocument(url: url)
            let count = view.document?.pageCount ?? 0
            DispatchQueue.main.async { total = count }
        }
        if let document = view.document, let target = document.page(at: page), target !== view.currentPage {
            view.go(to: target)
        }
    }

    final class Coordinator {
        var page: Binding<Int>
        private var observer: NSObjectProtocol?
        init(page: Binding<Int>) { self.page = page }

        func observe(_ view: PDFView) {
            observer = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) {
                [weak self, weak view] _ in
                guard let view, let document = view.document, let current = view.currentPage else { return }
                DispatchQueue.main.async { [weak self, weak view] in
                    guard view?.document === document, view?.currentPage === current else { return }
                    self?.page.wrappedValue = document.index(for: current)
                }
            }
        }
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

private final class WatermarkedPDFView: PDFView {
    private let watermarkOverlay = WatermarkOverlay()

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            backgroundColor = NSColor.windowBackgroundColor.usingColorSpace(.deviceRGB) ?? .windowBackgroundColor
        }
        watermarkOverlay.needsDisplay = true
    }

    var watermark: PDFWatermark? {
        get { watermarkOverlay.watermark }
        set {
            guard watermarkOverlay.watermark != newValue else { return }
            watermarkOverlay.watermark = newValue
        }
    }

    override func layout() {
        super.layout()
        if let content = documentView, watermarkOverlay.superview !== content {
            watermarkOverlay.pdfView = self
            watermarkOverlay.frame = content.bounds
            watermarkOverlay.autoresizingMask = [.width, .height]
            content.addSubview(watermarkOverlay, positioned: .above, relativeTo: nil)
        }
        watermarkOverlay.needsDisplay = true
    }

    override func go(to page: PDFPage) {
        super.go(to: page)
        watermarkOverlay.needsDisplay = true
    }
}

private final class WatermarkOverlay: NSView {
    weak var pdfView: PDFView?
    var watermark: PDFWatermark? { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let watermark, !watermark.text.isEmpty, let pdfView,
              let context = NSGraphicsContext.current?.cgContext else { return }
        for page in pdfView.visiblePages {
            let pageRect = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
            let frame = convert(pageRect, from: pdfView)
            guard frame.intersects(dirtyRect), frame.width > 0, frame.height > 0,
                  let pageRef = page.pageRef else { continue }
            let box = pageRef.getBoxRect(.cropBox)
            let rotated = abs(pageRef.rotationAngle) % 180 == 90
            let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
            guard size.width > 0, size.height > 0 else { continue }
            context.saveGState()
            context.clip(to: frame)
            context.translateBy(x: frame.minX, y: frame.minY)
            context.scaleBy(x: frame.width / size.width, y: frame.height / size.height)
            watermark.draw(in: context, bounds: CGRect(origin: .zero, size: size))
            context.restoreGState()
        }
    }
}

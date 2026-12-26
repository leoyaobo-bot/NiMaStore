import AppKit
import SwiftUI

@MainActor
final class DownloaderModel: ObservableObject {
    @Published var input = ""
    @Published var maximumContentHeight: CGFloat = 720
    @Published var analysis: MediaAnalysis?
    @Published var selected = Set<String>()
    @Published var formats: [String: String] = [:]
    @Published var status = ""
    @Published var isError = false
    @Published var busy = false
    @Published var downloading = false
    @Published var rowDownloads: [String: ResourceDownloadState] = [:]
    @Published var directory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
    var layoutChanged: (() -> Void)?
    private let service: MediaService
    private var task: Task<Void, Never>?
    private var generation = 0
    private var downloadBatch: UUID?

    init(service: MediaService) { self.service = service }

    func inputChanged(immediately: Bool = false) {
        cancelWork(clearStatus: true)
        analysis = nil
        downloadBatch = nil
        rowDownloads = [:]
        selected = []
        formats = [:]
        layoutChanged?()
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let current = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if !immediately { try await Task.sleep(nanoseconds: 550_000_000) }
                try Task.checkCancellation()
                guard current == self.generation else { return }
                self.busy = true
                self.status = "正在解析资源…"
                self.layoutChanged?()
                let result = try await self.service.analyze(text, onRetry: { [weak self] retry in
                    Task { @MainActor in
                        guard let self, current == self.generation, self.busy, !self.downloading else { return }
                        self.status = "正在重新解析（第\(retry)/3次）…"
                        self.layoutChanged?()
                    }
                })
                try Task.checkCancellation()
                guard current == self.generation else { return }
                self.analysis = result
                self.selected = Set(result.orderedResources.map(\.id))
                self.formats = Dictionary(uniqueKeysWithValues: result.resources.filter { $0.kind == .video }.map { ($0.id, "") })
                self.busy = false
                self.status = result.resources.isEmpty ? "未找到可下载资源，请检查链接后重试。" : ""
                self.isError = result.resources.isEmpty
                self.layoutChanged?()
            } catch {
                guard current == self.generation, !Task.isCancelled else { return }
                self.busy = false
                self.isError = true
                self.status = (error as? UserMediaFailure)?.localizedDescription ?? "解析失败，请稍后重试。"
                self.layoutChanged?()
            }
        }
    }

    func cancelWork(clearStatus: Bool = false) {
        generation += 1
        task?.cancel()
        task = nil
        service.cancel()
        busy = false
        downloading = false
        for id in Array(rowDownloads.keys) { rowDownloads[id]?.cancel() }
        isError = false
        status = clearStatus ? "" : "已取消"
        layoutChanged?()
    }

    func download() {
        guard let analysis, !busy else { return }
        let choices = analysis.orderedResources.filter { selected.contains($0.id) }.map {
            DownloadSelection(resource: $0, formatID: formats[$0.id].flatMap { $0.isEmpty ? nil : $0 })
        }
        guard !choices.isEmpty else { return }
        cancelWork(clearStatus: true)
        busy = true
        downloading = true
        status = "正在下载…"
        let batch = UUID()
        downloadBatch = batch
        for choice in choices { rowDownloads[choice.resource.id] = ResourceDownloadState(phase: .waiting) }
        let current = generation
        let destination = directory
        layoutChanged?()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let files = try await self.service.download(choices, to: destination, didSave: { [weak self] id, urls in
                    await MainActor.run {
                        guard let self, self.downloadBatch == batch else { return }
                        self.rowDownloads[id]?.complete(urls)
                    }
                }, transfer: { [weak self] frame in
                    Task { @MainActor in
                        guard let self, current == self.generation, self.downloading else { return }
                        if let id = frame.resourceID { self.rowDownloads[id]?.receive(frame) }
                    }
                }) { [weak self] progress in
                    Task { @MainActor in
                        guard let self, current == self.generation, self.downloading else { return }
                        self.status = progress
                    }
                }
                try Task.checkCancellation()
                guard current == self.generation else { return }
                self.busy = false
                self.downloading = false
                self.isError = files.isEmpty
                self.status = files.isEmpty ? "未生成文件，请重试。" : "已保存 \(files.count) 个文件"
                self.layoutChanged?()
            } catch {
                guard current == self.generation, !Task.isCancelled else { return }
                self.busy = false
                self.downloading = false
                self.isError = true
                MediaDiagnostics.record(stage: "download_failure", message: error.localizedDescription, host: analysis.sourceURL.host)
                self.status = "下载失败，请稍后重试。"
                let failed = choices.map { $0.resource.id }.first { self.rowDownloads[$0]?.isActive == true }
                    ?? choices.map { $0.resource.id }.first { self.rowDownloads[$0]?.phase == .waiting }
                if let failed { self.rowDownloads[failed]?.phase = .failed }
                for id in Array(self.rowDownloads.keys) { self.rowDownloads[id]?.cancel() }
                self.layoutChanged?()
            }
        }
    }

    func files(for id: String) -> [URL] {
        guard let state = rowDownloads[id], state.phase == .completed else { return [] }
        return state.files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    func openFile(_ id: String) {
        guard let url = files(for: id).first else { status = "文件已移动或删除。"; isError = true; return }
        if !NSWorkspace.shared.open(url) { status = "无法打开文件，请检查对应的默认应用。"; isError = true }
    }
    func revealFile(_ id: String) {
        let urls = files(for: id)
        guard !urls.isEmpty else { status = "文件已移动或删除。"; isError = true; return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
    var completedItemCount: Int { selected.filter { rowDownloads[$0]?.phase == .completed }.count }

    func chooseDirectory() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        picker.directoryURL = directory
        picker.prompt = "选择文件夹"
        picker.begin { [weak self] response in
            guard response == .OK, let url = picker.url else { return }
            Task { @MainActor in self?.directory = url }
        }
    }

    func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }


}

private struct DragHandle: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ nsView: Handle, context: Context) {}
}

struct DownloaderView: View {
    @ObservedObject var model: DownloaderModel
    let quit: () -> Void
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                DragHandle()
                HStack {
                    Text("资源下载器").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button(action: quit) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("退出资源下载器")
                }.padding(.horizontal, 20).allowsHitTesting(true)
            }.frame(height: 29)
            HStack(spacing: 13) {
                Image(systemName: "arrow.down.left").font(.system(size: 23, weight: .medium)).foregroundStyle(.blue)
                TextField("粘贴抖音、快手、小红书、B站、腾讯视频等平台的链接或分享文案", text: $model.input)
                    .textFieldStyle(.plain).font(.system(size: 17)).focused($inputFocused)
                    .onSubmit { model.inputChanged(immediately: true) }
                    .onChange(of: model.input) { _, _ in model.inputChanged() }
                    .disabled(model.downloading)
                    .accessibilityLabel("资源链接或分享文案")
            }.padding(.horizontal, 21).padding(.top, 7).padding(.bottom, 21)

            if !model.status.isEmpty && !model.downloading && (model.isError || model.busy || model.analysis == nil) {
                Divider()
                HStack(spacing: 10) {
                    if model.busy && !model.downloading { ProgressView().controlSize(.small) }
                    Text(model.status).font(.system(size: 12)).foregroundStyle(model.isError ? Color.red : Color.secondary)
                        .lineLimit(3).textSelection(.enabled)
                    Spacer(minLength: 4)
                    if model.busy {
                        Button("取消") { model.cancelWork() }
                    } else if model.isError || model.status == "已取消" {
                        Button("重试") { model.inputChanged(immediately: true) }
                    }
                }.buttonStyle(.plain).font(.system(size: 12)).padding(.horizontal, 21).padding(.vertical, 13)
            }
            if let analysis = model.analysis, !analysis.orderedResources.isEmpty {
                Divider()
                HStack(spacing: 10) {
                    Toggle(isOn: Binding(get: { model.selected.count == analysis.orderedResources.count }, set: { all in
                        model.selected = all ? Set(analysis.orderedResources.map(\.id)) : []
                    })) { EmptyView() }.toggleStyle(.checkbox).labelsHidden().frame(width: 16)
                        .accessibilityLabel("全选或取消全选资源").disabled(model.busy)
                    Text(analysis.title).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading).help(analysis.title)
                    Text("\(analysis.orderedResources.count) 项资源").font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }.padding(.horizontal, 18).padding(.vertical, 12)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(analysis.orderedResources) { resource in
                            ResourceListRow(resource: resource, name: rowName(resource, in: analysis),
                                selected: Binding(get: { model.selected.contains(resource.id) }, set: { _ in model.toggle(resource.id) }),
                                formatID: Binding(get: { model.formats[resource.id] ?? "" }, set: { model.formats[resource.id] = $0 }),
                                download: model.rowDownloads[resource.id] ?? ResourceDownloadState(), controlsDisabled: model.busy,
                                openFile: { model.openFile(resource.id) }, revealFile: { model.revealFile(resource.id) })
                                .id(resource.downloadURL?.absoluteString ?? resource.id)
                            Divider()
                        }
                    }
                }.frame(height: resourceHeight(analysis))
                if let warning = analysis.warnings.first, !warning.isEmpty {
                    Text(warning).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).padding(.bottom, 10)
                }
                Divider()
                HStack(spacing: 8) {
                    Text("保存到").foregroundStyle(.secondary)
                    Button { model.chooseDirectory() } label: {
                        Label(model.directory.lastPathComponent == "Downloads" ? "下载" : model.directory.lastPathComponent, systemImage: "folder")
                            .lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(.plain).help(model.directory.path).disabled(model.busy)
                    Spacer()
                    if !model.rowDownloads.isEmpty {
                        Text("已完成 \(model.completedItemCount)/\(model.selected.count) 项")
                            .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if model.downloading {
                        Button("取消下载") { model.cancelWork() }.buttonStyle(.bordered)
                    } else {
                        Button("下载所选 · \(model.selected.count) 项") { model.download() }
                            .buttonStyle(.borderedProminent).disabled(model.selected.isEmpty || model.busy)
                    }
                }.font(.system(size: 12)).padding(.horizontal, 20).padding(.vertical, 13)
                    .background(.primary.opacity(0.025))
            }
        }.frame(maxWidth: .infinity).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.15)))
            .clipShape(RoundedRectangle(cornerRadius: 17))
            .onAppear { inputFocused = true }
    }

    private func rowName(_ resource: MediaResource, in analysis: MediaAnalysis) -> String {
        if resource.kind == .video { return resource.title.isEmpty ? "视频" : resource.title }
        let peers = analysis.resources.filter { $0.kind == resource.kind }
        let index = (peers.firstIndex { $0.id == resource.id } ?? 0) + 1
        return resource.kind == .cover ? "视频封面 \(index)" : "图片 \(index)"
    }
    private func resourceHeight(_ analysis: MediaAnalysis) -> CGFloat {
        let rowStride = ResourceListRow.height + 1
        let visibleRows = min(5, analysis.orderedResources.count)
        return min(max(rowStride, model.maximumContentHeight - 240), CGFloat(visibleRows) * rowStride)
    }
}

struct ResourceListRow: View {
    static let height: CGFloat = 96
    let resource: MediaResource
    let name: String
    @Binding var selected: Bool
    @Binding var formatID: String
    var download = ResourceDownloadState()
    var controlsDisabled = false
    var openFile: () -> Void = {}
    var revealFile: () -> Void = {}
    @StateObject private var previewState = ThumbnailLoader()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { rowBounds in
        HStack(spacing: 8) {
            Toggle(isOn: $selected) { EmptyView() }.toggleStyle(.checkbox).labelsHidden()
                .accessibilityLabel("选择" + name).frame(width: 16).disabled(controlsDisabled)
            Thumbnail(resource: resource, showsSize: false, onSize: { previewState.byteCount = $0 })
                .frame(width: min(112, rowBounds.size.width * 0.20), height: 80)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading).help(name)
                if download.isActive {
                    Text(download.transfer?.rowDetail ?? "正在连接…").font(.system(size: 10)).monospacedDigit()
                        .foregroundStyle(.secondary).lineLimit(2)
                } else {
                    Text(download.phase == .completed ? "✓ 已完成" : resource.kind == .video ? "视频" : resource.kind == .cover ? "封面" : "图片 · 原图")
                        .font(.system(size: 10)).foregroundStyle(download.phase == .completed ? Color.green : Color.secondary).lineLimit(1)
                }
                if rowBounds.size.width < 480, download.phase == .idle, resource.kind == .video, !resource.formats.isEmpty {
                    qualityPicker.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 2) {
                if rowBounds.size.width >= 480, download.phase == .idle, resource.kind == .video, !resource.formats.isEmpty { qualityPicker }
                Text(sizeLabel).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                if download.phase == .completed {
                    HStack(spacing: 10) {
                        Button(action: openFile) { Image(systemName: "doc") }.help("打开文件").accessibilityLabel("打开文件")
                        Button(action: revealFile) { Image(systemName: "folder") }.help("打开文件夹").accessibilityLabel("打开文件夹")
                    }.buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(.secondary)
                } else if download.phase != .idle || resource.kind != .video {
                    Text(stateLabel).font(.system(size: 10)).foregroundStyle(download.phase == .failed ? Color.red : download.isActive ? Color.accentColor : Color.secondary).lineLimit(1)
                }
            }.frame(width: rowBounds.size.width >= 480 && download.phase == .idle && resource.kind == .video && !resource.formats.isEmpty ? 148 : 88, alignment: .trailing)
        }.padding(.horizontal, 18).frame(width: rowBounds.size.width, height: Self.height)
            .background {
                GeometryReader { bounds in
                    if download.phase == .transferring, let fraction = download.transfer?.fraction {
                        Color.accentColor.opacity(0.13).frame(width: bounds.size.width * fraction)
                            .animation(reduceMotion ? nil : .linear(duration: 0.2), value: fraction)
                    } else if download.isActive { Color.secondary.opacity(0.06) }
                }
            }.clipped()
        }.frame(height: Self.height)
    }
    private var qualityPicker: some View {
        Picker("清晰度", selection: $formatID) {
            Text("自动 · 最佳可用").tag("")
            ForEach(resource.formats) { format in Text(format.label).tag(format.id) }
        }.labelsHidden().controlSize(.small).disabled(controlsDisabled)
    }
    private var stateLabel: String {
        switch download.phase {
        case .idle: return selected ? "未下载" : "未选择"
        case .waiting: return "等待下载"
        case .transferring: return download.transfer?.fraction.map { "\(Int($0 * 100))%" } ?? "下载中"
        case .processing: return "整理中"
        case .completed: return "已完成"
        case .cancelled: return "已取消"
        case .failed: return "下载失败"
        }
    }
    private var sizeLabel: String {
        if download.phase == .completed {
            let sizes = download.files.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.map(Int64.init)
            if !sizes.isEmpty { return ByteCountFormatter.string(fromByteCount: sizes.reduce(0, +), countStyle: .file) }
        }
        if let bytes = previewState.byteCount { return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        return resource.sizeLabel(formatID: formatID)
    }
}

// Rendering is isolated from loading so large source images can be layout-tested offline.
struct ThumbnailCanvas: View {
    let image: NSImage?
    let sizeLabel: String?
    var placeholder = "photo"
    var body: some View {
        GeometryReader { bounds in
            ZStack {
                Color.primary.opacity(0.055)
                if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(width: bounds.size.width, height: bounds.size.height).clipped()
                } else {
                    Image(systemName: placeholder).foregroundStyle(.tertiary).font(.system(size: 18))
                }
            }.frame(width: bounds.size.width, height: bounds.size.height).clipped()
                .overlay(alignment: .bottomTrailing) {
                    if let sizeLabel {
                        Text(sizeLabel).font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 3)
                            .background(.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 4)).padding(6)
                    }
                }
        }
    }
}

@MainActor
private final class ThumbnailLoader: ObservableObject {
    @Published var image: NSImage?
    @Published var byteCount: Int64?
}

private struct Thumbnail: View {
    let resource: MediaResource
    var showsSize = true
    var onSize: (Int64) -> Void = { _ in }
    @StateObject private var loader = ThumbnailLoader()
    var body: some View {
        ThumbnailCanvas(image: loader.image,
            sizeLabel: showsSize ? (loader.byteCount.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? resource.sizeLabel()) : nil, placeholder: resource.kind == .video ? "film" : "photo")
            .task(id: resource.previewURL) {
            loader.image = nil
            loader.byteCount = nil
            guard let url = resource.previewURL else { return }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            for (key, value) in resource.headers { request.setValue(value, forHTTPHeaderField: key) }
            do {
                let session = URLSession(configuration: .ephemeral)
                defer { session.invalidateAndCancel() }
                let (bytes, response) = try await session.bytes(for: request)
                let limit = 12_000_000
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      response.expectedContentLength <= Int64(limit) else { return }
                var data = Data()
                if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
                for try await byte in bytes {
                    try Task.checkCancellation()
                    guard data.count < limit else { return }
                    data.append(byte)
                }
                try Task.checkCancellation()
                loader.image = NSImage(data: data)
                if loader.image != nil, resource.previewURL == resource.downloadURL {
                    loader.byteCount = Int64(data.count)
                    onSize(Int64(data.count))
                }
            } catch { /* A missing preview must not prevent selection or download. */ }
        }
    }
}

func clampedPanelFrame(current: NSRect, desiredHeight: CGFloat, visibleFrame: NSRect) -> NSRect {
    let bounds = visibleFrame.insetBy(dx: 16, dy: 16)
    let width = min(640, max(1, bounds.width))
    let height = min(max(1, bounds.height), max(86, min(720, desiredHeight)))
    let x = min(max(current.minX, bounds.minX), bounds.maxX - width)
    let y = min(max(current.maxY - height, bounds.minY), bounds.maxY - height)
    return NSRect(x: x, y: y, width: width, height: height)
}

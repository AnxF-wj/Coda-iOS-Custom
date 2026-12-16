import SwiftUI
import UniformTypeIdentifiers

/// Pickers and alerts for the custom-source section, hosted on the settings
/// Form (iOS dismisses presentations hosted on a Section when the List re-renders).
@MainActor
final class CustomSourcesPresentation: ObservableObject {
    @Published var showsLinkPrompt = false
    @Published var link = ""
    @Published var isImporting = false
    @Published var importError: String?
    @Published var pendingDeletion: CustomSource?

    // Batch import sheet
    @Published var showsBatchImport = false
    @Published var batchText = ""
    @Published var isBatchImporting = false
    @Published var batchProgress: (done: Int, total: Int, current: String)?
    @Published var batchSummary: String?
    @Published var batchFailures: [BatchFailureInfo] = []

    /// Every file stays pickable (`.item`): scripts arrive with any extension
    /// or type the providing app gave them, and the store checks the content.
    static let scriptContentTypes: [UTType] = [.item, .data, .javaScript, .plainText]

    func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls) where urls.count == 1:
            importFile(urls[0])
        case .success(let urls):
            importFiles(urls)
        case .failure(let error):
            if (error as NSError).code != NSUserCancelledError { importError = error.localizedDescription }
        }
    }

    private func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard !isImporting else {
            ToastCenter.shared.show(String(localized: "正在导入音源，请稍候"))
            return
        }
        let files: [(data: Data?, url: URL)] = urls.map { url in
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            return (try? Data(contentsOf: url), url)
        }
        isImporting = true
        Task { @MainActor in
            defer { isImporting = false }
            var imported = 0
            var failures: [String] = []
            for file in files {
                do {
                    guard let data = file.data else { throw CocoaError(.fileReadUnknown) }
                    _ = try await CustomSourceStore.shared.importScript(data, fileName: file.url.lastPathComponent)
                    imported += 1
                } catch {
                    failures.append("\(file.url.lastPathComponent)：\(error.localizedDescription)")
                }
            }
            if failures.isEmpty {
                ToastCenter.shared.show(String(localized: "已导入 \(imported) 个音源"))
            } else {
                importError = String(localized: "已导入 \(imported) 个音源，\(failures.count) 个失败：") + "\n" + failures.joined(separator: "\n")
            }
        }
    }

    func importFile(_ url: URL) {
        guard !isImporting else {
            ToastCenter.shared.show(String(localized: "正在导入音源，请稍候"))
            return
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            run { try await CustomSourceStore.shared.importScript(data, fileName: url.lastPathComponent) }
        } catch {
            importError = error.localizedDescription
        }
    }

    func importLink(_ address: String) {
        run { try await CustomSourceStore.shared.importOnline(address) }
    }

    // MARK: - Online update

    /// Re-downloads one link-imported source and reports what changed.
    func updateSource(_ source: CustomSource) {
        guard !store.updatingIDs.contains(source.id), !store.isUpdatingAll else {
            ToastCenter.shared.show(String(localized: "正在更新音源，请稍候"))
            return
        }
        Task { @MainActor in
            do {
                switch try await store.update(source.id) {
                case .updated(let from, let to):
                    ToastCenter.shared.show(Self.updateMessage(name: source.name, from: from, to: to))
                case .unchanged:
                    ToastCenter.shared.show(String(localized: "「\(source.name)」已是最新版本"))
                }
            } catch {
                importError = String(localized: "更新「\(source.name)」失败：") + error.localizedDescription
            }
        }
    }

    /// Re-downloads every source imported from a link.
    func updateAllSources() {
        guard !store.isUpdatingAll else { return }
        let remoteCount = store.sources.filter(\.isRemote).count
        guard remoteCount > 0 else {
            ToastCenter.shared.show(String(localized: "没有从链接导入的音源"))
            return
        }
        Task { @MainActor in
            let result = await store.updateAll()
            var parts: [String] = []
            if result.updated > 0 { parts.append(String(localized: "\(result.updated) 个已更新")) }
            if result.unchanged > 0 { parts.append(String(localized: "\(result.unchanged) 个已是最新")) }
            if parts.isEmpty { parts.append(String(localized: "没有可更新的音源")) }
            ToastCenter.shared.show(parts.joined(separator: "，"))
            guard !result.failures.isEmpty else { return }
            importError = String(localized: "\(result.failures.count) 个音源更新失败：") + "\n"
                + result.failures.map { "\($0.name)：\($0.message)" }.joined(separator: "\n")
        }
    }

    // MARK: - Batch import

    func openBatchImport() {
        batchText = ""
        batchSummary = nil
        batchFailures = []
        batchProgress = nil
        showsBatchImport = true
    }

    func runBatchImport(_ text: String) {
        startBatch(text)
    }

    func importCatalog(_ urls: [String]) {
        startBatch(urls.joined(separator: "\n"))
    }

    private func startBatch(_ text: String) {
        guard !isBatchImporting else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            batchFailures = []
            batchSummary = String(localized: "请先粘贴链接、脚本或导出内容")
            return
        }
        isBatchImporting = true
        batchFailures = []
        batchSummary = nil
        batchProgress = (0, 0, "")
        Task { @MainActor in
            defer {
                isBatchImporting = false
                batchProgress = nil
            }
            do {
                let result = try await CustomSourceStore.shared.importBatch(trimmed) { [weak self] done, total, current in
                    self?.batchProgress = (done, total, current)
                }
                batchFailures = result.failures
                var parts: [String] = []
                if result.added > 0 { parts.append(String(localized: "新增 \(result.added) 个")) }
                if result.replaced > 0 { parts.append(String(localized: "更新 \(result.replaced) 个")) }
                if !result.failures.isEmpty { parts.append(String(localized: "失败 \(result.failures.count) 个")) }
                let summary = parts.isEmpty ? String(localized: "没有导入任何音源")
                    : String(localized: "导入完成：") + parts.joined(separator: "，")
                batchSummary = summary
                if result.succeeded > 0 {
                    batchText = ""
                    ToastCenter.shared.show(summary)
                }
            } catch {
                batchSummary = String(localized: "导入失败")
                batchFailures = [BatchFailureInfo(name: String(localized: "导入"), reason: error.localizedDescription)]
            }
        }
    }

    private var store: CustomSourceStore { CustomSourceStore.shared }

    /// "已更新到 v1.1" / "已更新（1.0 → 1.1）"; scripts without a version tag
    /// still get a plain confirmation.
    static func updateMessage(name: String, from old: String, to new: String) -> String {
        func tag(_ value: String) -> String {
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return "" }
            return trimmed.first.map { $0 == "v" || $0 == "V" } == true ? trimmed : "v" + trimmed
        }
        let before = tag(old), after = tag(new)
        if !after.isEmpty, before != after { return String(localized: "「\(name)」已更新到 \(after)") }
        return String(localized: "「\(name)」已更新")
    }

    func exportToClipboard() {
        do {
            Platform.copyToPasteboard(string: try CustomSourceStore.shared.exportData())
            ToastCenter.shared.show(String(localized: "已复制 \(CustomSourceStore.shared.sources.count) 个音源到剪贴板"))
        } catch {
            importError = error.localizedDescription
        }
    }

    func importFromClipboard() {
        guard !isImporting else { return }
        guard let text = Platform.pasteboardString, !text.isEmpty else {
            importError = String(localized: "剪贴板里没有音源")
            return
        }
        isImporting = true
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let count = try await CustomSourceStore.shared.importData(text)
                ToastCenter.shared.show(String(localized: "已从剪贴板导入 \(count) 个音源"))
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> CustomSource) {
        guard !isImporting else {
            ToastCenter.shared.show(String(localized: "正在导入音源，请稍候"))
            return
        }
        isImporting = true
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let source = try await operation()
                if case .failed(let message) = CustomSourceStore.shared.statuses[source.id] {
                    importError = String(localized: "已导入「\(source.name)」，但加载失败：\(message)")
                } else {
                    ToastCenter.shared.show(String(localized: "已导入「\(source.name)」"))
                }
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}

/// Settings → 自定义音源: scripts the user imports in the LX Music custom-source
/// format. Coda ships none; enabled scripts are tried, top to bottom, before
/// the platform accounts when a track cannot play on its own platform.
struct CustomSourcesSection: View {
    @ObservedObject private var store = CustomSourceStore.shared
    @ObservedObject var presentation: CustomSourcesPresentation
    @EnvironmentObject private var fileImporter: FilePicker
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    /// The settings Form's edit mode (a @State binding in SettingsView): while
    /// active, List shows its native reorder grips, as in the play queue.
    @Environment(\.editMode) private var editMode
    private var isReordering: Bool { editMode?.wrappedValue.isEditing == true }
    private func setReordering(_ on: Bool) {
        withAnimation { editMode?.wrappedValue = on ? .active : .inactive }
    }
    #else
    private let isReordering = false
    #endif
    @State private var dragging: String?
    /// Where the current drag began: the row's index and height.
    @State private var dragStart: (index: Int, height: CGFloat)?
    @State private var rowFrames: [String: CGRect] = [:]

    var body: some View {
        Section {
            ForEach(store.sources) { source in
                row(source)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: SourceRowFrames.self,
                                                   value: [source.id: proxy.frame(in: .global)])
                        }
                    }
            }
            #if os(iOS)
            .onMove { store.move(fromOffsets: $0, toOffset: $1) }
            #endif
            .onDelete { offsets in
                offsets.map { store.sources[$0] }.forEach { store.remove($0.id) }
            }

            if store.hasEnabledSources {
                Button { store.measureLatencies() } label: {
                    actionLabel(store.isMeasuringLatency ? "正在检测延迟…" : "检测延迟", systemImage: "speedometer")
                }
                .modifier(AccountActionStyle())
                .disabled(store.isMeasuringLatency)
            }
            if store.sources.contains(where: \.isRemote) {
                Button { presentation.updateAllSources() } label: {
                    actionLabel(store.isUpdatingAll ? "正在检查更新…" : "在线更新音源",
                                systemImage: "arrow.triangle.2.circlepath")
                }
                .modifier(AccountActionStyle())
                .disabled(store.isUpdatingAll)
            }
            Button {
                fileImporter.present(CustomSourcesPresentation.scriptContentTypes, asCopy: true,
                                     allowsMultipleSelection: true) { [presentation] in
                    presentation.importFiles($0)
                }
            } label: {
                actionLabel("从文件导入", systemImage: "doc.badge.plus")
            }
            .modifier(AccountActionStyle())
            Button {
                presentation.link = ""
                presentation.showsLinkPrompt = true
            } label: {
                actionLabel("从链接导入", systemImage: "link.badge.plus")
            }
            .modifier(AccountActionStyle())
            Button {
                presentation.openBatchImport()
            } label: {
                actionLabel("批量导入 / 推荐音源", systemImage: "square.stack.3d.up")
            }
            .modifier(AccountActionStyle())
            Button { presentation.exportToClipboard() } label: {
                actionLabel("导出音源到剪贴板", systemImage: "square.and.arrow.up")
            }
            .modifier(AccountActionStyle())
            .disabled(store.sources.isEmpty)
            Button { presentation.importFromClipboard() } label: {
                actionLabel("从剪贴板导入音源", systemImage: "square.and.arrow.down")
            }
            .modifier(AccountActionStyle())
            if presentation.isImporting { ProgressView("正在导入音源…") }
        } header: {
            HStack {
                Text("自定义音源")
                #if os(iOS)
                Spacer()
                if store.sources.count > 1 || isReordering {
                    Button(isReordering ? "完成" : "排序") { setReordering(!isReordering) }
                    .font(Theme.Typography.caption.weight(.semibold))
                    .textCase(nil)
                }
                #endif
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if store.hasLatencyCheck, let summary = store.recommendedSummary {
                    Text("推荐音源：\(summary)，播放时会优先尝试")
                        .foregroundStyle(Theme.accent)
                }
                Text("Coda 不提供、也不推荐任何音源，导入的脚本及其访问的服务由你自行选择并承担责任，请遵守所在地法律法规。在线音源会记住发布链接，可点行尾按钮或「在线更新音源」重新下载最新版本；「批量导入 / 推荐音源」可一次粘贴多个链接、清单或脚本。")
            }
        }
        .disabled(presentation.isImporting)
        .onPreferenceChange(SourceRowFrames.self) { rowFrames = $0 }
        .task { await store.loadEnabled() }
        #if os(iOS)
        .onChange(of: store.sources.count) { count in
            if count < 2 { setReordering(false) }
        }
        #endif
    }

    private func actionLabel(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func row(_ source: CustomSource) -> some View {
        HStack(spacing: Theme.Spacing.control) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(get: { source.isEnabled }, set: { store.setEnabled(source.id, $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            availabilityDot(source)
                            Text(source.name)
                            latency(source)
                            if store.hasLatencyCheck, store.recommendedSourceID == source.id {
                                recommendedBadge
                            }
                        }
                        if let detail = Self.detail(source) {
                            Text(detail)
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                        if source.isRemote {
                            Text(Self.linkDetail(source))
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                        status(source)
                    }
                }
                if let notice = store.updateNotices[source.id] {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(notice.log)
                            .font(Theme.Typography.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(3)
                        if let url = notice.url {
                            Button("查看更新") { openURL(url) }
                                .font(Theme.Typography.caption)
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
            if source.isRemote {
                updateButton(source)
            }
            #if os(macOS)
            if store.sources.count > 1 {
                dragHandle(source)
            }
            #endif
        }
        .contextMenu(isReordering ? nil : ContextMenu {
            Button {
                Task { await store.reload(source.id) }
            } label: {
                Label("重新加载", systemImage: "arrow.clockwise")
            }
            if source.isEnabled {
                Button {
                    store.measureLatency(source.id)
                } label: {
                    Label("检测延迟", systemImage: "speedometer")
                }
            }
            if source.isRemote {
                Button {
                    presentation.updateSource(source)
                } label: {
                    Label("在线更新", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            if let index = store.sources.firstIndex(of: source) {
                if index > 0 {
                    Button {
                        store.move(fromOffsets: [index], toOffset: index - 1)
                    } label: {
                        Label("上移", systemImage: "arrow.up")
                    }
                }
                if index < store.sources.count - 1 {
                    Button {
                        store.move(fromOffsets: [index], toOffset: index + 2)
                    } label: {
                        Label("下移", systemImage: "arrow.down")
                    }
                }
            }
            Divider()
            Button(role: .destructive) {
                presentation.pendingDeletion = source
            } label: {
                Label("删除", systemImage: "trash")
            }
        })
    }

    /// Re-downloads the script from the address it was imported from; the row
    /// spinner replaces the icon until the download and reload finish.
    @ViewBuilder
    private func updateButton(_ source: CustomSource) -> some View {
        let busy = store.updatingIDs.contains(source.id)
        Button {
            presentation.updateSource(source)
        } label: {
            Group {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }
            }
            .frame(width: 32, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(busy || store.isUpdatingAll)
        .accessibilityLabel("从链接更新「\(source.name)」")
        .help("重新下载并加载这个音源的最新版本")
    }

    #if os(macOS)
    /// The ≡ grip, like the play queue's: drag it up or down and the row
    /// trades places with each row the pointer passes.
    private func dragHandle(_ source: CustomSource) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(dragging == source.id ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
            .frame(width: 28, height: 36)
            .contentShape(Rectangle())
            #if os(macOS)
            .onHover { inside in
                if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
            }
            #endif
            .highPriorityGesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in reorder(source.id, by: value.translation.height) }
                    .onEnded { _ in
                        dragging = nil
                        dragStart = nil
                    }
            )
            .accessibilityLabel("拖动以调整「\(source.name)」的顺序")
    }

    /// Moves the row one place per row height dragged, counted from where
    /// the drag began, so it does not depend on other rows' frames updating.
    private func reorder(_ id: String, by translation: CGFloat) {
        guard let current = store.sources.firstIndex(where: { $0.id == id }) else { return }
        if dragging != id || dragStart == nil {
            dragging = id
            dragStart = (current, max(rowFrames[id]?.height ?? 60, 30))
        }
        guard let start = dragStart else { return }
        let target = min(max(start.index + Int((translation / start.height).rounded()), 0), store.sources.count - 1)
        guard target != current else { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            store.move(fromOffsets: [current], toOffset: target > current ? target + 1 : target)
        }
    }
    #endif

    /// Green when the script loaded and declared platforms, red when it failed,
    /// gray (breathing while loading) when it is off or not loaded yet.
    private func availabilityDot(_ source: CustomSource) -> some View {
        let status = store.statuses[source.id] ?? .idle
        let (color, label): (Color, String) = {
            guard source.isEnabled else { return (.gray, String(localized: "已停用")) }
            switch status {
            case .ready: return (.green, String(localized: "可用"))
            case .failed: return (.red, String(localized: "不可用"))
            case .loading: return (.gray, String(localized: "加载中…"))
            case .idle: return (.gray, String(localized: "未加载"))
            }
        }()
        return StatusDot(color: color, isChecking: source.isEnabled && status == .loading, help: label,
                         accessibilityLabel: String(localized: "音源状态：\(label)"))
    }

    /// "320 ms" beside the name, colored by how long a song would take to start.
    @ViewBuilder
    private func latency(_ source: CustomSource) -> some View {
        switch store.latencies[source.id] {
        case .measuring:
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("正在检测延迟…")
        case .measured(let milliseconds):
            Text(verbatim: "\(milliseconds) ms")
                .font(Theme.Typography.caption.monospacedDigit())
                .foregroundStyle(Self.latencyColor(milliseconds))
                .fixedSize()
                .help("从请求播放地址到收到音频数据的时间")
                .accessibilityLabel("延迟 \(milliseconds) 毫秒")
        case .failed:
            Text("检测失败")
                .font(Theme.Typography.caption)
                .foregroundStyle(.red)
                .fixedSize()
        case nil:
            EmptyView()
        }
    }

    static func latencyColor(_ milliseconds: Int) -> Color {
        switch milliseconds {
        case ..<1000: return .green
        case ..<3000: return .orange
        default: return .red
        }
    }

    /// Playback asks this script first: the best mix of latency and tier from
    /// the last check.
    private var recommendedBadge: some View {
        Text("推荐")
            .font(Theme.Typography.caption.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Theme.accent.opacity(0.15)))
            .fixedSize()
            .accessibilityLabel("推荐音源")
    }

    /// Why the latency check failed; shown only when the script itself loaded.
    private func latencyFailure(_ source: CustomSource) -> String? {
        if case .failed(let message) = store.latencies[source.id] { return message }
        return nil
    }

    @ViewBuilder
    private func status(_ source: CustomSource) -> some View {
        switch store.statuses[source.id] ?? .idle {
        case .loading:
            Text("正在加载…")
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message)
                .font(Theme.Typography.caption)
                .foregroundStyle(.red)
                .lineLimit(3)
        case .idle, .ready:
            if let summary = Self.capabilitySummary(source.capabilities) {
                Text(summary)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            if let message = latencyFailure(source) {
                Text(message)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }
        }
    }

    /// "v1.2 · 作者"; versions already spelled with a leading v keep it once.
    static func detail(_ source: CustomSource) -> String? {
        let version = source.version.trimmingCharacters(in: .whitespaces)
        let versionText = version.isEmpty ? nil
            : (version.first.map { $0 == "v" || $0 == "V" } == true ? version : "v\(version)")
        let parts = [versionText, source.author.isEmpty ? nil : source.author].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "在线音源 · 12月4日 13:00 更新"; link-imported sources can be refreshed.
    static func linkDetail(_ source: CustomSource) -> String {
        guard let updatedAt = source.updatedAt else { return String(localized: "在线音源") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return String(localized: "在线音源 · \(formatter.string(from: updatedAt)) 更新")
    }

    private static let platformNames = ["wy": "网易云", "tx": "QQ 音乐", "kg": "酷狗", "kw": "酷我", "mg": "咪咕"]

    /// "网易云、QQ 音乐 · 最高 flac".
    static func capabilitySummary(_ capabilities: [String: [String]]?) -> String? {
        guard let capabilities, !capabilities.isEmpty else { return nil }
        let order = ["wy", "tx", "kg", "kw", "mg"]
        let names = order.filter { capabilities[$0] != nil }.compactMap { platformNames[$0] }
        let best = CustomUnblockSource.tokenOrder.last { token in capabilities.values.contains { $0.contains(token) } }
        return names.joined(separator: "、") + (best.map { " · 最高 \($0)" } ?? "")
    }
}

private struct SourceRowFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

struct CustomSourcesPresenter: ViewModifier {
    @ObservedObject var presentation: CustomSourcesPresentation

    func body(content: Content) -> some View {
        content
            .alert("从链接导入", isPresented: $presentation.showsLinkPrompt) {
                TextField("https://", text: $presentation.link)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                Button("导入") { presentation.importLink(presentation.link) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("输入音源脚本的下载地址")
            }
            .alert("导入失败", isPresented: Binding(get: { presentation.importError != nil },
                                                set: { if !$0 { presentation.importError = nil } })) {
                Button("好", role: .cancel) { presentation.importError = nil }
            } message: {
                Text(presentation.importError ?? "")
            }
            .alert("删除音源？", isPresented: Binding(get: { presentation.pendingDeletion != nil },
                                                 set: { if !$0 { presentation.pendingDeletion = nil } }),
                   presenting: presentation.pendingDeletion) { source in
                Button("删除", role: .destructive) { CustomSourceStore.shared.remove(source.id) }
                Button("取消", role: .cancel) {}
            } message: { source in
                Text("将删除「\(source.name)」，之后需要重新导入才能使用。")
            }
            .sheet(isPresented: $presentation.showsBatchImport) {
                BatchImportSheet(presentation: presentation)
            }
    }
}

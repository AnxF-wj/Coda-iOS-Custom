import SwiftUI

/// Batch import sheet: pick from a maintained list of publish links (all
/// re-fetchable later) or paste several links, exported JSON or scripts at
/// once. Each imported source keeps its publish URL, so it can be updated
/// in place later from Settings.
struct BatchImportSheet: View {
    @ObservedObject var presentation: CustomSourcesPresentation
    @ObservedObject private var store = CustomSourceStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var catalog: [SourceCatalogEntry] = SourceCatalog.bundled
    @State private var selected: Set<String> = []
    @State private var isLoadingCatalog = false
    @State private var catalogIsRemote = false
    @State private var catalogUpdated: String?

    var body: some View {
        CompatNavigationStack {
            Form {
                catalogSection
                pasteSection
                if let progress = presentation.batchProgress {
                    progressSection(progress)
                }
                if let summary = presentation.batchSummary {
                    Section {
                        Text(summary)
                            .font(Theme.Typography.body.weight(.semibold))
                        if !presentation.batchFailures.isEmpty {
                            ForEach(Array(presentation.batchFailures.enumerated()), id: \.offset) { _, failure in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(failure.name)
                                        .font(Theme.Typography.caption.weight(.medium))
                                    Text(failure.reason)
                                        .font(Theme.Typography.caption)
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                    } header: {
                        Text("导入结果")
                    }
                }
            }
            .navigationTitle("批量导入音源")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(presentation.isBatchImporting)
                }
            }
            .task { await loadCatalog(force: false) }
        }
        .interactiveDismissDisabled(presentation.isBatchImporting)
    }

    // MARK: - Recommended catalogue

    @ViewBuilder
    private var catalogSection: some View {
        Section {
            if isLoadingCatalog {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在刷新推荐清单…")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(catalog) { entry in
                Button {
                    toggle(entry)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.contains(entry.id) ? Theme.accent : Color.secondary)
                            .font(.system(size: 18))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(entry.name)
                                    .foregroundStyle(.primary)
                                if store.containsSource(url: entry.url) {
                                    Text("已导入")
                                        .font(Theme.Typography.caption)
                                        .foregroundStyle(Theme.accent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Theme.accent.opacity(0.14)))
                                }
                            }
                            if let note = entry.note, !note.isEmpty {
                                Text(note)
                                    .font(Theme.Typography.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Text(entry.url)
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack {
                Button {
                    let all = Set(catalog.map(\.id))
                    selected = selected.count == all.count ? [] : all
                } label: {
                    Label(selected.count == catalog.count ? "取消全选" : "全选", systemImage: "checklist")
                }
                .buttonStyle(.borderless)
                Spacer()
                Button {
                    Task { await loadCatalog(force: true) }
                } label: {
                    Label("刷新清单", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(isLoadingCatalog)
            }
            Button {
                let urls = catalog.filter { selected.contains($0.id) }.map(\.url)
                selected = []
                presentation.importCatalog(urls)
            } label: {
                Label(selected.isEmpty ? "选择要导入的音源" : "导入选中的 \(selected.count) 个音源",
                      systemImage: "square.and.arrow.down.on.square")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(selected.isEmpty || presentation.isBatchImporting)
        } header: {
            HStack {
                Text("推荐音源清单")
                Spacer()
                Text(catalogSourceLabel)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .textCase(nil)
            }
        } footer: {
            Text("清单中的每项都是可在线更新的发布地址，导入后可在「自定义音源」里点行尾按钮或「在线更新音源」重新拉取最新版本。音源来自第三方社区公开仓库，内容及其访问的服务由你自行判断并承担责任。")
        }
    }

    private var catalogSourceLabel: String {
        var parts = [catalogIsRemote ? String(localized: "在线清单") : String(localized: "内置清单")]
        if let catalogUpdated, !catalogUpdated.isEmpty { parts.append(catalogUpdated) }
        return parts.joined(separator: " · ")
    }

    private func toggle(_ entry: SourceCatalogEntry) {
        if selected.contains(entry.id) {
            selected.remove(entry.id)
        } else {
            selected.insert(entry.id)
        }
    }

    private func loadCatalog(force: Bool) async {
        guard force || !catalogIsRemote else { return }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        let loaded = await SourceCatalog.load()
        catalog = loaded.entries
        catalogIsRemote = loaded.isRemote
        catalogUpdated = loaded.updated
        selected = selected.intersection(Set(catalog.map(\.id)))
    }

    // MARK: - Paste

    @ViewBuilder
    private var pasteSection: some View {
        Section {
            ZStack(alignment: .topLeading) {
                if presentation.batchText.isEmpty {
                    Text("每行一个链接，或粘贴多个音源脚本、导出的 JSON 清单…")
                        .font(Theme.Typography.body)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $presentation.batchText)
                    .font(Theme.Typography.secondary.monospaced())
                    .frame(minHeight: 132)
                    .compatScrollContentBackgroundHidden()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
            }
            HStack {
                Button {
                    if let text = Platform.pasteboardString, !text.isEmpty {
                        if presentation.batchText.isEmpty {
                            presentation.batchText = text
                        } else {
                            presentation.batchText += "\n" + text
                        }
                    } else {
                        presentation.batchSummary = String(localized: "剪贴板里没有内容")
                    }
                } label: {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.borderless)
                Spacer()
                if !presentation.batchText.isEmpty {
                    Button {
                        presentation.batchText = ""
                    } label: {
                        Label("清空", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button {
                presentation.runBatchImport(presentation.batchText)
            } label: {
                Label(presentation.isBatchImporting ? "正在导入…" : "开始导入",
                      systemImage: "arrow.down.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(presentation.batchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      || presentation.isBatchImporting)
        } header: {
            Text("粘贴批量内容")
        } footer: {
            Text("支持：每行一个 http(s) 链接；带名称的链接列表；Coda 导出的音源 JSON；一个或多个粘贴在一起的音源脚本。链接导入会记住发布地址，之后可在线更新。")
        }
    }

    @ViewBuilder
    private func progressSection(_ progress: (done: Int, total: Int, current: String)) -> some View {
        Section("导入进度") {
            if progress.total > 0 {
                ProgressView(value: Double(progress.done), total: Double(progress.total))
                let position = min(progress.done + 1, progress.total)
                Text(progress.current.isEmpty
                     ? String(localized: "正在处理 \(position)/\(progress.total)…")
                     : String(localized: "正在处理 \(position)/\(progress.total)：\(progress.current)"))
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在解析内容…")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

import Foundation
import os.log

/// One imported LX Music custom-source script.
struct CustomSource: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var name: String
    var summary: String
    var version: String
    var author: String
    var homepage: String
    var script: String
    /// Where an online import came from, for re-downloading.
    var sourceURL: String?
    var isEnabled: Bool
    var importedAt: Date
    /// When the script was last downloaded from `sourceURL`, so the list can
    /// say how fresh a link-imported source is.
    var updatedAt: Date? = nil
    /// Platforms and tiers from the last successful load, shown before loading again.
    var capabilities: [String: [String]]?

    /// Scripts imported from a link can be fetched again to pick up new versions.
    var isRemote: Bool { sourceURL?.isEmpty == false }

    var info: [String: String] {
        ["name": name, "description": summary, "version": version, "author": author,
         "homepage": homepage, "rawScript": script]
    }
}

/// The user's imported audio sources: stored in Application Support, tried in
/// list order before the built-in platforms. Scripts are evaluated only when a
/// track needs them or the settings page is open.
@MainActor
final class CustomSourceStore: ObservableObject {
    static let shared = CustomSourceStore()

    enum Status: Equatable {
        case idle
        case loading
        case ready
        case failed(String)
    }

    enum Latency: Equatable {
        case measuring
        case measured(milliseconds: Int)
        case failed(String)
    }

    enum ImportError: LocalizedError {
        case empty, tooLarge, notScript, invalidURL, download(Int), missingLink, busy, html

        var errorDescription: String? {
            switch self {
            case .empty: return String(localized: "文件为空")
            case .tooLarge: return String(localized: "脚本超过 5 MB")
            case .notScript: return String(localized: "不是有效的音源脚本")
            case .invalidURL: return String(localized: "链接无效，请粘贴完整的 http(s) 地址")
            case .download(let status):
                if status == 404 { return String(localized: "链接已失效（HTTP 404），请检查发布地址") }
                return String(localized: "下载失败（HTTP \(status)）")
            case .missingLink: return String(localized: "这个音源没有导入链接，无法在线更新")
            case .busy: return String(localized: "正在更新，请稍候")
            case .html: return String(localized: "链接打开的是网页而不是脚本，请改用 raw 或直链地址")
            }
        }
    }

    /// Result of re-downloading one link-imported source.
    enum UpdateOutcome: Equatable {
        /// The script changed on the server; versions may be empty.
        case updated(from: String, to: String)
        /// The downloaded script is identical to the stored one.
        case unchanged
    }

    static let maximumScriptSize = 5 * 1024 * 1024
    private static let log = Logger(subsystem: "wow.caicai.coda", category: "custom-source")

    @Published private(set) var sources: [CustomSource] = []
    @Published private(set) var statuses: [String: Status] = [:]
    @Published private(set) var updateNotices: [String: LXScriptRuntime.UpdateNotice] = [:]

    /// Link-imported sources currently being re-downloaded, for row spinners.
    @Published private(set) var updatingIDs: Set<String> = []
    @Published private(set) var isUpdatingAll = false

    /// Last latency check of each loaded script; not stored.
    @Published private(set) var latencies: [String: Latency] = [:]

    private var measurements: [String: Task<Void, Never>] = [:]
    private var runtimes: [String: LXScriptRuntime] = [:]
    /// Finishes only once the runtime is registered, so every waiter can use it.
    private var loading: [String: (token: UUID, task: Task<LXScriptRuntime.Capabilities, Error>)] = [:]
    private let fileURL: URL

    init(fileURL: URL = CodaDirectories.applicationSupport("CustomSources").appendingPathComponent("sources.json")) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([CustomSource].self, from: data) {
            sources = stored
        }
    }

    var enabledSources: [CustomSource] { sources.filter(\.isEnabled) }
    var hasEnabledSources: Bool { sources.contains(where: \.isEnabled) }

    // MARK: - Ranking

    /// What playback knows about a script without asking it anything.
    func signals(for source: CustomSource) -> SourceRanking.Signals {
        var signals = SourceRanking.Signals(capabilities: source.capabilities, isEnabled: source.isEnabled)
        switch latencies[source.id] {
        case .measured(let milliseconds): signals.latencyMS = milliseconds
        case .failed: signals.latencyFailed = true
        case .measuring, nil: break
        }
        return signals
    }

    func rankings(for origin: MusicProvider?) -> [SourceRanking.Entry] {
        SourceRanking.rank(sources.map { (id: $0.id, signals: signals(for: $0)) }, origin: origin)
    }

    /// The script playback should ask first, from the last latency check.
    var recommendedSourceID: String? {
        rankings(for: AccountStore.shared.provider).first(where: \.isRecommended)?.id
    }

    /// True once a latency check has produced at least one number, so the list
    /// does not claim a recommendation based on nothing.
    var hasLatencyCheck: Bool {
        latencies.values.contains { if case .measured = $0 { return true } else { return false } }
    }

    /// "「name」（120ms · 无损）" for the recommended script.
    var recommendedSummary: String? {
        guard let id = recommendedSourceID, let source = sources.first(where: { $0.id == id }) else { return nil }
        var parts: [String] = []
        if case .measured(let milliseconds)? = latencies[id] { parts.append("\(milliseconds)ms") }
        if let quality = SourceRanking.qualityText(source.capabilities, origin: AccountStore.shared.provider) {
            parts.append(quality)
        }
        let detail = parts.isEmpty ? "" : "（\(parts.joined(separator: " · "))）"
        return "「\(source.name)」\(detail)"
    }

    /// Enabled scripts, best first, so a gray track is served by the fastest
    /// high-tier script instead of whichever happens to be at the top of the list.
    func rankedEnabledSources(for origin: MusicProvider?) -> [CustomSource] {
        let enabled = enabledSources
        let entries = SourceRanking.rank(enabled.map { (id: $0.id, signals: signals(for: $0)) }, origin: origin)
        var order: [String: Int] = [:]
        for (index, entry) in entries.enumerated() { order[entry.id] = index }
        return enabled.enumerated().sorted { lhs, rhs in
            (order[lhs.element.id] ?? Int.max, lhs.offset) < (order[rhs.element.id] ?? Int.max, rhs.offset)
        }.map(\.element)
    }

    // MARK: - One script

    /// Resolves a track through exactly one imported script, for the player's
    /// source switcher.
    func resolve(track: Track, quality: AudioQuality, scriptID: String) async throws -> UnblockStream {
        guard let source = sources.first(where: { $0.id == scriptID }) else { throw ImportError.notScript }
        guard source.isEnabled else { throw ImportError.notScript }
        let (runtime, capabilities) = try await runtime(for: source.id)
        return try await CustomUnblockSource.resolve(
            UnblockQuery(track: track), quality: quality,
            runtime: runtime, capabilities: capabilities,
            scriptID: source.id, scriptName: source.name)
    }

    // MARK: - Import

    /// Imports a script file; an existing source with the same name is replaced.
    @discardableResult
    func importScript(_ data: Data, fileName: String, sourceURL: String? = nil) async throws -> CustomSource {
        guard !data.isEmpty else { throw ImportError.empty }
        guard data.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw ImportError.notScript
        }
        let source = try upsert(script: text, fallbackName: (fileName as NSString).deletingPathExtension, sourceURL: sourceURL)
        _ = try? await capabilities(of: source.id)
        return source
    }

    /// Adds or replaces a source without loading it. A link import replaces the
    /// entry that came from the same address first, so a renamed script updates
    /// in place instead of showing up twice; otherwise names are matched.
    @discardableResult
    private func upsert(script text: String, fallbackName: String, sourceURL: String?,
                        isEnabled: Bool? = nil, reusingID: String? = nil) throws -> CustomSource {
        guard !text.isEmpty else { throw ImportError.empty }
        guard text.utf8.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
        guard text.contains("lx") else { throw ImportError.notScript }
        let header = Self.header(of: text)
        let name = header["name"].flatMap { $0.isEmpty ? nil : $0 } ?? (fallbackName.isEmpty ? String(localized: "未命名音源") : fallbackName)
        let trimmedName = String(name.prefix(48))
        let link = sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = sources.firstIndex { candidate in
            if let reusingID { return candidate.id == reusingID }
            if let link, !link.isEmpty, candidate.sourceURL == link { return true }
            return candidate.name == trimmedName
        }
        let source = CustomSource(
            id: existing.map { sources[$0].id } ?? UUID().uuidString,
            name: trimmedName,
            summary: String((header["description"] ?? "").prefix(200)),
            version: String((header["version"] ?? "").prefix(24)),
            author: String((header["author"] ?? "").prefix(48)),
            homepage: String((header["homepage"] ?? "").prefix(200)),
            script: text,
            sourceURL: link,
            isEnabled: isEnabled ?? existing.map { sources[$0].isEnabled } ?? true,
            importedAt: existing.map { sources[$0].importedAt } ?? Date(),
            updatedAt: (link?.isEmpty == false) ? Date() : existing.flatMap { sources[$0].updatedAt },
            capabilities: existing.flatMap { sources[$0].capabilities })
        if let existing {
            sources[existing] = source
        } else {
            sources.append(source)
        }
        unload(source.id)
        save()
        return source
    }

    // MARK: - Clipboard

    private struct Export: Codable {
        struct Item: Codable {
            let name: String?
            let script: String
            let sourceURL: String?
            let isEnabled: Bool
        }
        var format = Self.formatName
        var version = 1
        let sources: [Item]
        static let formatName = "coda.custom-sources"
    }

    /// Every source, in order, with its script and on/off state.
    func exportData() throws -> String {
        let export = Export(sources: sources.map { .init(name: $0.name, script: $0.script, sourceURL: $0.sourceURL, isEnabled: $0.isEnabled) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(export), as: UTF8.self)
    }

    /// Imports an export from `exportData`, a single script, or download links
    /// (one per line). Returns how many sources were added or replaced.
    func importData(_ text: String) async throws -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ImportError.empty }
        if let data = trimmed.data(using: .utf8),
           let export = try? JSONDecoder().decode(Export.self, from: data), export.format == Export.formatName {
            var count = 0
            for item in export.sources {
                if (try? upsert(script: item.script, fallbackName: item.name ?? "", sourceURL: item.sourceURL, isEnabled: item.isEnabled)) != nil {
                    count += 1
                }
            }
            guard count > 0 else { throw ImportError.notScript }
            Task { await loadEnabled() }
            return count
        }
        let lines = trimmed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.allSatisfy({ $0.lowercased().hasPrefix("http://") || $0.lowercased().hasPrefix("https://") }) {
            var count = 0
            var lastError: Error?
            for line in lines {
                do { _ = try await importOnline(line); count += 1 } catch { lastError = error }
            }
            if count == 0, let lastError { throw lastError }
            return count
        }
        let source = try upsert(script: trimmed, fallbackName: "", sourceURL: nil)
        _ = try? await capabilities(of: source.id)
        return 1
    }

    func importOnline(_ address: String) async throws -> CustomSource {
        let (data, url) = try await Self.download(address)
        return try await importScript(data, fileName: url.lastPathComponent, sourceURL: url.absoluteString)
    }

    /// Fetches a script over HTTP, bypassing any cached copy so an update check
    /// sees what the server currently publishes.
    ///
    /// Links arrive pasted from chats, GitHub pages and shorteners, so they are
    /// normalized first (`CustomSourceLink`); GitHub's HTML file page is turned
    /// into its raw form instead of failing to parse.
    private static func download(_ address: String) async throws -> (Data, URL) {
        guard let url = CustomSourceLink.url(address) else { throw ImportError.invalidURL }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        request.setValue("text/plain, */*", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            guard (200..<300).contains(http.statusCode) else { throw ImportError.download(http.statusCode) }
            if let type = http.mimeType?.lowercased(), type.contains("html") { throw ImportError.html }
        }
        return (data, url)
    }

    // MARK: - Online update

    /// Re-downloads one link-imported source and reloads it. Throws when the
    /// source is local, the download fails, or the fetched text is not a script.
    @discardableResult
    func update(_ id: String) async throws -> UpdateOutcome {
        guard let source = sources.first(where: { $0.id == id }) else { throw ImportError.notScript }
        guard let address = source.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty else {
            throw ImportError.missingLink
        }
        guard !updatingIDs.contains(id) else { throw ImportError.busy }
        updatingIDs.insert(id)
        defer { updatingIDs.remove(id) }

        let (data, _) = try await Self.download(address)
        guard data.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw ImportError.notScript
        }
        // Same text: nothing to replace, but reload so a script that failed
        // earlier gets a fresh attempt, and remember that it is current.
        guard text != source.script else {
            if let index = sources.firstIndex(where: { $0.id == id }) {
                sources[index].updatedAt = Date()
                save()
            }
            await reload(id)
            return .unchanged
        }
        let updated = try upsert(script: text, fallbackName: source.name, sourceURL: address,
                                 isEnabled: source.isEnabled, reusingID: id)
        _ = try? await capabilities(of: updated.id)
        return .updated(from: source.version, to: updated.version)
    }

    /// Re-downloads every link-imported source, in list order. Local scripts
    /// are skipped; one failure does not stop the rest.
    func updateAll() async -> (updated: Int, unchanged: Int, failures: [(name: String, message: String)]) {
        guard !isUpdatingAll else { return (0, 0, []) }
        isUpdatingAll = true
        defer { isUpdatingAll = false }
        var updated = 0
        var unchanged = 0
        var failures: [(name: String, message: String)] = []
        for source in sources where source.isRemote {
            do {
                switch try await update(source.id) {
                case .updated: updated += 1
                case .unchanged: unchanged += 1
                }
            } catch {
                failures.append((source.name, error.localizedDescription))
            }
        }
        return (updated, unchanged, failures)
    }

    /// Reads `@name`, `@version` and similar tags from the leading comment block.
    nonisolated static func header(of script: String) -> [String: String] {
        guard let start = script.range(of: "/*"), let end = script.range(of: "*/", range: start.upperBound..<script.endIndex),
              script[script.startIndex..<start.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return [:] }
        var fields: [String: String] = [:]
        for line in script[start.upperBound..<end.lowerBound].split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "* \t!"))
            guard trimmed.hasPrefix("@") else { continue }
            let parts = trimmed.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard let key = parts.first, fields[String(key)] == nil else { continue }
            fields[String(key)] = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        }
        return fields
    }

    // MARK: - Editing

    func setEnabled(_ id: String, _ enabled: Bool) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        sources[index].isEnabled = enabled
        if !enabled { unload(id) }
        save()
        Task { await UnblockFailureMemory.shared.removeAll() }
    }

    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        sources.move(fromOffsets: offsets, toOffset: destination)
        save()
    }

    func remove(_ id: String) {
        unload(id)
        sources.removeAll { $0.id == id }
        statuses[id] = nil
        updateNotices[id] = nil
        save()
    }

    func reload(_ id: String) async {
        unload(id)
        _ = try? await capabilities(of: id)
    }

    /// Loads every enabled script so the settings page can show what each offers.
    func loadEnabled() async {
        await withTaskGroup(of: Void.self) { group in
            for source in enabledSources where runtimes[source.id] == nil && loading[source.id] == nil {
                group.addTask { _ = try? await self.capabilities(of: source.id) }
            }
        }
    }

    // MARK: - Latency

    var isMeasuringLatency: Bool { latencies.values.contains(.measuring) }

    /// Measures every enabled script. Only runs when the user asks: each check
    /// is a real request, which some services count against a quota.
    func measureLatencies() {
        for source in enabledSources { measureLatency(source.id) }
    }

    @discardableResult
    func measureLatency(_ id: String) -> Task<Void, Never>? {
        if let running = measurements[id] { return running }
        guard sources.contains(where: { $0.id == id && $0.isEnabled }) else { return nil }
        latencies[id] = .measuring
        let task = Task {
            let result: Latency
            do {
                let (runtime, capabilities) = try await runtime(for: id)
                result = .measured(milliseconds: try await CustomUnblockSource.measureLatency(runtime: runtime, capabilities: capabilities))
            } catch {
                result = .failed(PlaybackFailure.describe(error))
            }
            // Cancelled when the script was unloaded, so the result is stale.
            guard !Task.isCancelled else { return }
            measurements[id] = nil
            latencies[id] = result
        }
        measurements[id] = task
        return task
    }

    // MARK: - Runtimes

    /// The loaded runtime and its declared platforms, loading the script on first use.
    func runtime(for id: String) async throws -> (LXScriptRuntime, LXScriptRuntime.Capabilities) {
        let capabilities = try await capabilities(of: id)
        guard let runtime = runtimes[id] else { throw LXScriptRuntime.RuntimeError.notLoaded }
        return (runtime, capabilities)
    }

    @discardableResult
    private func capabilities(of id: String) async throws -> LXScriptRuntime.Capabilities {
        if let pending = loading[id] { return try await pending.task.value }
        guard let source = sources.first(where: { $0.id == id }) else { throw LXScriptRuntime.RuntimeError.notLoaded }
        if runtimes[id] != nil { return source.capabilities ?? [:] }

        let runtime = LXScriptRuntime(name: source.name)
        runtime.onUpdateNotice = { [weak self] notice in
            Task { @MainActor in self?.updateNotices[id] = notice }
        }
        statuses[id] = .loading
        let token = UUID()
        let task = Task { try await self.load(source, into: runtime, token: token) }
        loading[id] = (token, task)
        return try await task.value
    }

    private func load(_ source: CustomSource, into runtime: LXScriptRuntime, token: UUID) async throws -> LXScriptRuntime.Capabilities {
        let id = source.id
        do {
            let capabilities = try await runtime.load(script: source.script, info: source.info)
            // A newer import, reload or removal replaced this load while it ran.
            guard loading[id]?.token == token else { throw LXScriptRuntime.RuntimeError.notLoaded }
            loading[id] = nil
            runtimes[id] = runtime
            statuses[id] = capabilities.isEmpty ? .failed(String(localized: "脚本没有声明可用的平台")) : .ready
            if let index = sources.firstIndex(where: { $0.id == id }), sources[index].capabilities != capabilities {
                sources[index].capabilities = capabilities
                save()
            }
            return capabilities
        } catch {
            runtime.close()
            if loading[id]?.token == token {
                loading[id] = nil
                statuses[id] = .failed(error.localizedDescription)
            }
            Self.log.error("load script=\(source.name, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private func unload(_ id: String) {
        measurements.removeValue(forKey: id)?.cancel()
        latencies[id] = nil
        loading[id]?.task.cancel()
        loading[id] = nil
        runtimes.removeValue(forKey: id)?.close()
        statuses[id] = .idle
        updateNotices[id] = nil
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(sources)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Self.log.error("save error=\(error.localizedDescription, privacy: .public)")
        }
    }
}

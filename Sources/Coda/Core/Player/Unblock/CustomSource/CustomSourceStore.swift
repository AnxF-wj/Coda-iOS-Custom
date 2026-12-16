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

private struct CustomSourceExport: Codable {
    struct Item: Codable {
        let name: String?
        let script: String
        let sourceURL: String?
        let isEnabled: Bool
    }
    var format = CustomSourceExport.formatName
    var version = 1
    let sources: [Item]
    static let formatName = "coda.custom-sources"
}

private enum CustomSourceIncoming: Sendable {
    case link(name: String?, address: String)
    case script(name: String?, text: String, sourceURL: String?, isEnabled: Bool?)
}

/// One source that failed during a batch import or update.
struct BatchFailureInfo: LocalizedError, Sendable, Equatable {
    let name: String
    let reason: String
    var errorDescription: String? { reason }
}

struct BatchImportResult: Sendable, Equatable {
    let added: Int
    let replaced: Int
    let failures: [BatchFailureInfo]
    var succeeded: Int { added + replaced }
}

struct BatchImportError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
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
    enum UpdateOutcome: Equatable, Sendable {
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

    /// Evaluating an obfuscated script can hold tens of megabytes in
    /// JavaScriptCore. Loading every imported source at once (or four batched
    /// reloads at once) exhausted memory and got the app killed by the system.
    /// Scripts are evaluated at most two at a time; the rest wait in FIFO order.
    private static let maxConcurrentLoads = 2
    private var activeLoads = 0
    private var loadWaiters: [(token: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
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
        guard let text = Self.decodeText(data), Self.looksLikeScript(text) else {
            throw ImportError.notScript
        }
        let result = try upsert(script: text, fallbackName: (fileName as NSString).deletingPathExtension,
                                sourceURL: sourceURL)
        _ = try? await capabilities(of: result.source.id)
        return result.source
    }

    /// Adds or replaces a source without loading it. A link import replaces the
    /// entry that came from the same address first, so a renamed script updates
    /// in place instead of showing up twice; otherwise names are matched.
    @discardableResult
    private func upsert(script text: String, fallbackName: String, sourceURL: String?,
                        isEnabled: Bool? = nil, reusingID: String? = nil) throws -> (source: CustomSource, isNew: Bool) {
        guard !text.isEmpty else { throw ImportError.empty }
        guard text.utf8.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
        guard Self.looksLikeScript(text) else { throw ImportError.notScript }
        let header = Self.header(of: text)
        let name = header["name"].flatMap { $0.isEmpty ? nil : $0 } ?? (fallbackName.isEmpty ? String(localized: "未命名音源") : fallbackName)
        let trimmedName = String(name.prefix(48))
        let link = sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = sources.firstIndex { candidate in
            if let reusingID { return candidate.id == reusingID }
            if let link, !link.isEmpty, candidate.sourceURL == link { return true }
            return candidate.name == trimmedName
        }
        let canonicalLink = link.flatMap { CustomSourceLink.url($0)?.absoluteString } ?? link
        let source = CustomSource(
            id: existing.map { sources[$0].id } ?? UUID().uuidString,
            name: trimmedName,
            summary: String((header["description"] ?? "").prefix(200)),
            version: String((header["version"] ?? "").prefix(24)),
            author: String((header["author"] ?? "").prefix(48)),
            homepage: String((header["homepage"] ?? "").prefix(200)),
            script: text,
            sourceURL: canonicalLink,
            isEnabled: isEnabled ?? existing.map { sources[$0].isEnabled } ?? true,
            importedAt: existing.map { sources[$0].importedAt } ?? Date(),
            updatedAt: (canonicalLink?.isEmpty == false) ? Date() : existing.flatMap { sources[$0].updatedAt },
            capabilities: existing.flatMap { sources[$0].capabilities })
        let isNew = existing == nil
        if let existing {
            sources[existing] = source
        } else {
            sources.append(source)
        }
        unload(source.id)
        save()
        return (source, isNew)
    }

    // MARK: - Clipboard

    /// Every source, in order, with its script and on/off state.
    func exportData() throws -> String {
        let export = CustomSourceExport(sources: sources.map { .init(name: $0.name, script: $0.script, sourceURL: $0.sourceURL, isEnabled: $0.isEnabled) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(export), as: UTF8.self)
    }

    /// Imports an export from `exportData`, a single script, or download links
    /// (one per line). Returns how many sources were added or replaced.
    func importData(_ text: String) async throws -> Int {
        let result = try await importBatch(text)
        return result.succeeded
    }

    // MARK: - Batch import

    /// Imports every link, script or export found in `text`. Links are fetched
    /// four at a time (each with GitHub mirrors as fallback) and applied on the
    /// main actor as they finish; scripts are stored immediately. Returns how
    /// many entries were added or replaced, plus each item that failed.
    func importBatch(_ text: String,
                     progress: ((_ done: Int, _ total: Int, _ current: String) -> Void)? = nil) async throws -> BatchImportResult {
        let items = try Self.parseBatch(text)
        guard !items.isEmpty else { throw ImportError.notScript }
        progress?(0, items.count, "")

        var added = 0
        var replaced = 0
        var failures: [BatchFailureInfo] = []
        var processed = 0
        var index = 0
        while index < items.count {
            try Task.checkCancellation()
            let end = min(index + 4, items.count)
            let slice = Array(items[index..<end])

            // Download this chunk's links in parallel before touching state.
            var downloads: [Int: Result<(Data, URL), BatchFailureInfo>] = [:] 
            await withTaskGroup(of: (Int, Result<(Data, URL), BatchFailureInfo>).self) { group in
                for (offset, item) in slice.enumerated() {
                    guard case .link(_, let address) = item else { continue }
                    group.addTask {
                        do {
                            let fetched = try await Self.download(address)
                            return (offset, .success((fetched.data, fetched.url)))
                        } catch {
                            return (offset, .failure(BatchFailureInfo(name: address, reason: error.localizedDescription)))
                        }
                    }
                }
                for await (offset, outcome) in group { downloads[offset] = outcome }
            }

            for (offset, item) in slice.enumerated() {
                let displayName = Self.batchName(for: item)
                defer {
                    processed += 1
                    progress?(processed, items.count, displayName)
                }
                switch item {
                case .script(let name, let script, let link, let isEnabled):
                    do {
                        guard Self.looksLikeScript(script) else { throw ImportError.notScript }
                        let result = try upsert(script: script, fallbackName: name ?? "", sourceURL: link, isEnabled: isEnabled)
                        if result.isNew { added += 1 } else { replaced += 1 }
                    } catch {
                        failures.append(BatchFailureInfo(name: displayName.isEmpty ? String(localized: "脚本") : displayName,
                                                         reason: error.localizedDescription))
                    }
                case .link:
                    switch downloads[offset] {
                    case .success(let (data, url)):
                        do {
                            guard data.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
                            guard let script = Self.decodeText(data), Self.looksLikeScript(script) else {
                                throw ImportError.notScript
                            }
                            let result = try upsert(script: script,
                                                    fallbackName: url.deletingPathExtension().lastPathComponent,
                                                    sourceURL: url.absoluteString)
                            if result.isNew { added += 1 } else { replaced += 1 }
                        } catch {
                            failures.append(BatchFailureInfo(name: displayName.isEmpty ? url.lastPathComponent : displayName,
                                                             reason: error.localizedDescription))
                        }
                    case .failure(let failure):
                        failures.append(BatchFailureInfo(name: displayName.isEmpty ? failure.name : displayName,
                                                         reason: failure.reason))
                    case nil:
                        failures.append(BatchFailureInfo(name: displayName, reason: String(localized: "下载失败")))
                    }
                }
            }
            index = end
        }
        if added + replaced > 0 {
            Task { await self.loadEnabled() }
        }
        if added + replaced == 0, let first = failures.first {
            let message: String
            if failures.count == 1 {
                message = "\(first.name)：\(first.reason)"
            } else {
                let details = failures.prefix(3).map { "\($0.name)：\($0.reason)" }.joined(separator: "；")
                message = String(localized: "\(failures.count) 个音源导入失败：") + details
            }
            throw BatchImportError(message: message)
        }
        return BatchImportResult(added: added, replaced: replaced, failures: failures)
    }

    private nonisolated static func batchName(for item: CustomSourceIncoming) -> String {
        switch item {
        case .link(let name, let address):
            if let name, !name.isEmpty { return name }
            return CustomSourceLink.url(address)?.lastPathComponent ?? address
        case .script(let name, let text, _, _):
            if let name, !name.isEmpty { return name }
            return Self.header(of: text)["name"] ?? ""
        }
    }

    /// Reads batch input: a Coda export, a manifest JSON, URLs (one per line,
    /// optionally with names) or one or more pasted scripts.
    private nonisolated static func parseBatch(_ text: String) throws -> [CustomSourceIncoming] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ImportError.empty }
        guard let data = trimmed.data(using: .utf8) else { throw ImportError.notScript }

        if let export = try? JSONDecoder().decode(CustomSourceExport.self, from: data), export.format == CustomSourceExport.formatName {
            let items: [CustomSourceIncoming] = export.sources.map {
                .script(name: $0.name, text: $0.script, sourceURL: $0.sourceURL, isEnabled: $0.isEnabled)
            }
            guard !items.isEmpty else { throw ImportError.notScript }
            return items
        }
        if let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let items = Self.incoming(fromJSON: json), !items.isEmpty {
            return items
        }
        // Pasted scripts contain URLs of their own, so recognize script text
        // before extracting links line by line.
        if looksLikeScript(trimmed) {
            let scripts = Self.splitScripts(trimmed)
            guard !scripts.isEmpty else { throw ImportError.notScript }
            return scripts.map { .script(name: nil, text: $0, sourceURL: nil, isEnabled: nil) }
        }

        var items: [CustomSourceIncoming] = []
        let regex = try? NSRegularExpression(pattern: #"https?://[^\s"'<>\(\)\[\]\{\}（）【】《》，。；、]+"#)
        for rawLine in trimmed.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//"), let regex else { continue }
            let ns = line as NSString
            for match in regex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                guard let range = Range(match.range, in: line) else { continue }
                var address = String(line[range])
                while let last = address.last, "\"'`”’>」》。，,；;）)]】".contains(last) { address.removeLast() }
                guard !address.isEmpty else { continue }
                var name: String? = nil
                let before = String(line[..<range.lowerBound])
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \t-:：|·•*[]()（）<>`\"'"))
                if !before.isEmpty, before.count <= 32, !before.lowercased().contains("http") {
                    name = before
                }
                items.append(.link(name: name, address: address))
            }
        }
        guard !items.isEmpty else { throw ImportError.notScript }
        return items
    }

    private nonisolated static func incoming(fromJSON json: Any) -> [CustomSourceIncoming]? {
        if let array = json as? [Any] {
            let items = array.compactMap { Self.incomingItem(fromJSON: $0) }
            return items.isEmpty ? nil : items
        }
        if let object = json as? [String: Any] {
            if let array = object["sources"] as? [Any] {
                let items = array.compactMap { Self.incomingItem(fromJSON: $0) }
                if !items.isEmpty { return items }
            }
            if let single = Self.incomingItem(fromJSON: object) { return [single] }
        }
        return nil
    }

    private nonisolated static func incomingItem(fromJSON item: Any) -> CustomSourceIncoming? {
        if let string = item as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("http") { return .link(name: nil, address: trimmed) }
            if looksLikeScript(trimmed) { return .script(name: nil, text: trimmed, sourceURL: nil, isEnabled: nil) }
            return nil
        }
        guard let object = item as? [String: Any] else { return nil }
        let name = (object["name"] as? String)?.trimmingCharacters(in: .whitespaces)
        if let script = (object["script"] as? String) ?? (object["js"] as? String) ?? (object["content"] as? String),
           looksLikeScript(script) {
            let link = (object["sourceURL"] as? String) ?? (object["url"] as? String)
            return .script(name: name, text: script, sourceURL: link, isEnabled: object["isEnabled"] as? Bool)
        }
        if let address = (object["url"] as? String) ?? (object["link"] as? String) ?? (object["sourceURL"] as? String) {
            return .link(name: name, address: address)
        }
        return nil
    }

    /// Splits pasted text into individual scripts when it carries several
    /// `@name` headers (e.g. a file with multiple sources concatenated).
    private nonisolated static func splitScripts(_ text: String) -> [String] {
        let lines = text.components(separatedBy: "\n")
        var starts: [Int] = []
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("/*") else { continue }
            let lookahead = lines[index..<min(index + 14, lines.count)].joined(separator: "\n")
            guard let end = lookahead.range(of: "*/") else { continue }
            if String(lookahead[..<end.lowerBound]).contains("@name") { starts.append(index) }
        }
        guard starts.count > 1 else { return looksLikeScript(text) ? [text] : [] }
        var chunks: [String] = []
        for (offset, start) in starts.enumerated() {
            let end = offset + 1 < starts.count ? starts[offset + 1] : lines.count
            let chunk = lines[start..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty, looksLikeScript(chunk) { chunks.append(chunk) }
        }
        return chunks
    }

    /// Whether a text is an LX Music source rather than an error page or random
    /// JS: every source touches `lx` and registers at least one hook.
    nonisolated static func looksLikeScript(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let head = text.prefix(1024).lowercased()
        if head.contains("<!doctype html") || head.contains("<html") { return false }
        // Some sources are obfuscated and never spell `lx` literally, so the
        // leading `@name` header counts too; error pages and plain text have
        // neither a header nor any of the host hooks.
        if let name = header(of: text)["name"], !name.isEmpty { return true }
        return text.contains("EVENT_NAMES") || text.contains("musicUrl") || text.contains("lx.on")
            || text.contains("lx.send") || text.contains("globalThis.lx") || text.contains("send(")
    }

    nonisolated static func decodeText(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]), let text = String(data: data.dropFirst(3), encoding: .utf8) {
            return text
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .utf16) { return text }
        return nil
    }

    func importOnline(_ address: String) async throws -> CustomSource {
        let (data, url) = try await Self.download(address)
        return try await importScript(data, fileName: url.lastPathComponent, sourceURL: url.absoluteString)
    }

    /// Whether an address is already stored as a source (canonical comparison).
    func containsSource(url address: String) -> Bool {
        guard let normalized = CustomSourceLink.url(address)?.absoluteString else { return false }
        return sources.contains { $0.sourceURL == normalized || $0.sourceURL == address }
    }

    /// Fetches a script over HTTP, bypassing any cached copy so an update check
    /// sees what the server currently publishes.
    ///
    /// Links arrive pasted from chats, GitHub pages, proxy sites and shorteners,
    /// so they are normalized first (`CustomSourceLink`). If the canonical host
    /// cannot be reached (raw.githubusercontent.com is blocked in some regions)
    /// each mirror is tried in turn; the returned URL stays canonical so the
    /// stored link does not change with whichever mirror answered.
    nonisolated static func download(_ address: String) async throws -> (data: Data, url: URL) {
        guard let canonical = CustomSourceLink.url(address) else { throw ImportError.invalidURL }
        var candidates = [canonical] + CustomSourceLink.mirrors(for: canonical)
        if candidates.isEmpty { candidates = [canonical] }
        var lastError: Error?
        for candidate in candidates {
            do {
                let data = try await Self.fetch(candidate, timeout: 8, attempts: candidates.count == 1 ? 2 : 1)
                return (data, canonical)
            } catch {
                lastError = error
            }
        }
        throw lastError ?? ImportError.invalidURL
    }

    private nonisolated static func fetch(_ url: URL, timeout: TimeInterval, attempts: Int) async throws -> Data {
        var lastError: Error = ImportError.invalidURL
        for attempt in 0..<max(1, attempts) {
            do {
                var request = URLRequest(url: url, timeoutInterval: timeout)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                                 forHTTPHeaderField: "User-Agent")
                request.setValue("text/plain, application/javascript, */*", forHTTPHeaderField: "Accept")
                request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw ImportError.invalidURL }
                guard (200..<300).contains(http.statusCode) else { throw ImportError.download(http.statusCode) }
                guard !data.isEmpty else { throw ImportError.empty }
                if let type = http.mimeType?.lowercased(), type.contains("html") { throw ImportError.html }
                if let prefix = Self.decodeText(data)?.prefix(512) {
                    let head = prefix.lowercased()
                    if head.contains("<!doctype html") || head.contains("<html") { throw ImportError.html }
                }
                return data
            } catch let error as ImportError {
                lastError = error
                if case .download(let status) = error, (400..<500).contains(status), status != 408, status != 429 { break }
                if case .html = error { break }
                if case .empty = error { break }
            } catch {
                lastError = error
            }
            if attempt + 1 < attempts { try? await Task.sleep(nanoseconds: 250_000_000) }
        }
        throw lastError
    }

    // MARK: - Online update

    /// Re-downloads a source and reloads it. Throws when the source is local,
    /// the download fails, or the fetched text is not a script.
    /// `eagerLoad` is false for bulk updates: the new script is stored and
    /// loaded the next time it is needed (playback or latency check), so a
    /// batch update does not evaluate every script it just downloaded.
    @discardableResult
    func update(_ id: String, eagerLoad: Bool = true) async throws -> UpdateOutcome {
        guard let source = sources.first(where: { $0.id == id }) else { throw ImportError.notScript }
        guard let address = source.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty else {
            throw ImportError.missingLink
        }
        guard !updatingIDs.contains(id) else { throw ImportError.busy }
        updatingIDs.insert(id)
        defer { updatingIDs.remove(id) }

        let (data, canonical) = try await Self.download(address)
        guard data.count <= Self.maximumScriptSize else { throw ImportError.tooLarge }
        guard let text = Self.decodeText(data), Self.looksLikeScript(text) else {
            throw ImportError.notScript
        }
        // The stored link may be an old proxy form; remember the canonical one
        // so the next update does not have to unwrap it again.
        let canonicalAddress = canonical.absoluteString
        // Same text: nothing to replace, but reload so a script that failed
        // earlier gets a fresh attempt, and remember that it is current.
        guard text != source.script else {
            if let index = sources.firstIndex(where: { $0.id == id }) {
                sources[index].updatedAt = Date()
                if sources[index].sourceURL != canonicalAddress { sources[index].sourceURL = canonicalAddress }
                save()
            }
            if eagerLoad { await reload(id) }
            return .unchanged
        }
        let updated = try upsert(script: text, fallbackName: source.name, sourceURL: canonicalAddress,
                                 isEnabled: source.isEnabled, reusingID: id).source
        if eagerLoad {
            _ = try? await capabilities(of: updated.id)
        } else {
            statuses[updated.id] = .idle
        }
        return .updated(from: source.version, to: updated.version)
    }

    /// Re-downloads every link-imported source, two at a time. Local scripts
    /// are skipped; one failure does not stop the rest. Scripts are not
    /// evaluated here, keeping memory flat even with dozens of sources.
    func updateAll() async -> (updated: Int, unchanged: Int, failures: [(name: String, message: String)]) {
        guard !isUpdatingAll else { return (0, 0, []) }
        isUpdatingAll = true
        defer { isUpdatingAll = false }
        let remote = sources.filter(\.isRemote)
        var updated = 0
        var unchanged = 0
        var failures: [(name: String, message: String)] = []
        var index = 0
        while index < remote.count {
            try? Task.checkCancellation()
            let end = min(index + 2, remote.count)
            let chunk = Array(remote[index..<end])
            let outcomes = await withTaskGroup(of: (String, Result<UpdateOutcome, BatchFailureInfo>).self) { group in
                for source in chunk {
                    let id = source.id
                    let name = source.name
                    group.addTask { @MainActor in
                        do { return (name, .success(try await self.update(id, eagerLoad: false))) }
                        catch { return (name, .failure(BatchFailureInfo(name: name, reason: error.localizedDescription))) }
                    }
                }
                var collected: [(String, Result<UpdateOutcome, BatchFailureInfo>)] = []
                for await outcome in group { collected.append(outcome) }
                return collected
            }
            for (name, result) in outcomes {
                switch result {
                case .success(.updated): updated += 1
                case .success(.unchanged): unchanged += 1
                case .failure(let failure): failures.append((name, failure.reason))
                }
            }
            index = end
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

    /// Warms up only the first couple of enabled scripts; every other script
    /// is loaded on demand (playback, latency check or the row's context menu).
    /// Eagerly evaluating all of them at once is what exhausted memory when
    /// many recommended sources had been batch-imported.
    func loadEnabled() async {
        let pending = enabledSources.filter { runtimes[$0.id] == nil && loading[$0.id] == nil }
        guard !pending.isEmpty else { return }
        let warmup = pending.prefix(2)
        await withTaskGroup(of: Void.self) { group in
            for source in warmup {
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

    // MARK: - Load slot gate

    /// FIFO limit for concurrent script evaluations. Runs on the main actor,
    /// like the store, so no extra locking is needed.
    private func acquireLoadSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeLoads < Self.maxConcurrentLoads {
            activeLoads += 1
            return true
        }
        let token = UUID()
        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                loadWaiters.append((token, continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelLoadWaiter(token) }
        }
        if granted {
            if Task.isCancelled {
                releaseLoadSlot()
                return false
            }
            return true
        }
        return false
    }

    private func releaseLoadSlot() {
        activeLoads = max(0, activeLoads - 1)
        while activeLoads < Self.maxConcurrentLoads, !loadWaiters.isEmpty {
            let waiter = loadWaiters.removeFirst()
            activeLoads += 1
            waiter.continuation.resume(returning: true)
        }
    }

    private func cancelLoadWaiter(_ token: UUID) {
        guard let index = loadWaiters.firstIndex(where: { $0.token == token }) else { return }
        let waiter = loadWaiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }

    private func load(_ source: CustomSource, into runtime: LXScriptRuntime, token: UUID) async throws -> LXScriptRuntime.Capabilities {
        let id = source.id
        guard await acquireLoadSlot() else {
            runtime.close()
            if loading[id]?.token == token {
                loading[id] = nil
                statuses[id] = .idle
            }
            throw CancellationError()
        }
        defer { releaseLoadSlot() }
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
                if error is CancellationError || Task.isCancelled {
                    statuses[id] = .idle
                } else {
                    statuses[id] = .failed(error.localizedDescription)
                }
            }
            if !(error is CancellationError) && !Task.isCancelled {
                Self.log.error("load script=\(source.name, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            }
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

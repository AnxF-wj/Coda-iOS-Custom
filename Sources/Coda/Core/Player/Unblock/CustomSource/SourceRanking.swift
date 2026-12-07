import Foundation

/// Orders imported scripts the way playback and the "recommended" badge want
/// them: a script that can serve the track's own platform and offers a high
/// tier first; a fast answer counts, but not enough to make a 128k source beat
/// a lossless one; a script that already failed, or cannot serve this platform
/// at all, sinks to the bottom.
///
/// Everything here is a pure function of what Coda already knows — declared
/// platforms/tiers and the last latency check — so it never sends a request.
enum SourceRanking {
    struct Signals: Equatable, Sendable {
        var capabilities: [String: [String]]?
        var latencyMS: Int?
        var latencyFailed = false
        var isEnabled = true
    }

    struct Entry: Identifiable, Equatable, Sendable {
        let id: String
        let score: Int
        /// The best entry that is neither failed nor disabled.
        var isRecommended = false
    }

    /// Quality carries more weight than latency, but a source that answers in
    /// seconds loses to a responsive one that is one tier lower.
    private static let tierWeight = 550
    private static let supportsOriginBonus = 800
    private static let unknownTierAssumption = 2   // 320k-class when nothing is known
    private static let latencyWindowMS = 3000
    private static let latencyWeight = 900

    /// LX platform tokens, matching `CustomUnblockSource.searchablePlatforms`.
    static func platformToken(_ provider: MusicProvider) -> String? {
        switch provider {
        case .netease: return "wy"
        case .qq: return "tx"
        case .kugou: return "kg"
        case .bodian: return "kw"
        case .qishui: return nil
        }
    }

    static func score(_ signals: Signals, origin: MusicProvider?) -> Int {
        var score = 0
        if !signals.isEnabled { score -= 10_000 }
        if signals.latencyFailed { score -= 5_000 }
        let originToken = origin.flatMap { platformToken($0) }
        if let capabilities = signals.capabilities {
            if let originToken {
                // A script that does not declare the track's platform can only
                // serve it through Coda's fallback search, which often misses.
                if capabilities[originToken] == nil { score -= 4_000 } else { score += supportsOriginBonus }
            }
            score += (bestTier(capabilities) ?? unknownTierAssumption) * tierWeight
        } else {
            score += unknownTierAssumption * tierWeight
            if originToken != nil { score += supportsOriginBonus / 2 }
        }
        if signals.latencyFailed {
            return score
        }
        if let latency = signals.latencyMS {
            let credit = max(0, latencyWindowMS - max(0, latency))
            score += credit * latencyWeight / latencyWindowMS
        } else {
            score += latencyWeight / 2
        }
        return score
    }

    /// Highest tier index (128k = 1 … flac24bit = 4) across every platform.
    static func bestTier(_ capabilities: [String: [String]]) -> Int? {
        capabilities.values.compactMap { tokens in
            tokens.compactMap { CustomUnblockSource.tokenOrder.firstIndex(of: $0) }.max()
        }.max().map { $0 + 1 }
    }

    /// The highest tier a script declares for one platform, as a readable name.
    static func qualityText(_ capabilities: [String: [String]]?, origin: MusicProvider?) -> String? {
        guard let capabilities else { return nil }
        let token: String?
        if let originToken = origin.flatMap({ platformToken($0) }), let declared = capabilities[originToken] {
            token = Self.highestToken(declared)
        } else {
            token = capabilities.values.compactMap { Self.highestToken($0) }.max { lhs, rhs in
                (CustomUnblockSource.tokenOrder.firstIndex(of: lhs) ?? 0)
                    < (CustomUnblockSource.tokenOrder.firstIndex(of: rhs) ?? 0)
            }
        }
        return token.map { Self.title($0) }
    }

    private static func highestToken(_ tokens: [String]) -> String? {
        tokens.max { lhs, rhs in
            (CustomUnblockSource.tokenOrder.firstIndex(of: lhs) ?? -1)
                < (CustomUnblockSource.tokenOrder.firstIndex(of: rhs) ?? -1)
        }
    }

    static func title(_ token: String) -> String {
        switch token {
        case "flac24bit": return String(localized: "Hi-Res 无损")
        case "flac": return String(localized: "无损")
        case "320k": return String(localized: "320k")
        case "128k": return String(localized: "128k")
        default: return token
        }
    }

    /// Longest first, ties keep their original order, and the best usable
    /// entry is flagged once.
    static func rank(_ items: [(id: String, signals: Signals)], origin: MusicProvider?) -> [Entry] {
        let scored = items.enumerated().map { index, item in
            (index: index, entry: Entry(id: item.id, score: score(item.signals, origin: origin)))
        }
        let ordered = scored.sorted { lhs, rhs in
            lhs.entry.score == rhs.entry.score ? lhs.index < rhs.index : lhs.entry.score > rhs.entry.score
        }.map(\.entry)
        guard var best = ordered.first else { return [] }
        // The top entry is only a recommendation when it can actually play.
        if best.score > -1_000 {
            best.isRecommended = true
            return [best] + ordered.dropFirst()
        }
        return ordered
    }
}

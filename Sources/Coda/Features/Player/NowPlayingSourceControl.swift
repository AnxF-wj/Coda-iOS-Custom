#if os(iOS)
import SwiftUI

/// The player's source chip: names what is serving the track and, on tap, lists
/// the imported scripts with their latency and top tier so another one can be
/// chosen without leaving the player.
///
/// The first entry is the script Coda would pick by itself — fastest, highest
/// tier first — so "自动" is always one tap away from whatever is playing.
struct NowPlayingSourceControl: View {
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var store = CustomSourceStore.shared

    private var origin: MusicProvider {
        guard let track = player.currentTrack else { return AccountStore.shared.provider }
        return track.platformSong.flatMap { MusicProvider(rawValue: $0.source.rawValue) } ?? AccountStore.shared.provider
    }

    private var ranked: [CustomSource] { store.rankedEnabledSources(for: origin) }

    private var recommended: CustomSource? {
        guard let id = store.rankings(for: origin).first(where: \.isRecommended)?.id else { return nil }
        return store.sources.first { $0.id == id }
    }

    private var currentName: String {
        if let id = player.currentCustomSourceID,
           let source = store.sources.first(where: { $0.id == id }) {
            return source.name
        }
        return player.unblockSource ?? String(localized: "官方")
    }

    var body: some View {
        if store.hasEnabledSources || player.currentUnblockSourceID != nil {
            Menu {
                menuContents
            } label: {
                chip
            }
            .buttonStyle(.plain)
            .disabled(player.currentTrack == nil || player.isSwitchingSource)
            .accessibilityLabel("切换音源")
            .accessibilityValue(currentName)
            .accessibilityHint("从自定义音源中选择，按延迟与音质推荐")
            .compatFixedMenuOrder()
        }
    }

    private var chip: some View {
        HStack(spacing: 4) {
            if player.isSwitchingSource {
                ProgressView().controlSize(.mini).tint(.white)
            } else {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 9, weight: .semibold))
                Text(currentName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 92)
            }
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(.white.opacity(0.70))
        .padding(.horizontal, 7)
        .frame(height: 21)
        .overlay {
            Capsule().strokeBorder(.white.opacity(0.28), lineWidth: 0.75)
        }
        .frame(height: 24)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var menuContents: some View {
        Section("当前音源") {
            Button {
                Task { await player.switchUnblockSource(to: nil) }
            } label: {
                Label(recommended.map { String(localized: "自动（推荐「\($0.name)」）") }
                      ?? String(localized: "自动（按延迟与音质）"),
                      systemImage: "wand.and.stars")
            }
        }
        Section("自定义音源") {
            if ranked.isEmpty {
                Text("没有启用的自定义音源")
            }
            ForEach(ranked, id: \.id) { source in
                Button {
                    Task { await player.switchUnblockSource(to: source.id) }
                } label: {
                    if player.currentCustomSourceID == source.id {
                        Label(title(for: source), systemImage: "checkmark")
                    } else {
                        Text(title(for: source))
                    }
                }
            }
        }
    }

    /// "音源名 · 120ms · 无损", with the recommendation marked once.
    private func title(for source: CustomSource) -> String {
        var parts = [source.name]
        if let milliseconds = latency(of: source) { parts.append("\(milliseconds)ms") }
        if let quality = SourceRanking.qualityText(source.capabilities, origin: origin) {
            parts.append(quality)
        }
        if store.rankings(for: origin).first(where: { $0.id == source.id })?.isRecommended == true {
            parts.append(String(localized: "推荐"))
        }
        return parts.joined(separator: " · ")
    }

    private func latency(of source: CustomSource) -> Int? {
        if case .measured(let milliseconds) = store.latencies[source.id] { return milliseconds }
        return nil
    }
}
#endif

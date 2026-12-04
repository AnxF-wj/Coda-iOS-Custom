import SwiftUI

/// The platforms whose charts the 排行榜 page can show, in Coda's order.
/// 波点 keeps its own home feed and is not part of the four chart tabs.
enum ChartPlatform {
    static let providers: [MusicProvider] = [.netease, .qq, .kugou, .qishui]

    /// Compact names for the chips, since the full names do not fit four across.
    static func shortName(_ provider: MusicProvider) -> String {
        switch provider {
        case .netease: return "网易云"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗"
        case .qishui: return "汽水"
        case .bodian: return "波点"
        }
    }
}

/// The four-platform switch above the chart grid. Selecting a platform switches
/// the whole app to it — charts, playback resolution and the library all belong
/// to the active platform, so viewing another platform's chart under the old
/// account would not be playable.
struct ToplistPlatformBar: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var manager = MusicAccountManager.shared
    let onSelect: (MusicProvider) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.small) {
                    ForEach(ChartPlatform.providers) { provider in
                        chip(provider)
                    }
                }
                .padding(.vertical, 2)
            }
            Text("切换平台会同时切换当前账号，首页与资料库随之更新")
                .font(Theme.Typography.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func chip(_ provider: MusicProvider) -> some View {
        let isCurrent = account.provider == provider
        return Button {
            guard !isCurrent else { return }
            onSelect(provider)
        } label: {
            HStack(spacing: 6) {
                Text(ChartPlatform.shortName(provider))
            }
            .frame(minHeight: 34)
        }
        .buttonStyle(ChipButtonStyle(isSelected: isCurrent))
        .disabled(manager.isSwitching)
        .accessibilityLabel("\(provider.name)榜单")
        .accessibilityValue(isCurrent ? Text("当前平台") : Text(""))
    }
}

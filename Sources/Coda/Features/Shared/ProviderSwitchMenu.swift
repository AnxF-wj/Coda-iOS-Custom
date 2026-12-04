import SwiftUI

#if os(iOS)
/// The 推荐 page's quick platform switcher: a small collapsed chip in the
/// navigation bar's leading corner. It stays out of the way — just the current
/// platform's short name and a chevron — until tapped, which opens the menu of
/// every environment Coda can browse.
///
/// Switching here is the same flow as the sidebar: the account, the home feed,
/// the library and playback resolution all move to the chosen platform, so a
/// song never plays through another platform's session.
struct ProviderSwitchMenu: View {
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var manager = MusicAccountManager.shared
    private var phoneLayout = PhonePageLayout()
    @State private var pending: MusicProvider?

    @ViewBuilder
    var body: some View {
        if phoneLayout.isEnabled {
            Menu {
                Section("切换音乐环境") {
                    ForEach(MusicProvider.allCases) { provider in
                        Button {
                            select(provider)
                        } label: {
                            if provider == account.provider {
                                Label(provider.name, systemImage: "checkmark")
                            } else {
                                Text(provider.name)
                            }
                        }
                        .disabled(manager.isSwitching)
                    }
                }
            } label: {
                chip
            }
            .disabled(manager.isSwitching)
            .accessibilityLabel("切换音乐平台")
            .accessibilityValue(Text(account.provider.name))
        }
    }

    private var chip: some View {
        HStack(spacing: 3) {
            if manager.isSwitching || pending != nil {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Text(ChartPlatform.shortName(account.provider))
                    .font(.caption.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9)
        .frame(minHeight: 28)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
        .contentShape(Capsule())
    }

    private func select(_ provider: MusicProvider) {
        guard provider != account.provider, !manager.isSwitching else { return }
        pending = provider
        Task { @MainActor in
            defer { pending = nil }
            do {
                try await manager.selectProvider(provider)
                // Confirm in place: the chip already shows the new name, and a
                // toast keeps the change visible if the feed swaps underneath.
                ToastCenter.shared.show(
                    String(localized: "已切换到\(provider.name)")
                )
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }
}
#endif

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    @Environment(\.openDestination) private var openDestination
    @StateObject private var storageModel = StorageSpaceModel()
    @State private var pendingStorageDeletion: StorageItem?
    @State private var automaticCacheLimitMB: Int?
    @State private var showsDisclaimer = false
    @StateObject private var customSourcesPresentation = CustomSourcesPresentation()
    @StateObject private var fileImporter = FilePicker()
    #if os(iOS)
    /// Edit mode for the whole Form; only the custom-source section turns it on, to reorder.
    @State private var editMode: EditMode = .inactive
    #endif

    private var usesMainColumn: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }

    var body: some View {
        settingsForm
            .accessibilityIdentifier("settingsForm")
    }

    private var settingsForm: some View {
        Form {
            Group {
                MusicAccountsSection(presentation: accountsPresentation)
                #if os(macOS)

                AutoMixSettingsSection()
                #endif

                CustomSourcesSection(presentation: customSourcesPresentation)

                #if os(iOS)
                Section("杂项") {
                    Toggle(isOn: $settings.keepNowPlayingAwake) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text("播放页常亮")
                            Text("停留在播放页时屏幕不会自动锁定")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("播放页常亮")
                    .accessibilityHint("停留在播放页时屏幕不会自动锁定")
                    Toggle(isOn: $settings.mixWithOtherApps) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text("允许与其他应用同时播放")
                            Text("锁屏、控制中心与车载将不显示播放的歌曲")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel("允许与其他应用同时播放")
                    .accessibilityHint("锁屏、控制中心与车载将不显示播放的歌曲")
                }
                #endif

                #if os(macOS)
                Section("外观") {
                    Toggle("桌面歌词", isOn: $settings.showDesktopLyrics)
                    if settings.showDesktopLyrics {
                        Toggle("桌面歌词水平居中", isOn: $settings.desktopLyricsCentered)
                    }
                    Text("在屏幕上悬浮显示当前歌词，可拖动调整位置")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                #endif

                // On iPhone the sheet's openDestination closes settings first.
                StorageSpaceSections(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                                     automaticLimitMB: automaticCacheLimitMB) {
                    openDestination(.downloaded)
                }

                #if os(macOS)
                Section("通用") {
                    NavLink(value: Destination.shortcuts) {
                        Label("快捷键", systemImage: "keyboard")
                    }
                    .pageFormNavigationRow()
                }
                #endif

                if account.provider == .netease { SyncSettingsSection() }

                AboutSections(showsDisclaimer: $showsDisclaimer)
            }
            .pageFormRows()
        }
        .pageFormStyle()
        .nativeTabBarScrolling()
        // Host presentations on the Form, never on a Section: iOS dismisses them when the List re-renders.
        .modifier(MusicAccountsPresenter(presentation: accountsPresentation))
        .modifier(CustomSourcesPresenter(presentation: customSourcesPresentation))
        .filePickerHost(fileImporter)
        #if os(iOS)
        // Only while reordering custom sources: native grips, as in the play queue.
        .environment(\.editMode, $editMode)
        #endif
        .storageSpaceHost(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                          automaticLimitMB: $automaticCacheLimitMB)
        .sheet(isPresented: $showsDisclaimer) { DisclaimerView() }
    }

}

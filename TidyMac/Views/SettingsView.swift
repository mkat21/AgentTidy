import SwiftUI

enum SettingsTab: String, Hashable, CaseIterable, Sendable {
    case folders
    case storage
    case rules
    case screenshots
    case dmgCleanup
    case appearance
}

/// Multi-tab Settings window configuring Watched Folders & Auto-Organize, Storage & Cleanup,
/// Sorting Rules, Screenshots, DMG Cleanup, and Visual Appearance themes.
struct SettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        TabView(selection: $appState.selectedSettingsTab) {
            WatchedFoldersSettingsView()
                .tabItem {
                    Label("Folders", systemImage: "folder.badge.gearshape")
                }
                .tag(SettingsTab.folders)

            StorageSettingsView(model: appState.storageModel)
                .tabItem {
                    Label("Storage & Cleanup", systemImage: "internaldrive")
                }
                .tag(SettingsTab.storage)

            SortingRulesSettingsView()
                .tabItem {
                    Label("Sorting Rules", systemImage: "line.3.horizontal.decrease.circle")
                }
                .tag(SettingsTab.rules)

            ScreenshotSettingsView()
                .tabItem {
                    Label("Screenshots", systemImage: "camera.viewfinder")
                }
                .tag(SettingsTab.screenshots)

            DMGCleanupSettingsView()
                .tabItem {
                    Label("DMG Cleanup", systemImage: "externaldrive.badge.minus")
                }
                .tag(SettingsTab.dmgCleanup)

            AppearanceSettingsView()
                .tabItem {
                    Label("Appearance", systemImage: "sparkles.rectangle.stack")
                }
                .tag(SettingsTab.appearance)
        }
        .environmentObject(appState)
        .tint(appState.accentPalette.color)
        .preferredColorScheme(appState.appearanceTheme.preferredColorScheme)
        .frame(width: 860, height: 600)
        .padding(.top, 6)
    }
}

import SwiftUI

/// Multi-tab Settings window configuring Watched Folders, Sorting Rules, Screenshot Archiver,
/// DMG Cleanup, and Visual Appearance themes.
struct SettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        TabView {
            WatchedFoldersSettingsView()
                .tabItem {
                    Label("Folders & Access", systemImage: "folder.badge.gearshape")
                }

            SortingRulesSettingsView()
                .tabItem {
                    Label("Sorting Rules", systemImage: "line.3.horizontal.decrease.circle")
                }

            ScreenshotSettingsView()
                .tabItem {
                    Label("Screenshots", systemImage: "camera.viewfinder")
                }

            DMGCleanupSettingsView()
                .tabItem {
                    Label("DMG Cleanup", systemImage: "externaldrive.badge.minus")
                }

            AppearanceSettingsView()
                .tabItem {
                    Label("Appearance", systemImage: "sparkles.rectangle.stack")
                }
        }
        .environmentObject(appState)
        .tint(appState.accentPalette.color)
        .preferredColorScheme(appState.appearanceTheme.preferredColorScheme)
        .frame(width: 640, height: 500)
        .padding(.top, 6)
    }
}

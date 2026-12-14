import SwiftUI

/// Multi-tab Settings window configuring Watched Folders, Sorting Rules, Screenshot Archiver, and DMG Cleanup.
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
        }
        .environmentObject(appState)
        .frame(width: 620, height: 470)
        .padding(.top, 6)
    }
}

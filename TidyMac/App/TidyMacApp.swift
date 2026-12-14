import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let showDockIcon = UserDefaults.standard.bool(forKey: "AgentTidy.showDockIcon")
        LaunchAtLoginManager.applyDockIconVisibility(showInDock: showDockIcon)
    }
}

@main
struct TidyMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView()
                .environmentObject(appState)
                .frame(width: 360, height: 480)
                .task {
                    appState.startServices()
                }
        } label: {
            menuBarLabel
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(appState)
                .onAppear {
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
    }

    @ViewBuilder
    private var menuBarLabel: some View {
        if let templateImage = menuBarTemplateImage {
            HStack(spacing: 3) {
                Image(nsImage: templateImage)
                    .renderingMode(.template)
                if !appState.pendingDMGCleanups.isEmpty {
                    Text("\(appState.pendingDMGCleanups.count)")
                        .font(.caption2.monospacedDigit())
                }
            }
            .help("AgentTidy — Smart Downloads & Desktop Janitor")
        } else {
            Label("AgentTidy", systemImage: appState.isActive ? "sparkles.rectangle.stack" : "pause.circle")
                .labelStyle(.iconOnly)
        }
    }

    private var menuBarTemplateImage: NSImage? {
        guard let image = NSImage(named: "MenuBarIcon") else { return nil }
        image.isTemplate = true
        return image
    }
}

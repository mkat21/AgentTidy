import AppKit
import SwiftUI
import UserNotifications

/// Tab 4: Smart post-install `.dmg` & `.pkg` installer cleanup preferences.
struct DMGCleanupSettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section("Post-Install Installer Detection") {
                Toggle(isOn: $appState.dmgDetectionEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Detect Newly Installed Apps")
                        Text("Monitors /Applications for newly added .app bundles and matches them against .dmg and .pkg installers in Downloads.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Minimum Installer Size Filter")
                        Spacer()
                        Text(appState.dmgMinFileSizeMB == 0 ? "Any Size" : "> \(appState.dmgMinFileSizeMB) MB")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }

                    Slider(
                        value: Binding(
                            get: { Double(appState.dmgMinFileSizeMB) },
                            set: { appState.dmgMinFileSizeMB = Int(($0 / 5.0).rounded() * 5.0) }
                        ),
                        in: 0...500,
                        step: 5
                    )
                    .disabled(!appState.dmgDetectionEnabled)

                    HStack {
                        Text("0 MB")
                        Spacer()
                        Text("20 MB (Default)")
                        Spacer()
                        Text("250 MB")
                        Spacer()
                        Text("500 MB")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                Toggle(isOn: $appState.dmgAutoEjectMountedImages) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Eject Mounted Disk Images")
                        Text("Automatically unmount and eject the corresponding /Volumes disk image before moving a .dmg to Trash.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!appState.dmgDetectionEnabled)
            }

            Section("Actionable macOS Notifications") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Notification Permission")
                        Text(notificationStatusDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if appState.notificationManager.authorizationStatus == .notDetermined {
                        Button("Enable Notifications") {
                            appState.notificationManager.requestAuthorization()
                        }
                        .controlSize(.small)
                    } else if appState.notificationManager.authorizationStatus == .denied {
                        Button("Open System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    } else {
                        Label("Authorized", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            appState.notificationManager.refreshAuthorizationStatus()
        }
    }

    private var notificationStatusDescription: String {
        switch appState.notificationManager.authorizationStatus {
        case .authorized, .provisional:
            return "Actionable \"Move to Trash\" / \"Keep\" notifications are active."
        case .denied:
            return "Notifications are disabled in System Settings. Cleanup prompts still appear in the menu bar popover."
        case .notDetermined:
            return "Allow notifications to trash installers directly from macOS banners."
        @unknown default:
            return "Notification status unavailable."
        }
    }
}

import AppKit
import SwiftUI
import UserNotifications

/// Tab 4: Smart `.dmg` & `.pkg` installer cleanup preferences for Downloads and Desktop,
/// including a live Scan Inspector that surfaces every discovered installer and any TCC permission issues.
struct DMGCleanupSettingsView: View {
    @EnvironmentObject private var appState: AppState

    @State private var isScanningDMGs = false
    @State private var scanResultText: String?

    var body: some View {
        Form {
            Section("Installed App Installer Cleanup") {
                Toggle(isOn: $appState.dmgDetectionEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Detect Installers for Installed Apps")
                        Text("Matches .dmg and .pkg files against apps installed in /Applications and ~/Applications (including mounted disk images).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $appState.dmgScanDownloads) {
                    Label("Scan ~/Downloads", systemImage: "arrow.down.circle")
                }
                .disabled(!appState.dmgDetectionEnabled)

                Toggle(isOn: $appState.dmgScanDesktop) {
                    Label("Scan ~/Desktop", systemImage: "menubar.dock.rectangle")
                }
                .disabled(!appState.dmgDetectionEnabled)

                Toggle(isOn: $appState.dmgAutoTrashOnCleanup) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Remove Matched Installers on Cleanup")
                        Text("Automatically move .dmg/.pkg files of installed apps from Downloads & Desktop to Trash when running cleanup.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!appState.dmgDetectionEnabled)
            }

            Section("Filters & Disk Images") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Minimum Installer Size Filter")
                        Spacer()
                        Text(appState.dmgMinFileSizeMB == 0 ? "Any Size" : "> \(appState.dmgMinFileSizeMB) MB")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(appState.accentPalette.color)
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
                        Text("0 MB (All)")
                        Spacer()
                        Text("20 MB")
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

            Section("Scan Inspector (Downloads & Desktop)") {
                HStack(spacing: 8) {
                    Button {
                        runDMGCleanupNow()
                    } label: {
                        HStack(spacing: 6) {
                            if isScanningDMGs {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "trash.slash.fill")
                            }
                            Text(isScanningDMGs ? "Scanning..." : "Clean Installed App DMGs Now")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isScanningDMGs || !appState.dmgDetectionEnabled || (!appState.dmgScanDownloads && !appState.dmgScanDesktop))

                    Button("Refresh Scan") {
                        Task {
                            isScanningDMGs = true
                            await appState.refreshPendingInstalledAppDMGs(notify: false)
                            isScanningDMGs = false
                        }
                    }
                    .controlSize(.regular)
                    .disabled(isScanningDMGs || !appState.dmgDetectionEnabled)

                    Spacer()
                }

                if let scanResultText {
                    Text(scanResultText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let report = appState.lastDMGScanReport {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        Text("Scanned \(report.scannedFolderPaths.joined(separator: ", ")) • \(report.scannedAppsCount) installed apps indexed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if !report.directoryErrors.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(report.directoryErrors, id: \.self) { err in
                                Label(err, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                            HStack(spacing: 8) {
                                Button("Re-grant Desktop Access...") {
                                    appState.requestFolderAccess(for: .desktop)
                                }
                                .controlSize(.small)
                                Button("Re-grant Downloads Access...") {
                                    appState.requestFolderAccess(for: .downloads)
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if report.diagnostics.isEmpty && report.directoryErrors.isEmpty {
                        Text("No .dmg or .pkg files currently detected in \(report.scannedFolderPaths.joined(separator: " or ")).")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    } else {
                        ForEach(report.diagnostics) { item in
                            HStack(spacing: 8) {
                                Image(systemName: item.isMatched ? "checkmark.circle.fill" : "doc.zipper")
                                    .foregroundStyle(item.isMatched ? .green : .secondary)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.fileName)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(item.sourceFolder.displayName)
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                                            .foregroundStyle(.secondary)
                                        if item.fileSizeBytes > 0 {
                                            Text(PathHelpers.formatBytes(item.fileSizeBytes))
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    Text(item.statusReason)
                                        .font(.caption2)
                                        .foregroundStyle(item.isMatched ? Color.green : Color.secondary)
                                        .lineLimit(2)
                                }

                                Spacer()

                                if !item.fileName.hasSuffix(".icloud") && FileManager.default.fileExists(atPath: item.filePath) {
                                    Button(role: .destructive) {
                                        appState.trashDiagnosticInstaller(item)
                                    } label: {
                                        Text("Trash")
                                            .font(.caption)
                                    }
                                    .controlSize(.small)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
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
            Task {
                await appState.refreshPendingInstalledAppDMGs(notify: false)
            }
        }
    }

    private func runDMGCleanupNow() {
        isScanningDMGs = true
        scanResultText = nil
        Task {
            let result = await appState.cleanInstalledAppDMGsNow()
            isScanningDMGs = false
            if let error = result.error {
                scanResultText = "Error: \(error)"
            } else if result.removedCount > 0 {
                scanResultText = "Removed \(result.removedCount) installer\(result.removedCount == 1 ? "" : "s") • Saved \(PathHelpers.formatBytes(result.reclaimedBytes))"
            } else if result.queuedCount > 0 {
                scanResultText = "Found \(result.queuedCount) installer\(result.queuedCount == 1 ? "" : "s") ready in popover"
            } else {
                scanResultText = "No leftover .dmg/.pkg files for installed apps matched."
            }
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

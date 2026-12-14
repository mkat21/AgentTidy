import AppKit
import SwiftUI

/// Primary 360×480 Menu Bar popover with Header, Pending DMG Cleanup Cards, Recent Activity Feed, and Footer.
struct MenuBarPopoverView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let errorText = appState.lastErrorBanner {
                        bannerView(text: errorText, isError: true) {
                            appState.lastErrorBanner = nil
                        }
                    } else if let statusText = appState.lastStatusBanner {
                        bannerView(text: statusText, isError: false) {
                            appState.lastStatusBanner = nil
                        }
                    }

                    if !appState.pendingDMGCleanups.isEmpty {
                        pendingCleanupsSection
                    }

                    recentActivitySection
                }
                .padding(12)
            }

            Divider()
            footerSection
        }
        .background(.regularMaterial)
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(appState.isActive ? Color.accentColor : Color.secondary)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("AgentTidy")
                            .font(.headline)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(appState.isActive ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(appState.isActive ? "Active" : "Paused")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                Toggle("", isOn: $appState.isActive)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .help(appState.isActive ? "Pause background monitoring" : "Resume background monitoring")
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Space Reclaimed")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(PathHelpers.formatBytes(appState.totalBytesReclaimed))
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )

                Button {
                    Task {
                        await appState.runCleanupNow()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if appState.isRunningCleanup {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "wand.and.stars")
                        }
                        Text(appState.isRunningCleanup ? "Cleaning..." : "Run Cleanup Now")
                            .font(.subheadline.weight(.medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(appState.isRunningCleanup)
            }
        }
        .padding(12)
    }

    // MARK: - Pending DMG Cleanup Cards

    private var pendingCleanupsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Pending Installer Cleanup", systemImage: "externaldrive.badge.minus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Text("\(appState.pendingDMGCleanups.count)")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                    .foregroundStyle(Color.accentColor)
            }

            ForEach(appState.pendingDMGCleanups) { cleanup in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: cleanup.installerPath))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 28, height: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Installed \(cleanup.appName)")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text("Move \(cleanup.installerFileName) (\(cleanup.formattedSize)) to Trash?")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    HStack(spacing: 8) {
                        Button(role: .destructive) {
                            appState.trashPendingDMG(id: cleanup.id)
                        } label: {
                            Label("Move to Trash", systemImage: "trash")
                                .font(.caption.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)

                        Button {
                            appState.dismissPendingDMG(id: cleanup.id)
                        } label: {
                            Text("Keep")
                                .font(.caption.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
                        )
                )
            }
        }
    }

    // MARK: - Recent Activity Feed

    private var recentActivitySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Recent Activity")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if appState.undoStore.latestUndoableEntry != nil {
                    Button {
                        appState.undoLastAction()
                    } label: {
                        Label("Undo Last", systemImage: "arrow.uturn.backward")
                            .font(.caption)
                    }
                    .buttonStyle(.link)
                }
            }

            if appState.undoStore.entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text("No recent automated actions")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("New files in Downloads or Desktop will be organized automatically.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.03))
                )
            } else {
                LazyVStack(spacing: 6) {
                    ForEach(appState.undoStore.entries.prefix(50)) { entry in
                        ActivityRowView(entry: entry) {
                            appState.undoEntry(entry)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Status Banner

    private func bannerView(text: String, isError: Bool, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.accentColor)
                .font(.caption)
            Text(text)
                .font(.caption)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill((isError ? Color.red : Color.accentColor).opacity(0.10))
        )
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack {
            SettingsLink {
                Label("Settings...", systemImage: "gearshape")
                    .font(.subheadline)
            }
            .buttonStyle(.plain)
            .simultaneousGesture(
                TapGesture().onEnded {
                    NSApp.activate(ignoringOtherApps: true)
                }
            )

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Label("Quit", systemImage: "power")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct ActivityRowView: View {
    let entry: ActivityEntry
    let onUndo: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            fileIcon
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.fileName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 4) {
                    Text(entry.ruleName)
                        .lineLimit(1)
                    Text("•")
                    Text(entry.timestamp, style: .relative)
                        .lineLimit(1)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                if let detail = entry.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 4)

            if entry.canUndo {
                Button("Undo") {
                    onUndo()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            } else if entry.isUndone && entry.actionType == .movedFile {
                Text("Undone")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
    }

    @ViewBuilder
    private var fileIcon: some View {
        let path = entry.displayPathForIcon
        if !path.isEmpty && FileManager.default.fileExists(atPath: path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: entry.actionType.iconName)
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
        }
    }
}

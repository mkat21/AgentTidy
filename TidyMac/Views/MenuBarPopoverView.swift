import AppKit
import SwiftUI

/// Primary 360×480 Menu Bar popover with selectable Apple Liquid Glass & curated macOS themes,
/// Header, Pending DMG Cleanup Cards, Recent Activity Feed, and Footer.
struct MenuBarPopoverView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider().opacity(0.55)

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

                    quickOrganizeSection

                    recentActivitySection
                }
                .padding(12)
            }

            Divider().opacity(0.55)
            footerSection
        }
        .agentTidyBackdrop(
            theme: appState.appearanceTheme,
            accent: appState.accentPalette,
            glassIntensity: appState.glassIntensity
        )
    }

    // MARK: - Header

    private var headerSection: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center) {
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(appState.isActive ? appState.accentPalette.color.opacity(0.18) : Color.primary.opacity(0.06))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        appState.appearanceTheme == .liquidGlass
                                            ? Color.white.opacity(0.45)
                                            : appState.accentPalette.color.opacity(0.22),
                                        lineWidth: 0.75
                                    )
                            )
                            .frame(width: 30, height: 30)

                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(appState.isActive ? appState.accentPalette.color : Color.secondary)
                    }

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

                // Quick inline theme switcher menu so the user can change styles anytime.
                Menu {
                    Section("Visual Style") {
                        ForEach(AppearanceTheme.allCases) { theme in
                            Button {
                                withAnimation(.spring(duration: 0.22)) {
                                    appState.appearanceTheme = theme
                                }
                            } label: {
                                if appState.appearanceTheme == theme {
                                    Label(theme.displayName, systemImage: "checkmark")
                                } else {
                                    Label(theme.displayName, systemImage: theme.iconName)
                                }
                            }
                        }
                    }
                    Section("Accent") {
                        ForEach(AccentPalette.allCases) { palette in
                            Button {
                                appState.accentPalette = palette
                            } label: {
                                if appState.accentPalette == palette {
                                    Label(palette.displayName, systemImage: "checkmark")
                                } else {
                                    Text(palette.displayName)
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: appState.appearanceTheme.iconName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            Circle()
                                .fill(Color.primary.opacity(0.06))
                        )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Switch visual style (\(appState.appearanceTheme.displayName))")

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
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .agentTidyCard(
                    theme: appState.appearanceTheme,
                    accent: appState.accentPalette,
                    isHighlighted: false,
                    cornerRadius: 9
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
            HStack(spacing: 6) {
                Label("Pending Installer Cleanup", systemImage: "externaldrive.badge.minus")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appState.accentPalette.color)
                Spacer()
                if appState.pendingDMGCleanups.count > 1 {
                    Button("Trash All") {
                        appState.trashAllPendingDMGs()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .foregroundStyle(.red)
                }
                Text("\(appState.pendingDMGCleanups.count)")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(appState.accentPalette.color.opacity(0.15)))
                    .foregroundStyle(appState.accentPalette.color)
            }

            ForEach(appState.pendingDMGCleanups) { cleanup in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: cleanup.installerPath))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 28, height: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("Installed \(cleanup.appName)")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(cleanup.sourceFolderLabel)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                                    .foregroundStyle(.secondary)
                            }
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
                .agentTidyCard(
                    theme: appState.appearanceTheme,
                    accent: appState.accentPalette,
                    isHighlighted: true,
                    cornerRadius: 11
                )
            }
        }
    }

    // MARK: - Quick Organize In Place

    private var quickOrganizeSection: some View {
        let downloadsURL = appState.bookmarkManager.url(for: .downloads)
        let documentsURL = appState.documentsFolderURL
        let desktopURL = appState.bookmarkManager.url(for: .desktop)
        let isAnyOrganizing = appState.activeOrganizeKey != nil

        return VStack(alignment: .leading, spacing: 6) {
            Text("Quick Organize (In Place)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                QuickOrganizeButton(
                    title: "Downloads",
                    icon: "arrow.down.circle",
                    helpText: "Auto-organize Downloads into subfolders inside Downloads",
                    theme: appState.appearanceTheme,
                    accent: appState.accentPalette,
                    isBusy: appState.isOrganizing(downloadsURL, mode: .allFiles),
                    isDisabled: isAnyOrganizing
                ) {
                    appState.organizeFolder(downloadsURL, mode: .allFiles)
                }
                QuickOrganizeButton(
                    title: "Documents",
                    icon: "doc.text",
                    helpText: "Auto-organize Documents into subfolders inside Documents",
                    theme: appState.appearanceTheme,
                    accent: appState.accentPalette,
                    isBusy: appState.isOrganizing(documentsURL, mode: .allFiles),
                    isDisabled: isAnyOrganizing
                ) {
                    appState.organizeFolder(documentsURL, mode: .allFiles)
                }
                QuickOrganizeButton(
                    title: "Desktop",
                    icon: "menubar.dock.rectangle",
                    helpText: "Auto-organize Desktop into subfolders inside Desktop",
                    theme: appState.appearanceTheme,
                    accent: appState.accentPalette,
                    isBusy: appState.isOrganizing(desktopURL, mode: .allFiles),
                    isDisabled: isAnyOrganizing
                ) {
                    appState.organizeFolder(desktopURL, mode: .allFiles)
                }
                QuickOrganizeButton(
                    title: "Shots",
                    icon: "camera.viewfinder",
                    helpText: "Sort Desktop screenshots by content into subfolders inside Desktop",
                    theme: appState.appearanceTheme,
                    accent: appState.accentPalette,
                    isBusy: appState.isOrganizing(desktopURL, mode: .screenshotsOnly),
                    isDisabled: isAnyOrganizing
                ) {
                    appState.organizeFolder(desktopURL, mode: .screenshotsOnly)
                }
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
                .agentTidyCard(
                    theme: appState.appearanceTheme,
                    accent: appState.accentPalette,
                    isHighlighted: false,
                    cornerRadius: 10
                )
            } else {
                LazyVStack(spacing: appState.layoutDensity == .compact ? 4 : 6) {
                    ForEach(appState.undoStore.entries.prefix(50)) { entry in
                        ActivityRowView(
                            entry: entry,
                            theme: appState.appearanceTheme,
                            accent: appState.accentPalette,
                            density: appState.layoutDensity
                        ) {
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
                .foregroundStyle(isError ? Color.red : appState.accentPalette.color)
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
                .fill((isError ? Color.red : appState.accentPalette.color).opacity(0.12))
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

            SettingsLink {
                Label("Storage", systemImage: "internaldrive")
                    .font(.subheadline)
                    .foregroundStyle(appState.accentPalette.color)
            }
            .buttonStyle(.plain)
            .simultaneousGesture(
                TapGesture().onEnded {
                    appState.selectedSettingsTab = .storage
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
    let theme: AppearanceTheme
    let accent: AccentPalette
    let density: LayoutDensity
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

                if density == .comfortable, let detail = entry.detail, !detail.isEmpty {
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
        .padding(.vertical, density.rowVerticalPadding)
        .agentTidyCard(
            theme: theme,
            accent: accent,
            isHighlighted: false,
            cornerRadius: 9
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

private struct QuickOrganizeButton: View {
    let title: String
    let icon: String
    let helpText: String
    let theme: AppearanceTheme
    let accent: AccentPalette
    let isBusy: Bool
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    private let cornerRadius: CGFloat = 8

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Button(action: action) {
            VStack(spacing: 3) {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(height: 15)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(accent.color)
                        .frame(height: 15)
                }
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 38)
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .contentShape(shape)
        }
        .buttonStyle(QuickOrganizeTileStyle(
            theme: theme,
            accent: accent,
            cornerRadius: cornerRadius,
            isHovered: isHovered && !isDisabled
        ))
        .disabled(isDisabled)
        .opacity(isDisabled && !isBusy ? 0.55 : 1.0)
        .onHover { hovering in
            isHovered = hovering
        }
        .onDisappear {
            isHovered = false
        }
        .help(helpText)
    }
}

private struct QuickOrganizeTileStyle: ButtonStyle {
    let theme: AppearanceTheme
    let accent: AccentPalette
    let cornerRadius: CGFloat
    let isHovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        configuration.label
            .agentTidyCard(
                theme: theme,
                accent: accent,
                isHighlighted: configuration.isPressed || isHovered,
                cornerRadius: cornerRadius
            )
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

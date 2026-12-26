import SwiftUI

/// Tab 1: Watched Folders & Permissions + Launch at Login + Dock Icon Visibility.
struct WatchedFoldersSettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section {
                ForEach(WatchedFolderKind.allCases) { kind in
                    folderRow(for: kind)
                }
            } header: {
                Text("Watched Folders & Persistent Bookmarks")
            } footer: {
                Text("Grant folder access once via the macOS file dialog so AgentTidy retains persistent permission across reboots.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                let downloadsURL = appState.bookmarkManager.url(for: .downloads)
                let documentsURL = appState.documentsFolderURL
                let desktopURL = appState.bookmarkManager.url(for: .desktop)

                HStack(spacing: 8) {
                    Button {
                        appState.organizeFolder(downloadsURL, mode: .allFiles)
                    } label: {
                        Label("Downloads", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        appState.organizeFolder(documentsURL, mode: .allFiles)
                    } label: {
                        Label("Documents", systemImage: "doc.text")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        appState.organizeFolder(desktopURL, mode: .allFiles)
                    } label: {
                        Label("Desktop", systemImage: "menubar.dock.rectangle")
                    }
                    .controlSize(.small)

                    Button {
                        appState.organizeFolder(desktopURL, mode: .screenshotsOnly)
                    } label: {
                        Label("Desktop Screenshots", systemImage: "camera.viewfinder")
                    }
                    .controlSize(.small)

                    Spacer()

                    Button("Choose Folder…") {
                        appState.chooseFolderAndOrganize(mode: .allFiles)
                    }
                    .controlSize(.small)
                }

                Toggle("Review changes in a preview window before moving files", isOn: $appState.organizeShowPreview)
                    .font(.subheadline)

                if !appState.organizeBatchStore.records.isEmpty {
                    ForEach(appState.organizeBatchStore.records.prefix(5)) { record in
                        HStack(spacing: 8) {
                            Image(systemName: record.mode == .screenshotsOnly ? "camera.viewfinder" : "folder.badge.gearshape")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(record.mode == .screenshotsOnly ? "Sorted screenshots" : "Organized") \(record.moved.count) file\(record.moved.count == 1 ? "" : "s") in \(PathHelpers.abbreviatePath(record.directoryPath))")
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(record.date, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if record.isUndone {
                                Text("Undone")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            } else {
                                Button("Undo") {
                                    appState.undoOrganizeBatch(record)
                                }
                                .controlSize(.mini)
                            }
                        }
                    }
                }
            } header: {
                Text("Auto Organize In Place")
            } footer: {
                Text("Moves only loose files into newly created category folders strictly inside the chosen parent directory. Existing subfolders, hidden files, and in-progress downloads are never touched.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("System & Startup") {
                Toggle(isOn: Binding(
                    get: { appState.launchAtLoginManager.launchAtLoginEnabled },
                    set: { appState.launchAtLoginManager.setLaunchAtLogin($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Launch at Login")
                        Text("Start AgentTidy automatically in the menu bar when you sign in.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let loginMessage = appState.launchAtLoginManager.statusMessage {
                    Text(loginMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle(isOn: $appState.showDockIcon) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show Icon in Dock")
                        Text("Keep disabled to run cleanly as a background menu bar utility.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            appState.bookmarkManager.refreshAllStates()
            appState.launchAtLoginManager.refreshStatus()
        }
    }

    @ViewBuilder
    private func folderRow(for kind: WatchedFolderKind) -> some View {
        let state = appState.bookmarkManager.accessStates[kind]
        let pathText = PathHelpers.abbreviatePath(state?.resolvedURL ?? kind.defaultURL)
        let isGranted = (state?.hasBookmark ?? false) && (state?.isAccessible ?? false)
        let isAccessible = state?.isAccessible ?? false

        HStack(alignment: .center, spacing: 12) {
            Image(systemName: kind.systemImage)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(kind.displayName)
                        .font(.headline)

                    statusBadge(isGranted: isGranted, isAccessible: isAccessible)
                }

                Text(pathText)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let error = state?.errorMessage {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                } else {
                    Text(kind.purposeDescription)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            Button(isGranted ? "Re-verify..." : "Grant Access...") {
                appState.requestFolderAccess(for: kind)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private func statusBadge(isGranted: Bool, isAccessible: Bool) -> some View {
        let (label, color): (String, Color) = {
            if isGranted {
                return ("Bookmarked", .green)
            } else if isAccessible {
                return ("Readable", .blue)
            } else {
                return ("Needs Access", .orange)
            }
        }()

        return Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
    }
}

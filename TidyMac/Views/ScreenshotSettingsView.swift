import SwiftUI

/// Tab 3: Monthly Screenshot Archiver settings and manual archive trigger.
struct ScreenshotSettingsView: View {
    @EnvironmentObject private var appState: AppState

    @State private var isArchiving = false
    @State private var lastResultText: String?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $appState.screenshotAutoSortByCategory) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sort Screenshots by Category in Same Folder")
                        Text("Groups screenshots into proper category folders right where they live (e.g. Desktop/Screenshots/Receipts) instead of moving them away.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $appState.screenshotRenameByContent) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Rename Screenshots from Content (macOS Vision & Live Text)")
                        Text("Runs strictly on-device to recognize headings, text, and scene labels and suggest descriptive filenames.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle("Place inside a “Screenshots” subfolder", isOn: $appState.screenshotGroupInSubfolder)
                Toggle("Include capture date prefix (YYYY-MM-DD)", isOn: $appState.screenshotIncludeDateInName)
                    .disabled(!appState.screenshotRenameByContent)

                HStack(spacing: 8) {
                    Button {
                        appState.organizeFolder(appState.bookmarkManager.url(for: .desktop), mode: .screenshotsOnly)
                    } label: {
                        Label("Sort Desktop", systemImage: "menubar.dock.rectangle")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button {
                        appState.organizeFolder(appState.bookmarkManager.url(for: .downloads), mode: .screenshotsOnly)
                    } label: {
                        Label("Sort Downloads", systemImage: "arrow.down.circle")
                    }
                    .controlSize(.small)

                    Button("Choose Folder…") {
                        appState.chooseFolderAndOrganize(mode: .screenshotsOnly)
                    }
                    .controlSize(.small)
                }
                .padding(.top, 2)
            } header: {
                Text("Smart In-Place Screenshot Sorting")
            } footer: {
                Text("When running inside a folder already named Screenshots, category subfolders are created directly inside it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Optional Monthly Zip Archiver") {
                Toggle(isOn: $appState.screenshotArchivingEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable Monthly Screenshot Archiver")
                        Text("Detects remaining macOS screenshots on Desktop & Downloads via Spotlight metadata and filename patterns.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Picker("Schedule Frequency", selection: $appState.screenshotScheduleFrequency) {
                    ForEach(ScreenshotScheduleFrequency.allCases) { frequency in
                        Text(frequency.displayName).tag(frequency)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!appState.screenshotArchivingEnabled)
            }

            Section("Age Threshold & Destination") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Archive Screenshots Older Than")
                        Spacer()
                        Text("\(appState.screenshotAgeDays) day\(appState.screenshotAgeDays == 1 ? "" : "s")")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }

                    Slider(
                        value: Binding(
                            get: { Double(appState.screenshotAgeDays) },
                            set: { appState.screenshotAgeDays = Int($0.rounded()) }
                        ),
                        in: 1...60,
                        step: 1
                    )

                    HStack {
                        Text("1 day")
                        Spacer()
                        Text("3 days")
                        Spacer()
                        Text("30 days")
                        Spacer()
                        Text("60 days")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Archive Folder")
                        Text(appState.screenshotArchivePath)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    Button("Choose Folder...") {
                        appState.chooseScreenshotArchiveFolder()
                    }
                    .controlSize(.small)
                }
            }

            Section {
                HStack {
                    Button {
                        runArchiveNow()
                    } label: {
                        HStack(spacing: 6) {
                            if isArchiving {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "archivebox.fill")
                            }
                            Text(isArchiving ? "Archiving..." : "Archive Old Screenshots Now")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isArchiving)

                    Spacer()

                    if let lastResultText {
                        Text(lastResultText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            } footer: {
                Text("Screenshots are compressed into Screenshots-YYYY-MM.zip using /usr/bin/ditto, verified for zip integrity, and then originals are moved to Trash.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func runArchiveNow() {
        isArchiving = true
        lastResultText = nil
        Task {
            let summary = await appState.archiveOldScreenshotsNow(silentIfEmpty: false)
            isArchiving = false
            if let error = summary.errors.first {
                lastResultText = "Error: \(error)"
            } else if summary.archivedCount > 0 {
                lastResultText = "Archived \(summary.archivedCount) screenshot\(summary.archivedCount == 1 ? "" : "s") • Saved \(PathHelpers.formatBytes(summary.bytesReclaimed))"
            } else {
                lastResultText = "No screenshots older than \(appState.screenshotAgeDays) day\(appState.screenshotAgeDays == 1 ? "" : "s") found."
            }
        }
    }
}

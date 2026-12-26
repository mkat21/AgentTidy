import AppKit
import SwiftUI

/// Presents the Organize Preview in a standalone floating `NSWindow` so it remains
/// open even when triggered from the `MenuBarExtra` popover (which dismisses on focus loss).
@MainActor
final class OrganizePreviewPresenter: NSObject, NSWindowDelegate {
    static let shared = OrganizePreviewPresenter()

    private var window: NSWindow?

    func present(directory: URL, initialMode: OrganizeMode, appState: AppState) {
        window?.close()

        let hosting = NSHostingController(
            rootView: OrganizePreviewView(
                directory: directory,
                initialMode: initialMode,
                appState: appState,
                onDismiss: { [weak self] in
                    self?.window?.close()
                }
            )
        )

        let size = NSSize(width: 740, height: 520)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Organize “\(directory.lastPathComponent)”"
        win.minSize = NSSize(width: 640, height: 400)
        win.isReleasedWhenClosed = false
        win.contentViewController = hosting
        win.delegate = self
        win.center()

        self.window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let closed = notification.object as? NSWindow, closed === window {
            window = nil
        }
    }
}

/// Interactive SwiftUI review view shown before moving/renaming files in place.
struct OrganizePreviewView: View {
    let directory: URL
    let initialMode: OrganizeMode
    @ObservedObject var appState: AppState
    let onDismiss: () -> Void

    @State private var mode: OrganizeMode
    @State private var options: OrganizeOptions
    @State private var plan: OrganizePlan?
    @State private var isLoading: Bool = true
    @State private var statusMessage: String = "Scanning folder…"
    @State private var errorMessage: String?
    @State private var loadToken: UUID = UUID()

    init(directory: URL, initialMode: OrganizeMode, appState: AppState, onDismiss: @escaping () -> Void) {
        self.directory = directory
        self.initialMode = initialMode
        self.appState = appState
        self.onDismiss = onDismiss
        _mode = State(initialValue: initialMode)
        _options = State(initialValue: appState.organizeOptions)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider().opacity(0.5)
            optionsBar
            Divider().opacity(0.35)
            listSection
            Divider().opacity(0.5)
            footerSection
        }
        .agentTidyBackdrop(
            theme: appState.appearanceTheme,
            accent: appState.accentPalette,
            glassIntensity: appState.glassIntensity
        )
        .onAppear {
            reloadPlan()
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: directory.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text("Organize “\(directory.lastPathComponent)”")
                    .font(.headline)
                Text("\(PathHelpers.abbreviatePath(directory)) — files are only moved into folders created inside this folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            Picker("Mode", selection: $mode) {
                ForEach(OrganizeMode.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)
            .onChange(of: mode) { _, _ in
                reloadPlan()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var optionsBar: some View {
        HStack(spacing: 16) {
            Toggle("Rename screenshots from content", isOn: $options.renamesScreenshotsByContent)
            Toggle("Group under “Screenshots”", isOn: $options.groupsScreenshotsInFolder)
            Toggle("Include date", isOn: $options.includesDateInScreenshotName)
            Spacer()
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .onChange(of: options) { _, _ in
            reloadPlan()
        }
    }

    @ViewBuilder
    private var listSection: some View {
        if isLoading {
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        } else if let errorMessage {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(.orange)
                Text("Could not read folder")
                    .font(.subheadline.weight(.semibold))
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        } else if let current = plan, current.moves.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "checkmark.seal")
                    .font(.title)
                    .foregroundStyle(.secondary)
                Text(mode == .screenshotsOnly
                     ? "No screenshots found directly in “\(directory.lastPathComponent)”."
                     : "No loose files need organizing in “\(directory.lastPathComponent)”.")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("Existing subfolders, hidden files, and in-progress downloads are always skipped.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        } else if let current = plan {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(current.moves.indices, id: \.self) { index in
                        moveRow(index: index, move: current.moves[index])
                    }
                }
                .padding(12)
            }
        }
    }

    private func moveRow(index: Int, move: OrganizeMove) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { plan?.moves[index].isEnabled ?? false },
                set: { plan?.moves[index].isEnabled = $0 }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            Image(nsImage: NSWorkspace.shared.icon(forFile: move.sourcePath))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(move.originalFileName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(move.isEnabled ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 6) {
                    Text("→ \(move.relativeFolder)/")
                        .font(.caption.monospaced())
                        .foregroundStyle(move.isScreenshot ? Color.purple : appState.accentPalette.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(move.categoryLabel)
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            TextField(
                move.originalFileName,
                text: Binding(
                    get: { plan?.moves[index].newFileName ?? move.newFileName },
                    set: { updateFileName(at: index, raw: $0) }
                )
            )
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .font(.caption)
            .frame(width: 240)
            .help("Target filename inside \(move.relativeFolder)/")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .agentTidyCard(
            theme: appState.appearanceTheme,
            accent: appState.accentPalette,
            isHighlighted: false,
            cornerRadius: 8
        )
    }

    private var footerSection: some View {
        let enabledCount = plan?.enabledMoves.count ?? 0
        let totalCount = plan?.moves.count ?? 0
        let folderCount = plan?.distinctDestinationFolders.count ?? 0

        return HStack(spacing: 10) {
            Button("Select All") { setAllEnabled(true) }
                .controlSize(.small)
                .disabled(totalCount == 0 || isLoading)
            Button("None") { setAllEnabled(false) }
                .controlSize(.small)
                .disabled(totalCount == 0 || isLoading)

            if totalCount > 0 {
                Text("\(enabledCount) of \(totalCount) selected · \(folderCount) folder\(folderCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Cancel") { onDismiss() }
                .keyboardShortcut(.cancelAction)

            Button(enabledCount > 0 ? "Organize \(enabledCount) File\(enabledCount == 1 ? "" : "s")" : "Organize") {
                if let current = plan, !current.enabledMoves.isEmpty {
                    onDismiss()
                    appState.applyOrganizePlan(current)
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(enabledCount == 0 || isLoading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func reloadPlan() {
        let token = UUID()
        loadToken = token
        isLoading = true
        errorMessage = nil
        statusMessage = "Scanning folder…"

        let dir = directory
        let currentMode = mode
        let currentOptions = options

        Task.detached(priority: .userInitiated) {
            do {
                var analyzed = 0
                let built = try InPlaceOrganizer.plan(
                    in: dir,
                    mode: currentMode,
                    options: currentOptions,
                    inspectScreenshot: { url in
                        analyzed += 1
                        let text = "Analyzing screenshot \(analyzed): \(url.lastPathComponent)…"
                        Task { @MainActor in
                            if loadToken == token {
                                statusMessage = text
                            }
                        }
                        return ScreenshotAnalyzer.analyzeCached(url)
                    }
                )
                await MainActor.run {
                    guard loadToken == token else { return }
                    plan = built
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    guard loadToken == token else { return }
                    errorMessage = error.localizedDescription
                    isLoading = false
                }
            }
        }
    }

    private func setAllEnabled(_ enabled: Bool) {
        guard var current = plan else { return }
        for i in current.moves.indices {
            current.moves[i].isEnabled = enabled
        }
        plan = current
    }

    private func updateFileName(at index: Int, raw: String) {
        guard var current = plan, current.moves.indices.contains(index) else { return }
        current.moves[index].newFileName = raw
        let ext = (current.moves[index].originalFileName as NSString).pathExtension
        let safe = InPlaceOrganizer.sanitizedFileName(raw, fallbackExtension: ext) ?? current.moves[index].originalFileName
        let folder = URL(fileURLWithPath: current.directoryPath, isDirectory: true)
            .appendingPathComponent(current.moves[index].relativeFolder, isDirectory: true)
        current.moves[index].destinationPath = folder.appendingPathComponent(safe, isDirectory: false).standardizedFileURL.path
        plan = current
    }
}

import AppKit
import SwiftUI

/// Presents the Organize Preview in a standalone floating `NSWindow` so it remains
/// open even when triggered from the `MenuBarExtra` popover (which dismisses on focus loss).
@MainActor
final class OrganizePreviewPresenter: NSObject, NSWindowDelegate {
    static let shared = OrganizePreviewPresenter()

    private var window: NSWindow?
    private var pendingRequestToken = UUID()

    func present(directory: URL, initialMode: OrganizeMode, appState: AppState) {
        // Surface any active modal alert (for example from a prior organize run) instead of
        // letting it silently block the click from behind another window.
        if let modal = NSApp.modalWindow {
            NSApp.activate(ignoringOtherApps: true)
            modal.makeKeyAndOrderFront(nil)
            modal.orderFrontRegardless()
            return
        }

        // Defer to the next main-actor turn so a MenuBarExtra popover button finishes its click
        // event cleanly before AppKit activates the standalone preview window.
        let token = UUID()
        pendingRequestToken = token
        Task { @MainActor [weak self] in
            guard let self, self.pendingRequestToken == token else { return }
            self.openWindow(directory: directory, initialMode: initialMode, appState: appState)
        }
    }

    private func openWindow(directory: URL, initialMode: OrganizeMode, appState: AppState) {
        if let existing = window {
            existing.delegate = nil
            existing.close()
            window = nil
        }

        let size = NSSize(width: 840, height: 560)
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
        hosting.sizingOptions = []

        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Organize “\(directory.lastPathComponent)”"
        win.minSize = NSSize(width: 700, height: 440)
        win.isReleasedWhenClosed = false
        win.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        win.contentViewController = hosting
        win.setContentSize(size)
        win.delegate = self

        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        if let visibleFrame = targetScreen?.visibleFrame {
            win.setFrameOrigin(NSPoint(
                x: round(visibleFrame.midX - size.width * 0.5),
                y: round(visibleFrame.midY - size.height * 0.5)
            ))
        } else {
            win.center()
        }

        self.window = win
        bringToFront(win)

        // Re-assert activation briefly after MenuBarExtra's transient panel finishes dismissing,
        // so macOS in accessory (LSUIElement) mode does not leave the window behind other apps.
        Task { @MainActor [weak self, weak win] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self, let win, self.window === win else { return }
            self.bringToFront(win)
        }
    }

    private func bringToFront(_ win: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        if win.isMiniaturized {
            win.deminiaturize(nil)
        }
        win.makeKeyAndOrderFront(nil)
        win.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        if let closed = notification.object as? NSWindow, closed === window {
            window = nil
        }
    }
}

private enum PreviewLayout: String, CaseIterable, Identifiable {
    case tree
    case list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tree: return "Tree"
        case .list: return "List"
        }
    }
}

private enum TreeRow: Identifiable {
    case folder(node: OrganizeFolderNode, isExpanded: Bool, ancestorLastFlags: [Bool], isLastSibling: Bool)
    case file(moveID: UUID, ancestorLastFlags: [Bool], isLastSibling: Bool)
    case untouched(names: [String])

    var id: String {
        switch self {
        case .folder(let node, _, _, _): return "dir:\(node.relativePath)"
        case .file(let moveID, _, _): return "file:\(moveID.uuidString)"
        case .untouched: return "untouched-summary"
        }
    }
}

/// Renders crisp vertical and elbow tree connector lines without `GeometryReader`.
private struct TreeBranchLines: View {
    let ancestorLastFlags: [Bool]
    let isLast: Bool

    private let slotWidth: CGFloat = 18
    private let lineColor = Color.primary.opacity(0.18)

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(ancestorLastFlags.enumerated()), id: \.offset) { _, wasLast in
                ZStack {
                    if !wasLast {
                        Rectangle()
                            .fill(lineColor)
                            .frame(width: 1)
                    }
                }
                .frame(width: slotWidth)
                .frame(maxHeight: .infinity)
            }

            ZStack(alignment: .center) {
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1)
                        .frame(maxHeight: .infinity)
                    if isLast {
                        Color.clear
                            .frame(width: 1)
                            .frame(maxHeight: .infinity)
                    } else {
                        Rectangle()
                            .fill(lineColor)
                            .frame(width: 1)
                            .frame(maxHeight: .infinity)
                    }
                }
                HStack(spacing: 0) {
                    Color.clear
                        .frame(maxWidth: .infinity)
                    Rectangle()
                        .fill(lineColor)
                        .frame(height: 1)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: slotWidth)
            .frame(maxHeight: .infinity)
        }
    }
}

/// Interactive SwiftUI review view showing the proposed new directory structure
/// with inline folder and file renaming before moving files in place.
struct OrganizePreviewView: View {
    let directory: URL
    let initialMode: OrganizeMode
    @ObservedObject var appState: AppState
    let onDismiss: () -> Void

    @State private var mode: OrganizeMode
    @State private var options: OrganizeOptions
    @State private var layout: PreviewLayout = .tree
    @State private var plan: OrganizePlan?
    @State private var folderTree: [OrganizeFolderNode] = []
    @State private var untouchedFolders: [String] = []
    @State private var collapsedFolders: Set<String> = []

    @State private var editingFolderPath: String?
    @State private var editingListMoveID: UUID?
    @State private var editingFolderDraft: String = ""
    @State private var editingFolderError: String?
    @State private var hoveredFolderPath: String?
    @FocusState private var isFolderFieldFocused: Bool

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
            contentSection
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
        .onChange(of: isFolderFieldFocused) { oldValue, newValue in
            if oldValue && !newValue && editingFolderPath != nil {
                _ = commitFolderRename()
            }
        }
        .onChange(of: layout) { _, _ in
            if editingFolderPath != nil && !commitFolderRename() {
                cancelFolderRename()
            }
        }
    }

    // MARK: - Header & Options

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: directory.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text("Organize “\(directory.lastPathComponent)”")
                    .font(.headline)
                Text("\(PathHelpers.abbreviatePath(directory)) — preview the new folder structure below. Click any folder name to rename it.")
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
        let hasRenames = plan?.hasRenamedFolders ?? false

        return HStack(spacing: 14) {
            Toggle("Rename screenshots from content", isOn: $options.renamesScreenshotsByContent)
            Toggle("Group under “Screenshots”", isOn: $options.groupsScreenshotsInFolder)
            Toggle("Include date", isOn: $options.includesDateInScreenshotName)

            Spacer(minLength: 8)

            if hasRenames {
                Button {
                    resetAllFolderNames()
                } label: {
                    Label("Reset Names", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Restore all folder names to their default categories")
            }

            Picker("Layout", selection: $layout) {
                ForEach(PreviewLayout.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 112)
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

    // MARK: - Content

    @ViewBuilder
    private var contentSection: some View {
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
            switch layout {
            case .tree:
                treeSection(plan: current)
            case .list:
                flatListSection(plan: current)
            }
        }
    }

    // MARK: - Directory Tree View

    private func treeSection(plan current: OrganizePlan) -> some View {
        let rows = flattenedRows()
        let summary = OrganizePlan.summarizeFolders(in: folderTree)
        let movesByID = Dictionary(uniqueKeysWithValues: current.moves.map { ($0.id, $0) })

        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                rootHeaderRow(summary: summary)

                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        switch row {
                        case .folder(let node, let isExpanded, let ancestorLastFlags, let isLastSibling):
                            folderTreeRow(
                                node: node,
                                isExpanded: isExpanded,
                                ancestorLastFlags: ancestorLastFlags,
                                isLastSibling: isLastSibling
                            )
                        case .file(let moveID, let ancestorLastFlags, let isLastSibling):
                            if let move = movesByID[moveID] {
                                fileTreeRow(
                                    move: move,
                                    ancestorLastFlags: ancestorLastFlags,
                                    isLastSibling: isLastSibling
                                )
                            }
                        case .untouched(let names):
                            untouchedFoldersRow(names: names)
                        }
                    }
                }
                .padding(.leading, 8)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .agentTidyCard(
                theme: appState.appearanceTheme,
                accent: appState.accentPalette,
                isHighlighted: false,
                cornerRadius: 10
            )
            .padding(12)
        }
    }

    private func rootHeaderRow(summary: OrganizeFolderSummary) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: directory.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)

            Text("\(directory.lastPathComponent)/")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)

            statusBadge("Parent folder", tint: .secondary, backgroundOpacity: 0.10)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if summary.newCount > 0 {
                    statusBadge(
                        "\(summary.newCount) new",
                        tint: .green,
                        backgroundOpacity: 0.14
                    )
                }
                if summary.existingCount > 0 {
                    statusBadge(
                        "\(summary.existingCount) existing",
                        tint: .secondary,
                        backgroundOpacity: 0.10
                    )
                }
                if summary.conflictCount > 0 {
                    statusBadge(
                        "\(summary.conflictCount) conflict\(summary.conflictCount == 1 ? "" : "s")",
                        tint: .orange,
                        backgroundOpacity: 0.16
                    )
                }
            }
        }
        .padding(.bottom, 6)
    }

    private func folderTreeRow(
        node: OrganizeFolderNode,
        isExpanded: Bool,
        ancestorLastFlags: [Bool],
        isLastSibling: Bool
    ) -> some View {
        let isEditing = editingFolderPath == node.relativePath && editingListMoveID == nil
        let isHovered = hoveredFolderPath == node.relativePath
        let isDimmed = node.enabledFileCount == 0
        let folderTint: Color = node.hasConflictWithFile
            ? .orange
            : (node.isScreenshotBranch ? .purple : appState.accentPalette.color)
        let checkboxSymbol: String = node.enabledFileCount == node.totalFileCount
            ? "checkmark.square.fill"
            : (node.enabledFileCount == 0 ? "square" : "minus.square.fill")
        let countLabel: String = node.enabledFileCount == node.totalFileCount
            ? "\(node.totalFileCount) file\(node.totalFileCount == 1 ? "" : "s")"
            : "\(node.enabledFileCount)/\(node.totalFileCount) files"
        let renameHint: String? = node.wasRenamed
            ? (node.originalNames.count == 1 ? "was \(node.originalNames[0])" : "merged")
            : nil

        return HStack(spacing: 0) {
            TreeBranchLines(ancestorLastFlags: ancestorLastFlags, isLast: isLastSibling)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Button {
                        setFolderEnabled(node.relativePath, enabled: node.enabledFileCount < node.totalFileCount)
                    } label: {
                        Image(systemName: checkboxSymbol)
                            .font(.system(size: 13))
                            .foregroundStyle(node.enabledFileCount == 0 ? Color.secondary : appState.accentPalette.color)
                    }
                    .buttonStyle(.plain)
                    .help(node.enabledFileCount < node.totalFileCount ? "Include all files in \(node.name)" : "Exclude all files in \(node.name)")

                    Button {
                        toggleFolderExpanded(node.relativePath)
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.plain)
                    .help(isExpanded ? "Collapse folder" : "Expand folder")

                    Image(systemName: "folder.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(folderTint.opacity(isDimmed ? 0.5 : 0.95))

                    if isEditing {
                        inlineFolderEditor
                    } else {
                        Button {
                            startEditingFolder(path: node.relativePath)
                        } label: {
                            HStack(spacing: 5) {
                                Text("\(node.name)/")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(isDimmed ? .secondary : .primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "pencil")
                                    .font(.system(size: 10))
                                    .foregroundStyle(isHovered ? .primary : .secondary)
                                    .opacity(isHovered ? 0.9 : 0.45)
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.primary.opacity(isHovered ? 0.08 : 0.0))
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            hoveredFolderPath = hovering ? node.relativePath : (hoveredFolderPath == node.relativePath ? nil : hoveredFolderPath)
                        }
                        .help("Click to rename “\(node.name)”")
                    }

                    if node.hasConflictWithFile {
                        statusBadge("File conflict", tint: .orange, backgroundOpacity: 0.16)
                            .help("A file named “\(node.name)” already exists here. Rename this folder to avoid skipping files.")
                    } else if !node.existsOnDisk {
                        statusBadge("New", tint: .green, backgroundOpacity: 0.14)
                    } else {
                        statusBadge("Existing", tint: .secondary, backgroundOpacity: 0.10)
                    }

                    if let renameHint, !isEditing {
                        HStack(spacing: 3) {
                            Text(renameHint)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .help(node.originalNames.count > 1
                                      ? "Includes: \(node.originalNames.joined(separator: ", "))"
                                      : "Originally “\(node.originalNames.first ?? "")”")

                            Button {
                                resetFolderName(node.relativePath)
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Restore original folder name")
                        }
                    }

                    Spacer(minLength: 8)

                    Text("\(countLabel) · \(PathHelpers.formatBytes(node.totalBytes))")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if isEditing, let editingFolderError {
                    Text(editingFolderError)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .padding(.leading, 44)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isHovered || isEditing ? 0.045 : 0.02))
            )
            .padding(.leading, 4)
            .padding(.vertical, 2)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func fileTreeRow(
        move: OrganizeMove,
        ancestorLastFlags: [Bool],
        isLastSibling: Bool
    ) -> some View {
        let isRenamedFile = move.newFileName != move.originalFileName

        return HStack(spacing: 0) {
            TreeBranchLines(ancestorLastFlags: ancestorLastFlags, isLast: isLastSibling)

            HStack(spacing: 8) {
                Toggle("", isOn: Binding(
                    get: { lookupMove(id: move.id)?.isEnabled ?? false },
                    set: { setMoveEnabled(id: move.id, enabled: $0) }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .labelsHidden()

                Image(nsImage: NSWorkspace.shared.icon(forFile: move.sourcePath))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 18, height: 18)
                    .opacity(move.isEnabled ? 1.0 : 0.45)

                TextField(
                    move.originalFileName,
                    text: Binding(
                        get: { lookupMove(id: move.id)?.newFileName ?? move.newFileName },
                        set: { updateFileName(id: move.id, raw: $0) }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.caption)
                .frame(minWidth: 180, idealWidth: 260, maxWidth: 320)
                .opacity(move.isEnabled ? 1.0 : 0.6)
                .help("Target filename inside \(move.relativeFolder)/")

                if isRenamedFile {
                    Text("from \(move.originalFileName)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help("Original filename: \(move.originalFileName)")
                }

                Spacer(minLength: 8)

                Text(PathHelpers.formatBytes(move.fileSizeBytes))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .padding(.leading, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func untouchedFoldersRow(names: [String]) -> some View {
        let previewLimit = 4
        let shown = names.prefix(previewLimit).joined(separator: ", ")
        let extra = names.count > previewLimit ? ", +\(names.count - previewLimit) more" : ""
        let label = "\(names.count) existing folder\(names.count == 1 ? "" : "s") unchanged: \(shown)\(extra)"

        return HStack(spacing: 0) {
            TreeBranchLines(ancestorLastFlags: [], isLast: true)

            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(names.joined(separator: ", "))
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .padding(.leading, 4)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Flat List View

    private func flatListSection(plan current: OrganizePlan) -> some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(current.moves) { move in
                    moveRow(move: move)
                }
            }
            .padding(12)
        }
    }

    private func moveRow(move: OrganizeMove) -> some View {
        let isEditingThisFolder = editingFolderPath == move.relativeFolder && editingListMoveID == move.id
        let folderParent = (move.relativeFolder as NSString).deletingLastPathComponent

        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { lookupMove(id: move.id)?.isEnabled ?? false },
                set: { setMoveEnabled(id: move.id, enabled: $0) }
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

                if isEditingThisFolder {
                    HStack(spacing: 4) {
                        Text(folderParent.isEmpty ? "→" : "→ \(folderParent)/")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        inlineFolderEditor
                    }
                    if let editingFolderError {
                        Text(editingFolderError)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                } else {
                    HStack(spacing: 6) {
                        Button {
                            startEditingFolder(path: move.relativeFolder, listMoveID: move.id)
                        } label: {
                            HStack(spacing: 3) {
                                Text("→ \(move.relativeFolder)/")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(move.isScreenshot ? Color.purple : appState.accentPalette.color)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Image(systemName: "pencil")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                                    .opacity(0.6)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("Click to rename this destination folder")

                        Text(move.categoryLabel)
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            TextField(
                move.originalFileName,
                text: Binding(
                    get: { lookupMove(id: move.id)?.newFileName ?? move.newFileName },
                    set: { updateFileName(id: move.id, raw: $0) }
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

    // MARK: - Shared Controls

    private var inlineFolderEditor: some View {
        HStack(spacing: 4) {
            TextField("Folder name", text: $editingFolderDraft)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .font(.subheadline)
                .frame(minWidth: 140, idealWidth: 190, maxWidth: 230)
                .focused($isFolderFieldFocused)
                .onSubmit {
                    _ = commitFolderRename()
                }
                .onChange(of: editingFolderDraft) { _, _ in
                    if editingFolderError != nil {
                        editingFolderError = nil
                    }
                }

            Button {
                _ = commitFolderRename()
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(appState.accentPalette.color)
            }
            .buttonStyle(.plain)
            .help("Apply folder name")

            Button {
                cancelFolderRename()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Cancel rename")
        }
    }

    private func statusBadge(_ text: String, tint: Color, backgroundOpacity: Double) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(tint.opacity(backgroundOpacity)))
            .foregroundStyle(tint)
    }

    // MARK: - Footer

    private var footerSection: some View {
        let enabledCount = plan?.enabledMoves.count ?? 0
        let totalCount = plan?.moves.count ?? 0
        let summary = OrganizePlan.summarizeFolders(in: folderTree)
        let folderParts = folderSummaryText(summary)
        let allPaths = allFolderPaths(in: folderTree)
        let hasCollapsed = allPaths.contains { collapsedFolders.contains($0) }

        return HStack(spacing: 8) {
            if layout == .tree && !allPaths.isEmpty {
                Button(hasCollapsed ? "Expand All" : "Collapse All") {
                    if hasCollapsed {
                        collapsedFolders.removeAll()
                    } else {
                        collapsedFolders = Set(allPaths)
                    }
                }
                .controlSize(.small)
                .disabled(isLoading)
            }

            Button("Select All") { setAllEnabled(true) }
                .controlSize(.small)
                .disabled(totalCount == 0 || isLoading)
            Button("None") { setAllEnabled(false) }
                .controlSize(.small)
                .disabled(totalCount == 0 || isLoading)

            if totalCount > 0 {
                Text(folderParts.isEmpty
                     ? "\(enabledCount) of \(totalCount) selected"
                     : "\(enabledCount) of \(totalCount) selected · \(folderParts)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer()

            Button("Cancel") {
                if editingFolderPath != nil {
                    cancelFolderRename()
                } else {
                    onDismiss()
                }
            }
            .keyboardShortcut(.cancelAction)

            Button(enabledCount > 0 ? "Organize \(enabledCount) File\(enabledCount == 1 ? "" : "s")" : "Organize") {
                if editingFolderPath != nil {
                    guard commitFolderRename() else { return }
                }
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

    private func folderSummaryText(_ summary: OrganizeFolderSummary) -> String {
        var parts: [String] = []
        if summary.newCount > 0 {
            parts.append("\(summary.newCount) new folder\(summary.newCount == 1 ? "" : "s")")
        }
        if summary.existingCount > 0 {
            parts.append("\(summary.existingCount) existing")
        }
        if summary.conflictCount > 0 {
            parts.append("\(summary.conflictCount) conflict\(summary.conflictCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: ", ")
    }

    // MARK: - Tree Helpers & State Updates

    private func flattenedRows() -> [TreeRow] {
        var rows: [TreeRow] = []
        let hasUntouched = !untouchedFolders.isEmpty

        func appendNodes(_ nodes: [OrganizeFolderNode], ancestorLastFlags: [Bool], hasTrailingSibling: Bool) {
            for (index, node) in nodes.enumerated() {
                let isLast = !hasTrailingSibling && index == nodes.count - 1
                let isExpanded = !collapsedFolders.contains(node.relativePath)
                rows.append(.folder(
                    node: node,
                    isExpanded: isExpanded,
                    ancestorLastFlags: ancestorLastFlags,
                    isLastSibling: isLast
                ))
                guard isExpanded else { continue }
                let childAncestors = ancestorLastFlags + [isLast]
                appendNodes(node.subfolders, ancestorLastFlags: childAncestors, hasTrailingSibling: !node.moveIDs.isEmpty)
                for (fileIndex, moveID) in node.moveIDs.enumerated() {
                    rows.append(.file(
                        moveID: moveID,
                        ancestorLastFlags: childAncestors,
                        isLastSibling: fileIndex == node.moveIDs.count - 1
                    ))
                }
            }
        }

        appendNodes(folderTree, ancestorLastFlags: [], hasTrailingSibling: hasUntouched)
        if hasUntouched {
            rows.append(.untouched(names: untouchedFolders))
        }
        return rows
    }

    private func allFolderPaths(in nodes: [OrganizeFolderNode]) -> [String] {
        var paths: [String] = []
        for node in nodes {
            paths.append(node.relativePath)
            paths.append(contentsOf: allFolderPaths(in: node.subfolders))
        }
        return paths
    }

    private func rebuildTree() {
        guard let current = plan else {
            folderTree = []
            untouchedFolders = []
            return
        }
        folderTree = current.directoryTree()
        untouchedFolders = current.untouchedExistingSubfolders()
    }

    private func lookupMove(id: UUID) -> OrganizeMove? {
        plan?.moves.first(where: { $0.id == id })
    }

    private func currentFolderOverrides() -> [String: String] {
        guard let current = plan else { return [:] }
        var overrides: [String: String] = [:]
        for move in current.moves where move.isFolderRenamed {
            overrides[move.originalRelativeFolder] = move.relativeFolder
        }
        return overrides
    }

    private func reloadPlan() {
        if editingFolderPath != nil && !commitFolderRename() {
            cancelFolderRename()
        }
        let preservedOverrides = currentFolderOverrides()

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
                var built = try InPlaceOrganizer.plan(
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
                built.applyFolderOverrides(preservedOverrides)
                let finalPlan = built
                let tree = finalPlan.directoryTree()
                let untouched = finalPlan.untouchedExistingSubfolders()
                await MainActor.run {
                    guard loadToken == token else { return }
                    plan = finalPlan
                    folderTree = tree
                    untouchedFolders = untouched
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

    private func toggleFolderExpanded(_ relativePath: String) {
        if collapsedFolders.contains(relativePath) {
            collapsedFolders.remove(relativePath)
        } else {
            collapsedFolders.insert(relativePath)
        }
    }

    private func startEditingFolder(path: String, listMoveID: UUID? = nil) {
        if let active = editingFolderPath, active != path || editingListMoveID != listMoveID {
            guard commitFolderRename() else { return }
        }
        editingFolderPath = path
        editingListMoveID = listMoveID
        editingFolderDraft = (path as NSString).lastPathComponent
        editingFolderError = nil
        Task { @MainActor in
            isFolderFieldFocused = true
        }
    }

    @discardableResult
    private func commitFolderRename() -> Bool {
        guard let oldPath = editingFolderPath else { return true }
        let currentName = (oldPath as NSString).lastPathComponent
        let trimmed = editingFolderDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == currentName {
            cancelFolderRename()
            return true
        }
        guard InPlaceOrganizer.sanitizedFolderComponent(editingFolderDraft) != nil else {
            editingFolderError = "Enter a valid folder name without / or a leading dot."
            return false
        }
        guard var current = plan, let newPath = current.renameFolder(at: oldPath, to: editingFolderDraft) else {
            editingFolderError = "Could not rename folder."
            return false
        }
        migrateCollapsedFolders(from: oldPath, to: newPath)
        plan = current
        cancelFolderRename()
        rebuildTree()
        return true
    }

    private func cancelFolderRename() {
        editingFolderPath = nil
        editingListMoveID = nil
        editingFolderDraft = ""
        editingFolderError = nil
        isFolderFieldFocused = false
    }

    private func migrateCollapsedFolders(from oldPath: String, to newPath: String) {
        let oldParts = oldPath.split(separator: "/").map(String.init)
        let oldLower = oldParts.joined(separator: "/").lowercased()
        var updated = Set<String>()
        for entry in collapsedFolders {
            let parts = entry.split(separator: "/").map(String.init)
            let entryLower = parts.joined(separator: "/").lowercased()
            if entryLower == oldLower {
                updated.insert(newPath)
            } else if parts.count > oldParts.count,
                      parts.prefix(oldParts.count).joined(separator: "/").lowercased() == oldLower {
                let suffix = parts.dropFirst(oldParts.count).joined(separator: "/")
                updated.insert("\(newPath)/\(suffix)")
            } else {
                updated.insert(entry)
            }
        }
        collapsedFolders = updated
    }

    private func resetFolderName(_ relativePath: String) {
        if editingFolderPath == relativePath {
            cancelFolderRename()
        }
        guard var current = plan else { return }
        current.resetFolderName(at: relativePath)
        plan = current
        rebuildTree()
    }

    private func resetAllFolderNames() {
        cancelFolderRename()
        guard var current = plan else { return }
        current.resetAllFolderNames()
        plan = current
        rebuildTree()
    }

    private func setAllEnabled(_ enabled: Bool) {
        guard var current = plan else { return }
        for index in current.moves.indices {
            current.moves[index].isEnabled = enabled
        }
        plan = current
        rebuildTree()
    }

    private func setFolderEnabled(_ relativePath: String, enabled: Bool) {
        guard var current = plan else { return }
        current.setFolderEnabled(relativePath, enabled: enabled)
        plan = current
        rebuildTree()
    }

    private func setMoveEnabled(id: UUID, enabled: Bool) {
        guard var current = plan, let index = current.moves.firstIndex(where: { $0.id == id }) else { return }
        current.moves[index].isEnabled = enabled
        plan = current
        rebuildTree()
    }

    private func updateFileName(id: UUID, raw: String) {
        guard var current = plan, let index = current.moves.firstIndex(where: { $0.id == id }) else { return }
        current.moves[index].newFileName = raw
        current.recomputeDestinationPath(at: index)
        plan = current
    }
}

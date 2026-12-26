import AppKit
import SwiftUI

/// Settings tab providing:
/// 1. **Storage Map** — interactive category-wise donut chart + ranked folder/file explorer
///    that includes hidden directories (`~/.ollama`, `~/.cache/huggingface`, `~/.lmstudio`)
///    and highlights AI / Local LLMs prominently.
/// 2. **Disk Cleanup** — safe-to-Trash scanner for caches, logs, DerivedData, package caches,
///    and installers in Downloads (never touching personal files or local LLM folders).
struct StorageSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var model: StorageScanModel

    private enum ExplorerRow: Identifiable {
        case folder(StorageFolderEntry, displayBytes: Int64, denominator: Int64)
        case file(StorageFileEntry, denominator: Int64)

        var id: String {
            switch self {
            case .folder(let entry, _, _): return "d:\(entry.path)"
            case .file(let entry, _): return "f:\(entry.path)"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().opacity(0.5)

            switch model.activeTab {
            case .storage:
                storageMapTab
            case .cleanup:
                diskCleanupTab
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 16) {
            Picker("Section", selection: $model.activeTab) {
                ForEach(StorageScanModel.SubTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)

            Spacer()

            if let volume = VolumeSummary.read(for: model.targetPath) ?? VolumeSummary.read(for: "/") {
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(volume.name): \(PathHelpers.formatBytes(volume.usedBytes)) used of \(PathHelpers.formatBytes(volume.totalBytes)) (\(PathHelpers.formatBytes(volume.availableBytes)) free)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    UsageBarView(
                        fraction: volume.usedFraction,
                        color: volume.usedFraction >= 0.9 ? .red : (volume.usedFraction >= 0.75 ? .orange : appState.accentPalette.color),
                        height: 6
                    )
                    .frame(width: 260)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: - Storage Map Tab

    private var storageMapTab: some View {
        VStack(spacing: 10) {
            scanControlsRow

            if model.isScanning {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(model.scanStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 20)
            } else if model.scanResult == nil {
                Text(model.scanStatusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
            }

            if let result = model.scanResult, result.aiModelBytes > 0 {
                aiHighlightBanner(result: result)
                    .padding(.horizontal, 20)
            }

            HStack(alignment: .top, spacing: 16) {
                leftChartColumn
                    .frame(width: 276)
                rightExplorerColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, (model.scanResult?.skippedCount ?? 0) > 0 || model.scanResult?.wasCancelled == true ? 4 : 14)

            if let result = model.scanResult, (result.skippedCount > 0 || result.wasCancelled) {
                storageFooter(result: result)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }
        }
        .padding(.top, 10)
    }

    private var scanControlsRow: some View {
        let home = NSHomeDirectory()
        let presets: [(label: String, path: String)] = [
            ("Home (~)", home),
            ("Desktop", (home as NSString).appendingPathComponent("Desktop")),
            ("Downloads", (home as NSString).appendingPathComponent("Downloads")),
            ("Documents", (home as NSString).appendingPathComponent("Documents")),
            ("Library (~/Library)", (home as NSString).appendingPathComponent("Library")),
            ("Whole Disk (/)", "/")
        ]
        let isCustom = !presets.contains(where: { $0.path == model.targetPath })

        return HStack(spacing: 12) {
            Picker("Folder", selection: Binding(
                get: { model.targetPath },
                set: { newValue in
                    if newValue == "__choose__" {
                        chooseCustomScanFolder()
                    } else {
                        model.targetPath = InPlaceOrganizer.normalizedPath(URL(fileURLWithPath: newValue))
                    }
                }
            )) {
                if isCustom {
                    Text(PathHelpers.abbreviatePath(model.targetPath)).tag(model.targetPath)
                    Divider()
                }
                ForEach(presets, id: \.path) { preset in
                    Text(preset.label).tag(preset.path)
                }
                Divider()
                Text("Choose Folder…").tag("__choose__")
            }
            .labelsHidden()
            .frame(width: 205)

            Toggle("Include hidden folders", isOn: $model.includeHidden)
                .toggleStyle(.checkbox)
                .font(.subheadline)
                .help("Includes dot-folders such as ~/.ollama, ~/.cache/huggingface, and ~/.lmstudio where local LLMs are stored.")

            Spacer()

            if model.isScanning {
                Button("Stop") {
                    model.cancelStorageScan()
                }
                .buttonStyle(.bordered)
            } else {
                Button(model.scanResult == nil ? "Scan" : "Rescan") {
                    model.startStorageScan()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20)
    }

    private func aiHighlightBanner(result: StorageScanResult) -> some View {
        let folders = result.aiModelFolders
        let sample = folders.prefix(2).map { PathHelpers.abbreviatePath($0.path) }.joined(separator: ", ")
        let extra = folders.count > 2 ? " (+\(folders.count - 2) more)" : ""
        let isFiltered = model.selectedCategory == .aiModels

        return HStack(spacing: 8) {
            Image(systemName: "cpu")
                .foregroundStyle(StorageCategory.aiModels.color)
            Text("AI & Local LLMs: \(PathHelpers.formatBytes(result.aiModelBytes))\(sample.isEmpty ? "" : " in \(sample)\(extra)")")
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button(isFiltered ? "Show All" : "Show") {
                withAnimation(.spring(duration: 0.2)) {
                    model.selectedCategory = isFiltered ? nil : .aiModels
                    if model.explorerMode == .browse {
                        model.explorerMode = .folders
                    }
                }
            }
            .controlSize(.mini)
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(StorageCategory.aiModels.color.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(StorageCategory.aiModels.color.opacity(0.32), lineWidth: 1)
                )
        )
    }

    private var currentScopePath: String? {
        guard let result = model.scanResult, model.explorerMode == .browse else { return nil }
        return model.browsePath ?? result.rootPath
    }

    private var currentSlices: [StorageSlice] {
        model.scanResult?.slices(forFolder: currentScopePath) ?? []
    }

    private var currentScopeBytes: Int64 {
        guard let result = model.scanResult else { return 0 }
        if let scope = currentScopePath, let folder = result.foldersByPath[scope] {
            return folder.totalBytes
        }
        return result.totalBytes
    }

    private var currentScopeTitle: String {
        guard let result = model.scanResult else { return "Scanned" }
        let path = currentScopePath ?? result.rootPath
        return path == "/" ? "/" : (path as NSString).lastPathComponent
    }

    private var leftChartColumn: some View {
        VStack(spacing: 8) {
            StorageDonutChartView(
                slices: currentSlices,
                totalBytes: currentScopeBytes,
                centerTitle: currentScopeTitle,
                selectedCategory: $model.selectedCategory,
                hoveredCategory: $model.hoveredCategory
            )
            .frame(width: 212, height: 212)

            if !currentSlices.isEmpty {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(currentSlices) { slice in
                            legendRow(slice)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer()
            }
        }
    }

    private func legendRow(_ slice: StorageSlice) -> some View {
        let isSelected = model.selectedCategory == slice.category
        let isHovered = model.hoveredCategory == slice.category

        return HStack(spacing: 7) {
            Circle()
                .fill(slice.category.color)
                .frame(width: 9, height: 9)
            Text(slice.category.displayName)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(PathHelpers.formatBytes(slice.bytes))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            Text(StorageFormatting.percentString(slice.fraction))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 34, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected
                      ? appState.accentPalette.color.opacity(0.16)
                      : (isHovered ? Color.primary.opacity(0.06) : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.12)) {
                if inside {
                    model.hoveredCategory = slice.category
                } else if model.hoveredCategory == slice.category {
                    model.hoveredCategory = nil
                }
            }
        }
        .onTapGesture {
            withAnimation(.spring(duration: 0.2)) {
                model.selectedCategory = isSelected ? nil : slice.category
            }
        }
    }

    private var rightExplorerColumn: some View {
        let rows = buildExplorerRows()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Picker("View", selection: $model.explorerMode) {
                    ForEach(StorageScanModel.ExplorerMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .onChange(of: model.explorerMode) { _, newMode in
                    if newMode == .browse && model.browsePath == nil {
                        model.browsePath = model.scanResult?.rootPath
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    TextField("Filter (e.g. llm, gguf)", text: $model.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.caption)
                    if !model.searchQuery.isEmpty {
                        Button {
                            model.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .frame(width: 175)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
            }

            if model.explorerMode == .browse, let result = model.scanResult {
                let current = model.browsePath ?? result.rootPath
                HStack(spacing: 6) {
                    Button {
                        navigateUp(rootPath: result.rootPath)
                    } label: {
                        Label("Up", systemImage: "chevron.up")
                            .font(.caption)
                    }
                    .controlSize(.small)
                    .disabled(current == result.rootPath)

                    Text(PathHelpers.abbreviatePath(current))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
            }

            if let cat = model.selectedCategory {
                Button {
                    withAnimation(.spring(duration: 0.2)) {
                        model.selectedCategory = nil
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(cat.color)
                            .frame(width: 7, height: 7)
                        Text("Category: \(cat.displayName)")
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(cat.color.opacity(0.16)))
                }
                .buttonStyle(.plain)
            }

            Group {
                if rows.isEmpty {
                    VStack(spacing: 6) {
                        Text(model.isScanning
                             ? "Scanning folders…"
                             : (model.scanResult == nil
                                ? "Click Scan above to see which folders take up the most space."
                                : "No matching folders or files."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(rows) { row in
                                explorerRowView(row)
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .agentTidyCard(
                theme: appState.appearanceTheme,
                accent: appState.accentPalette,
                isHighlighted: false,
                cornerRadius: 10
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func buildExplorerRows() -> [ExplorerRow] {
        guard let result = model.scanResult else { return [] }
        switch model.explorerMode {
        case .folders:
            let denom = max(1, model.selectedCategory.map { cat in
                currentSlices.first(where: { $0.category == cat })?.bytes ?? 0
            } ?? result.totalBytes)
            return result.significantFolders(category: model.selectedCategory, query: model.searchQuery, limit: 150)
                .map { .folder($0, displayBytes: $0.bytes(for: model.selectedCategory), denominator: denom) }

        case .files:
            let denom = max(1, model.selectedCategory.map { cat in
                currentSlices.first(where: { $0.category == cat })?.bytes ?? 0
            } ?? result.totalBytes)
            return result.filteredFiles(category: model.selectedCategory, query: model.searchQuery, limit: 200)
                .map { .file($0, denominator: denom) }

        case .browse:
            let current = model.browsePath ?? result.rootPath
            let needle = model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let folderEntry = result.foldersByPath[current]
            let denom = max(1, folderEntry?.totalBytes ?? result.totalBytes)
            var items: [(row: ExplorerRow, bytes: Int64)] = []

            for childPath in folderEntry?.childFolderPaths ?? [] {
                guard let child = result.foldersByPath[childPath], child.totalBytes > 0 else { continue }
                let size = child.bytes(for: model.selectedCategory)
                guard size > 0 else { continue }
                if !needle.isEmpty && !child.name.lowercased().contains(needle) { continue }
                items.append((.folder(child, displayBytes: size, denominator: denom), size))
            }

            let url = URL(fileURLWithPath: current, isDirectory: true)
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
            if let children = try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: keys,
                options: model.includeHidden ? [] : [.skipsHiddenFiles]
            ) {
                for child in children {
                    guard let values = try? child.resourceValues(forKeys: Set(keys)),
                          values.isDirectory != true, values.isSymbolicLink != true else { continue }
                    let name = child.lastPathComponent
                    if !needle.isEmpty && !name.lowercased().contains(needle) { continue }
                    let bytes = StorageScanner.allocatedByteSize(values)
                    let cat = StorageClassifier.classify(filePath: child.path, fileName: name)
                    if let filter = model.selectedCategory, cat != filter { continue }
                    items.append((
                        .file(StorageFileEntry(path: child.path, name: name, bytes: bytes, category: cat, isHidden: name.hasPrefix(".")), denominator: denom),
                        bytes
                    ))
                }
            }
            return items.sorted { $0.bytes > $1.bytes }.map(\.row)
        }
    }

    private func explorerRowView(_ row: ExplorerRow) -> some View {
        let path: String
        let title: String
        let subtitle: String
        let bytes: Int64
        let denominator: Int64
        let category: StorageCategory
        let isFolder: Bool
        let isHidden: Bool

        switch row {
        case .folder(let entry, let displayBytes, let denom):
            path = entry.path
            title = entry.name
            subtitle = "\(PathHelpers.abbreviatePath(entry.path)) · \(entry.dominantCategory.displayName) · \(entry.fileCount) file\(entry.fileCount == 1 ? "" : "s")"
            bytes = displayBytes
            denominator = denom
            category = model.selectedCategory ?? entry.dominantCategory
            isFolder = true
            isHidden = entry.isHidden || entry.hasHiddenComponent
        case .file(let entry, let denom):
            path = entry.path
            title = entry.name
            let parent = (entry.path as NSString).deletingLastPathComponent
            subtitle = "\(PathHelpers.abbreviatePath(parent)) · \(entry.category.displayName)"
            bytes = entry.bytes
            denominator = denom
            category = entry.category
            isFolder = false
            isHidden = entry.isHidden
        }

        let fraction = denominator > 0 ? Double(bytes) / Double(denominator) : 0

        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if isHidden {
                            Text("hidden")
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(PathHelpers.formatBytes(bytes))
                        .font(.caption.weight(.semibold).monospacedDigit())
                    Text(StorageFormatting.percentString(fraction))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 4) {
                    if isFolder {
                        Button {
                            model.browsePath = path
                            model.explorerMode = .browse
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Open folder breakdown")
                    }

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Show in Finder")

                    Button {
                        confirmTrashStorageItem(path: path, name: title, bytes: bytes, isFolder: isFolder, category: category)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Move to Trash…")
                }
            }

            UsageBarView(fraction: fraction, color: category.color, height: 3)
                .padding(.leading, 30)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.03))
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if isFolder {
                model.browsePath = path
                model.explorerMode = .browse
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        }
        .help(path)
    }

    private func storageFooter(result: StorageScanResult) -> some View {
        var parts: [String] = []
        if result.wasCancelled { parts.append("Scan stopped early (partial results).") }
        if result.skippedCount > 0 {
            parts.append("\(result.skippedCount) protected folder\(result.skippedCount == 1 ? "" : "s") skipped.")
        }
        let summary = parts.joined(separator: " ")

        return HStack {
            Text(summary)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            if result.skippedCount > 0 {
                Button("Open Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.mini)
            }
        }
    }

    private func navigateUp(rootPath: String) {
        guard let current = model.browsePath, current != rootPath else { return }
        let parent = InPlaceOrganizer.normalizedPath(URL(fileURLWithPath: current).deletingLastPathComponent())
        model.browsePath = parent.hasPrefix(rootPath) ? parent : rootPath
    }

    private func chooseCustomScanFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = "Choose a folder to inspect its disk usage."
        panel.prompt = "Select"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            model.inspectDirectory(url.path)
        }
    }

    private func confirmTrashStorageItem(path: String, name: String, bytes: Int64, isFolder: Bool, category: StorageCategory) {
        let alert = NSAlert()
        alert.messageText = "Move “\(name)” to the Trash?"
        alert.informativeText = "\(PathHelpers.abbreviatePath(path))\nSize: \(PathHelpers.formatBytes(bytes))\n\n\(isFolder ? "The folder and all of its contents" : "This file") will be moved to the Trash. You can put it back from Finder until you empty the Trash."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            model.scanResult?.removing(path: path, fileBytes: isFolder ? nil : bytes, fileCategory: isFolder ? nil : category)
            if let current = model.browsePath, current == path || current.hasPrefix(path + "/") {
                model.browsePath = model.scanResult?.rootPath
            }
            appState.recordDiskCleanupReclaimed(bytes: bytes, label: "Storage Map", detail: "Moved \(name) to Trash (\(PathHelpers.formatBytes(bytes)))", path: path)
        } catch {
            let err = NSAlert()
            err.messageText = "Could not move “\(name)” to the Trash"
            err.informativeText = error.localizedDescription
            err.alertStyle = .warning
            err.runModal()
        }
    }

    // MARK: - Disk Cleanup Tab

    private var diskCleanupTab: some View {
        let reclaimable = model.cleanupGroups.filter { !$0.isTrash }.reduce(Int64(0)) { $0 + $1.totalBytes }
        let selectedBytes = model.cleanupGroups.filter { $0.isSelected && !$0.isTrash }.reduce(Int64(0)) { $0 + $1.totalBytes }
        let selectedItems = model.cleanupGroups.filter { $0.isSelected && !$0.isTrash }.reduce(0) { $0 + $1.entries.count }
        let selectedGroup = model.cleanupGroups.first { $0.category == model.selectedCleanupCategory }

        return VStack(alignment: .leading, spacing: 10) {
            Text("Selected items are moved safely to the Trash — nothing is permanently deleted until you empty it. Local LLM folders and personal files are never included here; review them in Storage Map.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button(model.isScanningCleanup ? "Scanning…" : (model.hasScannedCleanup ? "Rescan" : "Scan for Cleanup")) {
                    model.startCleanupScan()
                }
                .disabled(model.isScanningCleanup)

                if model.hasScannedCleanup {
                    Text("Found \(PathHelpers.formatBytes(reclaimable)) · Selected \(PathHelpers.formatBytes(selectedBytes)) (\(selectedItems) items)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Move Selected to Trash…") {
                    confirmCleanSelected()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedItems == 0 || model.isScanningCleanup)
            }

            if let message = model.lastCleanupMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(appState.accentPalette.color)
            }

            Group {
                if !model.hasScannedCleanup {
                    VStack {
                        Text(model.isScanningCleanup ? "Measuring caches, logs, and installers…" : "Click “Scan for Cleanup” to inspect reclaimable space.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(model.cleanupGroups) { group in
                                cleanupGroupRow(group)
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .frame(height: 230)
            .agentTidyCard(
                theme: appState.appearanceTheme,
                accent: appState.accentPalette,
                isHighlighted: false,
                cornerRadius: 10
            )

            Text(selectedGroup.map { "\($0.category.title) — largest items (\($0.entries.count) total)" } ?? "Items in selected category")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Group {
                if let entries = selectedGroup?.entries, !entries.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(entries.prefix(80)) { entry in
                                cleanupDetailRow(entry, isTrash: selectedGroup?.isTrash ?? false)
                            }
                        }
                        .padding(8)
                    }
                } else {
                    VStack {
                        Text(model.hasScannedCleanup ? "Select a non-empty category above to inspect individual items." : "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .agentTidyCard(
                theme: appState.appearanceTheme,
                accent: appState.accentPalette,
                isHighlighted: false,
                cornerRadius: 10
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func cleanupGroupRow(_ group: DiskCleanupGroup) -> some View {
        let canToggle = !group.isTrash && group.isReadable && group.totalBytes > 0
        let isFocused = model.selectedCleanupCategory == group.category

        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { group.isSelected },
                set: { model.toggleCleanupGroup(group.category, isSelected: $0) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!canToggle)

            VStack(alignment: .leading, spacing: 1) {
                Text(group.category.title)
                    .font(.caption.weight(.semibold))
                Text(group.isReadable ? group.category.summary : (group.errorMessage ?? "Permission required to inspect this folder."))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 1) {
                Text(!group.isReadable ? "Protected" : (group.totalBytes == 0 ? "Empty" : PathHelpers.formatBytes(group.totalBytes)))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(group.totalBytes > 0 ? .primary : .secondary)
                if group.isReadable && group.itemCount > 0 {
                    Text("\(group.itemCount) item\(group.itemCount == 1 ? "" : "s")")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

            Button(group.isTrash ? "Open Trash" : "Show") {
                if let existing = group.rootPaths.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: existing))
                }
            }
            .controlSize(.small)
            .disabled(!group.rootPaths.contains { FileManager.default.fileExists(atPath: $0) })
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isFocused ? appState.accentPalette.color.opacity(0.12) : Color.primary.opacity(0.025))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedCleanupCategory = group.category
        }
    }

    private func cleanupDetailRow(_ entry: DiskCleanupEntry, isTrash: Bool) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 18, height: 18)

            Text("\(entry.name) — \(PathHelpers.abbreviatePath(entry.path))")
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(entry.path)

            Text(PathHelpers.formatBytes(entry.bytes))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Show in Finder")

            if !isTrash {
                Button {
                    do {
                        try FileManager.default.trashItem(at: URL(fileURLWithPath: entry.path), resultingItemURL: nil)
                        appState.recordDiskCleanupReclaimed(bytes: entry.bytes, label: "Disk Cleanup", detail: "Moved \(entry.name) to Trash (\(PathHelpers.formatBytes(entry.bytes)))", path: entry.path)
                        model.startCleanupScan()
                    } catch {
                        model.lastCleanupMessage = "Could not move \(entry.name) to Trash: \(error.localizedDescription)"
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Move to Trash")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
    }

    private func confirmCleanSelected() {
        let entries = model.cleanupGroups.filter { $0.isSelected && !$0.isTrash }.flatMap(\.entries)
        guard !entries.isEmpty else { return }
        let total = entries.reduce(Int64(0)) { $0 + $1.bytes }

        let alert = NSAlert()
        alert.messageText = "Move \(entries.count) item\(entries.count == 1 ? "" : "s") (\(PathHelpers.formatBytes(total))) to the Trash?"
        alert.informativeText = "Apps will rebuild their caches when needed. Nothing is permanently deleted until you empty the Trash in Finder."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        var movedBytes: Int64 = 0
        var movedCount = 0
        var failedCount = 0
        for entry in entries {
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: entry.path), resultingItemURL: nil)
                movedBytes += entry.bytes
                movedCount += 1
            } catch {
                failedCount += 1
            }
        }

        if movedBytes > 0 {
            appState.recordDiskCleanupReclaimed(
                bytes: movedBytes,
                label: "Disk Cleanup",
                detail: "Moved \(movedCount) item\(movedCount == 1 ? "" : "s") to Trash (\(PathHelpers.formatBytes(movedBytes)))",
                path: ""
            )
        }
        model.lastCleanupMessage = failedCount == 0
            ? "Moved \(movedCount) item\(movedCount == 1 ? "" : "s") (\(PathHelpers.formatBytes(movedBytes))) to the Trash."
            : "Moved \(movedCount) item\(movedCount == 1 ? "" : "s") (\(PathHelpers.formatBytes(movedBytes))) to the Trash. \(failedCount) could not be moved (possibly in use)."
        model.startCleanupScan()
    }
}

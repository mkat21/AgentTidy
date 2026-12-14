import SwiftUI

/// Tab 2: Project & Sorting Rules — add, edit, reorder, delete, and toggle custom routing rules.
struct SortingRulesSettingsView: View {
    @EnvironmentObject private var appState: AppState

    @State private var editingRule: SortingRule?
    @State private var isAddingNewRule = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Project & File Sorting Rules")
                        .font(.headline)
                    Text("Rules run top-to-bottom on debounced file arrivals. Drag rows to change priority.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reset Defaults") {
                    appState.resetDefaultRules()
                }
                .controlSize(.small)

                Button {
                    isAddingNewRule = true
                } label: {
                    Label("Add Rule", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if appState.rules.isEmpty {
                ContentUnavailableView(
                    "No Sorting Rules",
                    systemImage: "tray",
                    description: Text("Add a rule to route project files or organize stray Desktop items automatically.")
                )
            } else {
                List {
                    ForEach(appState.rules) { rule in
                        RuleListRow(
                            rule: rule,
                            onToggle: { enabled in
                                var copy = rule
                                copy.isEnabled = enabled
                                appState.updateRule(copy)
                            },
                            onEdit: {
                                editingRule = rule
                            },
                            onDelete: {
                                if let idx = appState.rules.firstIndex(where: { $0.id == rule.id }) {
                                    appState.deleteRules(at: IndexSet(integer: idx))
                                }
                            }
                        )
                    }
                    .onMove { source, destination in
                        appState.moveRules(from: source, to: destination)
                    }
                    .onDelete { offsets in
                        appState.deleteRules(at: offsets)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .sheet(isPresented: $isAddingNewRule) {
            RuleEditorSheet(
                existingRule: nil,
                bookmarkManager: appState.bookmarkManager
            ) { newRule in
                appState.addRule(newRule)
            }
        }
        .sheet(item: $editingRule) { rule in
            RuleEditorSheet(
                existingRule: rule,
                bookmarkManager: appState.bookmarkManager
            ) { updated in
                appState.updateRule(updated)
            }
        }
    }
}

private struct RuleListRow: View {
    let rule: SortingRule
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { rule.isEnabled },
                set: { onToggle($0) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(rule.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(rule.isEnabled ? .primary : .secondary)

                    Text(rule.matchType.displayName)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                        .foregroundStyle(Color.accentColor)

                    if rule.minimumAgeHours > 0 {
                        Text("> \(rule.minimumAgeHours)h")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.orange.opacity(0.15)))
                            .foregroundStyle(.orange)
                    }
                }

                HStack(spacing: 4) {
                    if !rule.pattern.isEmpty {
                        Text("Match: \(rule.pattern)")
                            .lineLimit(1)
                        Text("→")
                    }
                    Text(rule.destinationPath)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Edit", action: onEdit)
                .controlSize(.small)

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Delete rule")
        }
        .padding(.vertical, 4)
    }
}

private struct RuleEditorSheet: View {
    let existingRule: SortingRule?
    let bookmarkManager: FolderBookmarkManager
    let onSave: (SortingRule) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var isEnabled: Bool
    @State private var matchType: RuleMatchType
    @State private var pattern: String
    @State private var watchDownloads: Bool
    @State private var watchDesktop: Bool
    @State private var destinationPath: String
    @State private var minimumAgeHours: Int
    @State private var categorizeByFileType: Bool
    @State private var useDateSubfolder: Bool

    init(
        existingRule: SortingRule?,
        bookmarkManager: FolderBookmarkManager,
        onSave: @escaping (SortingRule) -> Void
    ) {
        self.existingRule = existingRule
        self.bookmarkManager = bookmarkManager
        self.onSave = onSave

        let initial = existingRule ?? SortingRule(
            name: "New Project Rule",
            isEnabled: true,
            matchType: .keywords,
            pattern: "Invoice, Design",
            sourceFolders: [.downloads, .desktop],
            destinationPath: "~/Documents/Projects/<ProjectName>",
            minimumAgeHours: 0,
            categorizeByFileType: false,
            useDateSubfolder: false
        )

        _name = State(initialValue: initial.name)
        _isEnabled = State(initialValue: initial.isEnabled)
        _matchType = State(initialValue: initial.matchType)
        _pattern = State(initialValue: initial.pattern)
        _watchDownloads = State(initialValue: initial.sourceFolders.contains(.downloads))
        _watchDesktop = State(initialValue: initial.sourceFolders.contains(.desktop))
        _destinationPath = State(initialValue: initial.destinationPath)
        _minimumAgeHours = State(initialValue: initial.minimumAgeHours)
        _categorizeByFileType = State(initialValue: initial.categorizeByFileType)
        _useDateSubfolder = State(initialValue: initial.useDateSubfolder)
    }

    private var canSave: Bool {
        let hasName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasDest = !destinationPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasSource = watchDownloads || watchDesktop
        let hasPattern = matchType == .strayDesktop || !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasName && hasDest && hasSource && hasPattern
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(existingRule == nil ? "Add Sorting Rule" : "Edit Sorting Rule")
                    .font(.headline)
                Spacer()
            }
            .padding(16)

            Divider()

            Form {
                TextField("Rule Name", text: $name)

                Picker("Match Condition", selection: $matchType) {
                    ForEach(RuleMatchType.allCases) { type in
                        Text(type.displayName).tag(type)
                    }
                }

                if matchType != .strayDesktop {
                    TextField("Pattern", text: $pattern, prompt: Text(matchType.patternPlaceholder))
                }

                Text(matchType.helpText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Text("Watch Folders")
                    Spacer()
                    Toggle("Downloads", isOn: $watchDownloads)
                        .toggleStyle(.checkbox)
                    Toggle("Desktop", isOn: $watchDesktop)
                        .toggleStyle(.checkbox)
                }

                HStack {
                    TextField("Destination Folder", text: $destinationPath)
                        .font(.system(.body, design: .monospaced))
                    Button("Choose...") {
                        if let picked = bookmarkManager.pickDirectory(
                            title: "Choose Destination Folder",
                            message: "Select where matched files should be moved.",
                            startingAt: PathHelpers.expandPath(destinationPath)
                        ) {
                            destinationPath = PathHelpers.abbreviatePath(picked)
                        }
                    }
                }

                Stepper("Minimum File Age: \(minimumAgeHours) hour\(minimumAgeHours == 1 ? "" : "s")", value: $minimumAgeHours, in: 0...720)

                Toggle("Append YYYY-MM date subfolder", isOn: $useDateSubfolder)
                Toggle("Categorize into subfolders (Documents, Images, Installers, Archives)", isOn: $categorizeByFileType)
                Toggle("Rule Enabled", isOn: $isEnabled)
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(existingRule == nil ? "Add Rule" : "Save Changes") {
                    var sources: [WatchedFolderKind] = []
                    if watchDownloads { sources.append(.downloads) }
                    if watchDesktop { sources.append(.desktop) }

                    let rule = SortingRule(
                        id: existingRule?.id ?? UUID(),
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        isEnabled: isEnabled,
                        matchType: matchType,
                        pattern: pattern.trimmingCharacters(in: .whitespacesAndNewlines),
                        sourceFolders: sources,
                        destinationPath: destinationPath.trimmingCharacters(in: .whitespacesAndNewlines),
                        minimumAgeHours: minimumAgeHours,
                        categorizeByFileType: categorizeByFileType,
                        useDateSubfolder: useDateSubfolder
                    )
                    onSave(rule)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding(14)
        }
        .frame(width: 520, height: 470)
    }
}

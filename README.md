# AgentTidy (`TidyMac.app`)

**AgentTidy** is a lightweight, native macOS 14.0+ (Sonoma and later) menu bar utility built with **Swift 5.10+ and SwiftUI** that keeps `~/Downloads`, `~/Desktop`, and `/Applications` clean automatically.

## Key Features

- **Menu Bar Utility (`MenuBarExtra` `.window` style, `LSUIElement = YES`):**
  - Runs unobtrusively in the background with optional Dock icon visibility toggle and **Launch at Login** via `SMAppService.mainApp`.
  - Compact `360 × 480` popover with Active/Paused toggle, total space reclaimed counter, quick **Run Cleanup Now**, highlighted pending `.dmg` installer cleanup cards, scrollable recent activity feed with inline **Undo**, and **Settings...** (`SettingsLink`).
- **Debounced File System Watcher:**
  - Monitors `~/Downloads`, `~/Desktop`, and `/Applications` via `DispatchSource.makeFileSystemObjectSource` with a 1.5-second debounce window that ignores incomplete `.crdownload`, `.download`, and `.part` downloads until finished.
  - Persistent folder bookmarks (`URL.bookmarkData`) granted via `NSOpenPanel`.
- **Rule-Based Project & File Sorter:**
  - JSON-configured rules supporting filename keywords (`<ProjectName>` routing), regex, file extensions, `kMDItemWhereFroms` / UTM metadata, and 24-hour stray Desktop categorization (`Documents`, `Images`, `Installers`, `Archives` under `Desktop Archive/YYYY-MM`).
  - Persistent JSON **Undo History Log** supporting single-item revert and **Undo Last Action**.
- **Monthly Screenshot Archiver:**
  - Detects screenshots via Spotlight metadata (`kMDItemIsScreenCapture == 1`) and filename patterns (`Screenshot YYYY-MM-DD...`).
  - Compresses old screenshots into monthly `Screenshots-YYYY-MM.zip` archives via `/usr/bin/ditto -c -k --sequesterRsrc`, verifies archive integrity (`unzip -tqq`), and moves originals to Trash (`FileManager.default.trashItem`).
- **Smart `.dmg` / `.pkg` Installer Cleanup Prompt:**
  - Monitors `/Applications` for newly added `.app` bundles, cross-references `~/Downloads` and mounted disk images (`NSWorkspace.didMountNotification` / `didUnmountNotification` + `hdiutil info -plist`) using fuzzy token matching, and triggers actionable `UNUserNotificationCenter` prompts (**Move to Trash** / **Keep**) with optional auto-eject.

## Building Locally on macOS

Requires macOS 14.0+ with Xcode 15.4+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
chmod +x scripts/build_dmg.sh
./scripts/build_dmg.sh
```

This generates `TidyMac.xcodeproj`, compiles the Release `TidyMac.app` bundle, ad-hoc signs it with `codesign --force --deep --sign -`, packages `TidyMac.dmg` (UDZO compressed with `TidyMac.app` and `/Applications` symlink), and verifies mounting.

# AgentTidy (`TidyMac.app`)

**AgentTidy** is a lightweight, native macOS 14.0+ (Sonoma and later) menu bar utility built with **Swift 5.10+ and SwiftUI** that keeps `~/Downloads`, `~/Desktop`, and `/Applications` clean automatically — now featuring selectable **Apple Liquid Glass**, **Frosted Sonoma**, **Midnight Obsidian**, and **Soft Ceramic** themes.

## Interactive Design Studio & Preview

Open [docs/index.html](docs/index.html) locally in any browser to test every visual style (**Liquid Glass**, **Frosted Sonoma**, **Midnight Obsidian**, **Soft Ceramic**), 5 accent palettes, glass refraction intensity, wallpapers, the Menu Bar popover, Undo History, actionable macOS `.dmg` notifications, and all 5 Settings tabs.

## Visual Styles — Let the User Choose

### Apple Liquid Glass (Light)
![AgentTidy Apple Liquid Glass Light Theme](docs/screenshots/liquid-glass-overview.png)

### Apple Liquid Glass (Dark + Iris Purple)
![AgentTidy Apple Liquid Glass Dark Theme](docs/screenshots/liquid-glass-dark.png)

### Curated Alternate Themes

| Midnight Obsidian (OLED Pro Dark + Mint Teal) | Soft Ceramic (Warm Daylight + Sunset Coral) |
| :---: | :---: |
| ![Midnight Obsidian Theme](docs/screenshots/midnight-obsidian.png) | ![Soft Ceramic Theme](docs/screenshots/soft-ceramic.png) |

### Menu Bar Popover & Settings Views

| Liquid Glass Menu Bar Popover & Actionable DMG Alert | Folders & Persistent Bookmarks (Frosted Sonoma) |
| :---: | :---: |
| ![Menu Bar Popover and DMG Notification](docs/screenshots/menubar-popover.png) | ![Folders and Access Settings](docs/screenshots/settings-folders.png) |

| Project & File Sorting Rules | Monthly Screenshot Archiver |
| :---: | :---: |
| ![Sorting Rules Settings](docs/screenshots/settings-rules.png) | ![Screenshot Archiver Settings](docs/screenshots/settings-screenshots.png) |

---

## Key Features

- **Selectable Visual Themes & Appearance Studio:**
  - Switch live between **Liquid Glass** (refractive `.ultraThinMaterial` with specular top-left rim highlights and adjustable intensity), **Frosted Sonoma**, **Midnight Obsidian**, and **Soft Ceramic** directly from the popover header or **Settings → Appearance**.
  - Choose from 5 curated accent palettes (**Ocean Blue**, **Iris Purple**, **Mint Teal**, **Sunset Coral**, **Graphite**) and **Comfortable / Compact** feed density.
- **Menu Bar Utility (`MenuBarExtra` `.window` style, `LSUIElement = YES`):**
  - Runs unobtrusively in the background with optional Dock icon visibility toggle and **Launch at Login** via `SMAppService.mainApp`.
  - Compact `360 × 480` popover with Active/Paused toggle, total space reclaimed counter, quick **Run Cleanup Now**, highlighted pending `.dmg` installer cleanup cards, scrollable recent activity feed with inline **Undo**, and **Settings...** (`SettingsLink`).
- **Debounced File System Watcher:**
  - Monitors `~/Downloads`, `~/Desktop`, and `/Applications` via `DispatchSource.makeFileSystemObjectSource` with a 1.5-second debounce window that ignores incomplete `.crdownload`, `.download`, and `.part` downloads until finished.
  - Persistent folder bookmarks (`URL.bookmarkData`) granted via `NSOpenPanel`.
- **Rule-Based Project & File Sorter:**
  - JSON-configured rules supporting filename keywords (`<ProjectName>` routing), regex, file extensions, `kMDItemWhereFroms` / UTM metadata, and 24-hour stray Desktop categorization (`Documents`, `Images`, `Installers`, `Archives` under `Desktop Archive/YYYY-MM`).
  - Persistent JSON **Undo History Log** supporting single-item revert and **Undo Last Action**.
- **Smart In-Place Screenshot Sorting (On-Device Vision & Live Text):**
  - Analyzes screenshots locally with macOS `Vision` (`VNRecognizeTextRequest` + `VNClassifyImageRequest`), `NaturalLanguage` (`NLTagger`), and Spotlight metadata (`kMDItemIsScreenCapture`) — nothing leaves your Mac.
  - Sorts screenshots by content (`Code`, `Terminal`, `Errors & Logs`, `Receipts`, `Chats`, `Email`, `Finance`, `Documents`, `Web`, `Social`, `Design`, `Maps & Travel`, `Settings`, `Photos & Media`, `Other`) into subfolders right inside the same directory (e.g. `Desktop/Screenshots/Receipts/`), and suggests descriptive filenames with an optional `YYYY-MM-DD` date prefix.
- **One-Click Auto Organize In Place (Downloads, Documents, Desktop, or Any Folder):**
  - Click **Downloads**, **Documents**, **Desktop**, or **Shots** directly in the menu bar popover (or **Settings → Folders**) to organize loose files strictly into newly created category folders inside the same parent directory.
  - Skips existing subfolders, hidden files, symlinks, packages, and in-progress downloads; never overwrites existing files; blocks protected system folders; offers a reviewable preview window (toggleable) displaying the proposed new directory structure as an expandable **Tree** (with **New** / **Existing** / **File conflict** badges and a **List** toggle) where you can rename any destination folder or file before applying; and supports both single-file and one-click batch **Undo** (removing only empty folders created during the run).
- **Interactive Storage Map & Disk Cleanup (`Settings → Storage & Cleanup`):**
  - **Storage Map:** Interactive SwiftUI donut chart (hover pop-out, live center readout, click-to-filter) + synchronized category legend, volume capacity bar, **Include hidden folders** enabled by default, and a dedicated **AI & Local LLMs** category & highlight banner surfacing `~/.ollama`, `~/.cache/huggingface`, `~/.lmstudio`, `llama.cpp`, ComfyUI, `.gguf`, `.safetensors`, and more instead of burying them in "System Data". Switch between **Largest Folders**, **Largest Files**, and **Browse** drill-down, search by name/path, reveal in Finder, or move items safely to Trash.
  - **Disk Cleanup:** Measures user app caches, Homebrew cache, user logs, Xcode DerivedData, simulator caches, package manager caches (npm, pip, Yarn, pnpm, Cargo, Gradle), and `.dmg`/`.pkg`/`.iso` installers in Downloads without double-counting overlapping folders, inspects individual entries, and moves selected items safely to Trash (personal files and local LLM folders are never included).
- **Monthly Screenshot Archiver (Optional):**
  - Detects screenshots via Spotlight metadata (`kMDItemIsScreenCapture == 1`) and filename patterns (`Screenshot YYYY-MM-DD...`).
  - Compresses old screenshots into monthly `Screenshots-YYYY-MM.zip` archives via `/usr/bin/ditto -c -k --sequesterRsrc`, verifies archive integrity (`unzip -tqq`), and moves originals to Trash (`FileManager.default.trashItem`).
- **Smart `.dmg` / `.pkg` Installer Cleanup (Downloads & Desktop):**
  - Cross-references **both `~/Downloads` and `~/Desktop`** (plus mounted disk images via `NSWorkspace.didMountNotification` / `didUnmountNotification` and `hdiutil info -plist`) against installed `.app` bundles in `/Applications` and `~/Applications` using hardened fuzzy token matching.
  - Supports **Auto-Remove Matched Installers on Cleanup** (automatically ejecting mounted volumes and moving `.dmg`/`.pkg` files of installed apps to Trash during cleanup), one-click **Trash All**, and actionable `UNUserNotificationCenter` prompts (**Move to Trash** / **Keep**).

## Building Locally on macOS

Requires macOS 14.0+ with Xcode 15.4+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
chmod +x scripts/build_dmg.sh
./scripts/build_dmg.sh
```

This generates `TidyMac.xcodeproj`, compiles the Release `TidyMac.app` bundle, ad-hoc signs it with `codesign --force --deep --sign -`, packages `TidyMac.dmg` (UDZO compressed with `TidyMac.app` and `/Applications` symlink), and verifies mounting.

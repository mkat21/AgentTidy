import SwiftUI

/// Tab 5: Visual Appearance & Theme Studio — lets the user pick Liquid Glass, Frosted Sonoma,
/// Midnight Obsidian, or Soft Ceramic, plus accent palette, glass refraction intensity, and row density.
struct AppearanceSettingsView: View {
    @EnvironmentObject private var appState: AppState

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(AppearanceTheme.allCases) { theme in
                        ThemePreviewTile(
                            theme: theme,
                            accent: appState.accentPalette,
                            isSelected: appState.appearanceTheme == theme
                        ) {
                            withAnimation(.spring(duration: 0.25)) {
                                appState.appearanceTheme = theme
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Visual Style")
            } footer: {
                Text("Changes apply immediately to the menu bar popover and Settings window. You can also switch themes directly from the popover header.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Accent Color") {
                HStack(spacing: 12) {
                    ForEach(AccentPalette.allCases) { palette in
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                appState.accentPalette = palette
                            }
                        } label: {
                            VStack(spacing: 5) {
                                ZStack {
                                    Circle()
                                        .fill(palette.color)
                                        .frame(width: 26, height: 26)
                                        .shadow(color: palette.color.opacity(0.4), radius: 4, y: 2)
                                    if appState.accentPalette == palette {
                                        Circle()
                                            .strokeBorder(Color.white, lineWidth: 2)
                                            .frame(width: 22, height: 22)
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                                Text(palette.displayName)
                                    .font(.caption2)
                                    .foregroundStyle(appState.accentPalette == palette ? .primary : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Glass & Layout") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Liquid Glass Specular Intensity")
                        Spacer()
                        Text("\(Int((appState.glassIntensity * 100).rounded()))%")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(appState.accentPalette.color)
                    }

                    Slider(value: $appState.glassIntensity, in: 0.25...1.0, step: 0.05)
                        .disabled(appState.appearanceTheme != .liquidGlass)
                }

                Picker("Activity Feed Density", selection: $appState.layoutDensity) {
                    ForEach(LayoutDensity.allCases) { density in
                        Text(density.displayName).tag(density)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ThemePreviewTile: View {
    let theme: AppearanceTheme
    let accent: AccentPalette
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                // Mini stylized macOS popover preview thumbnail
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: theme.previewGradientColors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )

                    VStack(spacing: 5) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(accent.color)
                                .frame(width: 8, height: 8)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(previewPrimaryInk)
                                .frame(width: 52, height: 5)
                            Spacer()
                            Capsule()
                                .fill(accent.color)
                                .frame(width: 18, height: 8)
                        }
                        RoundedRectangle(cornerRadius: 4)
                            .fill(previewCardFill)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(previewCardBorder, lineWidth: 0.75)
                            )
                            .frame(height: 16)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(previewCardFill)
                            .frame(height: 12)
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(previewSurfaceFill)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Color.white.opacity(theme == .liquidGlass ? 0.65 : 0.22), lineWidth: 1)
                            )
                    )
                    .padding(8)
                }
                .frame(height: 74)

                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: theme.iconName)
                        .font(.subheadline)
                        .foregroundStyle(isSelected ? accent.color : .secondary)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(theme.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(theme.tagline)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(accent.color)
                    }
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? accent.color.opacity(0.08) : Color.primary.opacity(0.03))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                isSelected ? accent.color : Color.primary.opacity(0.10),
                                lineWidth: isSelected ? 1.5 : 1
                            )
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private var previewSurfaceFill: Color {
        switch theme {
        case .liquidGlass: return Color.white.opacity(0.32)
        case .frostedSonoma: return Color.white.opacity(0.76)
        case .midnightObsidian: return Color(red: 0.09, green: 0.11, blue: 0.17).opacity(0.92)
        case .softCeramic: return Color(red: 0.99, green: 0.98, blue: 0.96).opacity(0.96)
        }
    }

    private var previewPrimaryInk: Color {
        theme == .midnightObsidian ? Color.white.opacity(0.85) : Color.black.opacity(0.72)
    }

    private var previewCardFill: Color {
        switch theme {
        case .liquidGlass: return Color.white.opacity(0.38)
        case .frostedSonoma: return Color.black.opacity(0.06)
        case .midnightObsidian: return Color.white.opacity(0.10)
        case .softCeramic: return Color.black.opacity(0.05)
        }
    }

    private var previewCardBorder: Color {
        switch theme {
        case .liquidGlass: return Color.white.opacity(0.65)
        case .midnightObsidian: return Color.white.opacity(0.18)
        default: return Color.black.opacity(0.08)
        }
    }
}

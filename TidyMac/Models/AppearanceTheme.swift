import SwiftUI

/// User-selectable visual design themes for AgentTidy.
enum AppearanceTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    case liquidGlass
    case frostedSonoma
    case midnightObsidian
    case softCeramic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .liquidGlass: return "Liquid Glass"
        case .frostedSonoma: return "Frosted Sonoma"
        case .midnightObsidian: return "Midnight Obsidian"
        case .softCeramic: return "Soft Ceramic"
        }
    }

    var tagline: String {
        switch self {
        case .liquidGlass: return "Apple-style refractive glass with specular rim highlights"
        case .frostedSonoma: return "Native macOS vibrancy with balanced contrast"
        case .midnightObsidian: return "Ultra-dark OLED surfaces with crisp hairline edges"
        case .softCeramic: return "Warm porcelain daylight surfaces with tactile depth"
        }
    }

    var iconName: String {
        switch self {
        case .liquidGlass: return "drop.halffull"
        case .frostedSonoma: return "macwindow"
        case .midnightObsidian: return "moon.stars.fill"
        case .softCeramic: return "sun.max.fill"
        }
    }

    /// Forces dark or light scheme for opinionated themes, or follows macOS system appearance.
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .liquidGlass, .frostedSonoma: return nil
        case .midnightObsidian: return .dark
        case .softCeramic: return .light
        }
    }

    /// Preview gradient colors used in theme selection cards.
    var previewGradientColors: [Color] {
        switch self {
        case .liquidGlass:
            return [Color(red: 0.36, green: 0.67, blue: 0.99), Color(red: 0.61, green: 0.45, blue: 0.98)]
        case .frostedSonoma:
            return [Color(red: 0.72, green: 0.80, blue: 0.94), Color(red: 0.84, green: 0.82, blue: 0.93)]
        case .midnightObsidian:
            return [Color(red: 0.06, green: 0.08, blue: 0.14), Color(red: 0.13, green: 0.17, blue: 0.28)]
        case .softCeramic:
            return [Color(red: 0.97, green: 0.95, blue: 0.91), Color(red: 0.92, green: 0.89, blue: 0.84)]
        }
    }
}

/// Curated Apple-inspired accent color palettes.
enum AccentPalette: String, CaseIterable, Codable, Identifiable, Sendable {
    case oceanBlue
    case irisPurple
    case mintTeal
    case sunsetCoral
    case graphite

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .oceanBlue: return "Ocean Blue"
        case .irisPurple: return "Iris Purple"
        case .mintTeal: return "Mint Teal"
        case .sunsetCoral: return "Sunset Coral"
        case .graphite: return "Graphite"
        }
    }

    var color: Color {
        switch self {
        case .oceanBlue: return Color(red: 0.00, green: 0.48, blue: 1.00)
        case .irisPurple: return Color(red: 0.49, green: 0.36, blue: 1.00)
        case .mintTeal: return Color(red: 0.05, green: 0.65, blue: 0.64)
        case .sunsetCoral: return Color(red: 0.96, green: 0.35, blue: 0.38)
        case .graphite: return Color(red: 0.42, green: 0.47, blue: 0.56)
        }
    }
}

/// Row spacing preference for the popover feed.
enum LayoutDensity: String, CaseIterable, Codable, Identifiable, Sendable {
    case comfortable
    case compact

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .comfortable: return "Comfortable"
        case .compact: return "Compact"
        }
    }

    var rowVerticalPadding: CGFloat {
        switch self {
        case .comfortable: return 8
        case .compact: return 5
        }
    }
}

// MARK: - SwiftUI Theme Modifiers

struct AgentTidyBackdropModifier: ViewModifier {
    let theme: AppearanceTheme
    let accent: AccentPalette
    let glassIntensity: Double

    func body(content: Content) -> some View {
        content
            .background {
                backdropView
            }
            .tint(accent.color)
            .preferredColorScheme(theme.preferredColorScheme)
    }

    @ViewBuilder
    private var backdropView: some View {
        switch theme {
        case .liquidGlass:
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.24 * glassIntensity),
                        accent.color.opacity(0.08 * glassIntensity),
                        Color.clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .overlay(
                Rectangle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.45 * glassIntensity),
                                Color.white.opacity(0.08)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
        case .frostedSonoma:
            Rectangle()
                .fill(.regularMaterial)
        case .midnightObsidian:
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.07, blue: 0.11),
                    Color(red: 0.09, green: 0.10, blue: 0.16)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .softCeramic:
            LinearGradient(
                colors: [
                    Color(red: 0.98, green: 0.97, blue: 0.95),
                    Color(red: 0.95, green: 0.93, blue: 0.90)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

struct AgentTidyCardModifier: ViewModifier {
    let theme: AppearanceTheme
    let accent: AccentPalette
    let isHighlighted: Bool
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background {
                cardBackground
            }
    }

    @ViewBuilder
    private var cardBackground: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        switch theme {
        case .liquidGlass:
            shape
                .fill(isHighlighted ? AnyShapeStyle(accent.color.opacity(0.14)) : AnyShapeStyle(.thinMaterial))
                .overlay(
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isHighlighted ? 0.22 : 0.16),
                                Color.clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                )
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                isHighlighted ? accent.color.opacity(0.55) : Color.white.opacity(0.48),
                                Color.white.opacity(0.12)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                )
                .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 3)

        case .frostedSonoma:
            shape
                .fill(isHighlighted ? accent.color.opacity(0.09) : Color.primary.opacity(0.04))
                .overlay(
                    shape.strokeBorder(
                        isHighlighted ? accent.color.opacity(0.28) : Color.primary.opacity(0.07),
                        lineWidth: 1
                    )
                )

        case .midnightObsidian:
            shape
                .fill(isHighlighted ? accent.color.opacity(0.16) : Color.white.opacity(0.055))
                .overlay(
                    shape.strokeBorder(
                        isHighlighted ? accent.color.opacity(0.45) : Color.white.opacity(0.10),
                        lineWidth: 1
                    )
                )

        case .softCeramic:
            shape
                .fill(isHighlighted ? accent.color.opacity(0.09) : Color.white.opacity(0.88))
                .overlay(
                    shape.strokeBorder(
                        isHighlighted ? accent.color.opacity(0.32) : Color.black.opacity(0.07),
                        lineWidth: 1
                    )
                )
                .shadow(color: Color.black.opacity(0.045), radius: 5, x: 0, y: 2)
        }
    }
}

extension View {
    func agentTidyBackdrop(
        theme: AppearanceTheme,
        accent: AccentPalette,
        glassIntensity: Double
    ) -> some View {
        modifier(AgentTidyBackdropModifier(theme: theme, accent: accent, glassIntensity: glassIntensity))
    }

    func agentTidyCard(
        theme: AppearanceTheme,
        accent: AccentPalette,
        isHighlighted: Bool = false,
        cornerRadius: CGFloat = 11
    ) -> some View {
        modifier(AgentTidyCardModifier(
            theme: theme,
            accent: accent,
            isHighlighted: isHighlighted,
            cornerRadius: cornerRadius
        ))
    }
}

import AppKit
import SwiftUI

/// Obsidian, titanium-silver & electric lime-mint design system matching the DansLab app family
/// (PhoneExplorer, EasyPrompt, and Zeus) across overlays, Command Bar, Settings, and Onboarding.
public enum ZeusTheme {
    // MARK: - Obsidian Surfaces (#0B0E13 -> #131922)

    public static var obsidianNight: Color { Color(red: 0.043, green: 0.055, blue: 0.075) }
    public static var obsidianSurface: Color { Color(red: 0.075, green: 0.098, blue: 0.133) }
    public static var obsidianElevated: Color { Color(red: 0.110, green: 0.141, blue: 0.192) }
    public static var obsidianGlass: Color { obsidianSurface.opacity(0.94) }
    public static var obsidianBorder: Color { Color(red: 0.680, green: 0.745, blue: 0.825).opacity(0.18) }

    // MARK: - Skydive / DansLab Glass & Control Center Tokens

    public static var sidebarSurface: Color { Color(red: 0.056, green: 0.072, blue: 0.100) }
    public static var sidebarHighlight: Color { electricGold.opacity(0.16) }
    public static var sidebarHighlightBorder: Color { electricGold.opacity(0.45) }
    public static var cardGlassFill: Color { obsidianSurface.opacity(0.90) }
    public static var cardGlassBorder: Color { Color(red: 0.720, green: 0.790, blue: 0.880).opacity(0.24) }
    public static var badgePillFill: Color { Color.white.opacity(0.09) }
    public static var badgePillBorder: Color { Color.white.opacity(0.16) }

    // MARK: - Electric Lime-Gold & Titanium Palette

    public static var electricGold: Color { Color(red: 0.847, green: 0.973, blue: 0.337) }
    public static var goldBright: Color { Color(red: 0.910, green: 1.000, blue: 0.480) }
    public static var goldBorder: Color { electricGold.opacity(0.42) }

    // MARK: - Typography Ink

    public static var textPrimary: Color { Color.white }
    public static var textSecondary: Color { Color.white.opacity(0.78) }
    public static var textMuted: Color { Color.white.opacity(0.50) }

    // MARK: - Semantic Status Colors

    public static var act: Color { electricGold }
    public static var actCyan: Color { Color(red: 0.220, green: 0.745, blue: 0.973) }
    public static var guide: Color { Color(red: 0.204, green: 0.863, blue: 0.620) }
    public static var dryRun: Color { Color(red: 0.980, green: 0.620, blue: 0.140) }
    public static var warning: Color { Color(red: 0.960, green: 0.320, blue: 0.280) }
    public static var shield: Color { Color(red: 0.169, green: 0.788, blue: 0.847) }
    public static var liveVoice: Color { Color(red: 0.985, green: 0.300, blue: 0.340) }
    public static var speakingCyan: Color { Color(red: 0.230, green: 0.835, blue: 0.985) }
    public static var companionGold: Color { Color(red: 0.975, green: 0.845, blue: 0.280) }

    // MARK: - Motion Accessibility

    @MainActor
    public static var shouldReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    @MainActor
    public static func animation(_ animation: Animation) -> Animation? {
        shouldReduceMotion ? nil : animation
    }

    // MARK: - Utilities

    /// Parses `#RRGGBB` or `#RRGGBBAA` hex color strings (with or without leading `#`).
    public static func color(fromHex hex: String, fallback: Color = electricGold) -> Color {
        let cleaned = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6 || cleaned.count == 8,
              let value = UInt64(cleaned, radix: 16) else {
            return fallback
        }
        if cleaned.count == 8 {
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }

    public static func color(hex: String, fallback: Color = guide) -> Color {
        color(fromHex: hex, fallback: fallback)
    }
}

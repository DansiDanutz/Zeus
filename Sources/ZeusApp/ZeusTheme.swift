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

    public static func color(hex: String, fallback: Color = guide) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return fallback
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

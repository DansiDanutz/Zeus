import AppKit
import SwiftUI

/// Obsidian-night & electric-gold design system for Zeus Skydive overlays and HUD chrome.
public enum ZeusTheme {
    // MARK: - Obsidian-Night Surfaces

    public static var obsidianNight: Color { Color(red: 0.045, green: 0.055, blue: 0.090) }
    public static var obsidianSurface: Color { Color(red: 0.075, green: 0.095, blue: 0.145) }
    public static var obsidianElevated: Color { Color(red: 0.115, green: 0.140, blue: 0.205) }
    public static var obsidianGlass: Color { obsidianSurface.opacity(0.94) }
    public static var obsidianBorder: Color { Color.white.opacity(0.12) }

    // MARK: - Electric-Gold Palette

    public static var electricGold: Color { Color(red: 0.960, green: 0.720, blue: 0.180) }
    public static var goldBright: Color { Color(red: 1.000, green: 0.835, blue: 0.340) }
    public static var goldBorder: Color { electricGold.opacity(0.36) }

    // MARK: - Typography Ink

    public static var textPrimary: Color { Color.white }
    public static var textSecondary: Color { Color.white.opacity(0.76) }
    public static var textMuted: Color { Color.white.opacity(0.48) }

    // MARK: - Semantic Status Colors

    public static var act: Color { electricGold }
    public static var actCyan: Color { Color(red: 0.200, green: 0.860, blue: 0.960) }
    public static var guide: Color { Color(red: 0.160, green: 0.840, blue: 0.560) }
    public static var dryRun: Color { Color(red: 0.980, green: 0.620, blue: 0.140) }
    public static var warning: Color { Color(red: 0.960, green: 0.320, blue: 0.280) }
    public static var shield: Color { Color(red: 0.260, green: 0.880, blue: 0.760) }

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

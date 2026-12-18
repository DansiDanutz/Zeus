import AppKit
import SwiftUI

/// Obsidian, titanium-silver, Skydive liquid-glass & living-aura design system
/// across overlays, Top-Center Glass Pill, Settings, and Onboarding.
public enum ZeusTheme {
    // MARK: - Obsidian Surfaces (#0B0E13 -> #131922)

    public static var obsidianNight: Color { Color(red: 0.043, green: 0.055, blue: 0.075) }
    public static var obsidianSurface: Color { Color(red: 0.075, green: 0.098, blue: 0.133) }
    public static var obsidianElevated: Color { Color(red: 0.110, green: 0.141, blue: 0.192) }
    public static var obsidianGlass: Color { obsidianSurface.opacity(0.94) }
    public static var obsidianBorder: Color { Color(red: 0.680, green: 0.745, blue: 0.825).opacity(0.18) }

    // MARK: - Skydive Liquid-Glass Pill Tokens

    public static var pillGlassFill: Color { Color(red: 0.052, green: 0.068, blue: 0.098).opacity(0.62) }
    public static var pillGlassTint: Color { Color(red: 0.085, green: 0.112, blue: 0.155).opacity(0.36) }
    public static var pillSheetFill: Color { Color(red: 0.048, green: 0.062, blue: 0.092).opacity(0.76) }
    public static var pillGlassRim: Color { Color.white.opacity(0.22) }
    public static var pillGlassBorder: Color { Color.white.opacity(0.16) }
    public static var pillFieldFill: Color { Color.white.opacity(0.065) }
    public static var pillControlFill: Color { Color.white.opacity(0.10) }

    // MARK: - Skydive Living Aura Colors (Emerald / Cyan / Electric Gold)

    public static var auraEmerald: Color { Color(red: 0.118, green: 0.902, blue: 0.635) }
    public static var auraCyan: Color { Color(red: 0.145, green: 0.855, blue: 0.965) }
    public static var auraTeal: Color { Color(red: 0.090, green: 0.740, blue: 0.760) }
    public static var auraGold: Color { Color(red: 0.985, green: 0.820, blue: 0.240) }
    public static var doneEmerald: Color { Color(red: 0.204, green: 0.886, blue: 0.545) }

    // MARK: - Skydive / DansLab Control Center Tokens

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

    // MARK: - Skydive Gradient Helpers

    public static var micButtonGradient: LinearGradient {
        LinearGradient(
            colors: [goldBright, electricGold, auraGold],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public static var stopButtonGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.990, green: 0.365, blue: 0.330), Color(red: 0.865, green: 0.180, blue: 0.220)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public static func listeningAuraGradient(opacity: Double = 1.0) -> LinearGradient {
        LinearGradient(
            colors: [
                auraEmerald.opacity(opacity),
                auraCyan.opacity(opacity * 0.95),
                auraTeal.opacity(opacity * 0.90),
                auraEmerald.opacity(opacity),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    public static func actingAuraGradient(opacity: Double = 1.0) -> LinearGradient {
        LinearGradient(
            colors: [
                electricGold.opacity(opacity),
                auraGold.opacity(opacity * 0.95),
                auraCyan.opacity(opacity * 0.95),
                electricGold.opacity(opacity),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public static func pillGlassStroke(accent: Color? = nil, opacity: Double = 0.85) -> LinearGradient {
        if let accent {
            return LinearGradient(
                colors: [
                    accent.opacity(opacity),
                    Color.white.opacity(0.32),
                    accent.opacity(opacity * 0.65),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [
                Color.white.opacity(0.28),
                Color.white.opacity(0.10),
                Color.white.opacity(0.18),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: - Motion Accessibility

    @MainActor
    public static var shouldReduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    @MainActor
    public static func animation(_ animation: Animation) -> Animation? {
        shouldReduceMotion ? nil : animation
    }

    // MARK: - Color Parsing Helpers

    /// Parses `#RRGGBB` or `#RRGGBBAA` hex color strings (with or without leading `#`).
    public static func color(fromHex hex: String, fallback: Color = electricGold) -> Color {
        guard let rgba = parseHexRGBA(hex) else {
            return fallback
        }
        return Color(.sRGB, red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a)
    }

    public static func color(hex: String, fallback: Color = guide) -> Color {
        color(fromHex: hex, fallback: fallback)
    }

    public static func nsColor(fromHex hex: String, fallback: NSColor = .systemYellow) -> NSColor {
        guard let rgba = parseHexRGBA(hex) else {
            return fallback
        }
        return NSColor(srgbRed: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
    }

    public static func rgba(
        _ r: Double,
        _ g: Double,
        _ b: Double,
        _ a: Double = 1.0
    ) -> Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    private static func parseHexRGBA(_ hex: String) -> (r: Double, g: Double, b: Double, a: Double)? {
        let cleaned = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6 || cleaned.count == 8,
              let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        if cleaned.count == 8 {
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            return (r, g, b, a)
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return (r, g, b, 1.0)
    }
}

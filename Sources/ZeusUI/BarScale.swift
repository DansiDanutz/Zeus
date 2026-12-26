import CoreGraphics
import Foundation

/// The size the person gave the Zeus bar, compared with its usual size. It fits every state of the bar.
public struct BarScale: Equatable, Sendable {
    public var width: CGFloat
    public var height: CGFloat
    /// How large the text and buttons are.
    public var zoom: CGFloat = 1

    public init(width: CGFloat, height: CGFloat, zoom: CGFloat = 1) {
        self.width = width
        self.height = height
        self.zoom = zoom
    }

    static let zoomRange: ClosedRange<CGFloat> = 0.85...1.6
    static let range: ClosedRange<CGFloat> = 0.85...2
    private static let step: CGFloat = 0.15
    private static let widthKey = "zeus.hud.widthScale", heightKey = "zeus.hud.heightScale", zoomKey = "zeus.hud.zoom"
    public static let normal = BarScale(width: 1, height: 1)

    var limited: BarScale {
        func limit(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : 1
        }
        let zoom = limit(zoom, to: Self.zoomRange)
        // Large text must not also make the bar wider than a small screen.
        let widest = Self.range.upperBound / max(1, zoom)
        return BarScale(width: min(limit(width, to: Self.range), widest), height: limit(height, to: Self.range), zoom: zoom)
    }

    public var larger: BarScale { BarScale(width: width, height: height, zoom: zoom + Self.step).limited }
    public var smaller: BarScale { BarScale(width: width, height: height, zoom: zoom - Self.step).limited }

    static func load(from defaults: UserDefaults) -> BarScale {
        func value(_ key: String) -> CGFloat { defaults.object(forKey: key) == nil ? 1 : defaults.double(forKey: key) }
        return BarScale(width: value(widthKey), height: value(heightKey), zoom: value(zoomKey)).limited
    }

    static var saved: BarScale { load(from: .standard) }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(Double(width), forKey: Self.widthKey)
        defaults.set(Double(height), forKey: Self.heightKey)
        defaults.set(Double(zoom), forKey: Self.zoomKey)
    }
}

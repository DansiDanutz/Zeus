import CoreGraphics
import Foundation

/// The size the person gave the Zeus bar, compared with its usual size. It fits every state of the bar.
public struct BarScale: Equatable, Sendable {
    public var width: CGFloat
    public var height: CGFloat

    static let range: ClosedRange<CGFloat> = 0.85...2
    private static let step: CGFloat = 0.15
    private static let widthKey = "zeus.hud.widthScale", heightKey = "zeus.hud.heightScale"
    public static let normal = BarScale(width: 1, height: 1)

    var limited: BarScale {
        func limit(_ value: CGFloat) -> CGFloat { value.isFinite ? min(max(value, Self.range.lowerBound), Self.range.upperBound) : 1 }
        return BarScale(width: limit(width), height: limit(height))
    }

    public var larger: BarScale { BarScale(width: width + Self.step, height: height + Self.step).limited }
    public var smaller: BarScale { BarScale(width: width - Self.step, height: height - Self.step).limited }

    static func load(from defaults: UserDefaults) -> BarScale {
        func value(_ key: String) -> CGFloat { defaults.object(forKey: key) == nil ? 1 : defaults.double(forKey: key) }
        return BarScale(width: value(widthKey), height: value(heightKey)).limited
    }

    static var saved: BarScale { load(from: .standard) }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(Double(width), forKey: Self.widthKey)
        defaults.set(Double(height), forKey: Self.heightKey)
    }
}

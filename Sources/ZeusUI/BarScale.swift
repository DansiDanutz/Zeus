import CoreGraphics
import Foundation

/// The size the person gave the Zeus bar, compared with its usual size. It fits every state of the bar.
public struct BarScale: Equatable, Sendable {
    public var width: CGFloat
    public var height: CGFloat
    /// How large the text and buttons are.
    public var zoom: CGFloat = 1
    /// How high the open bar stays at least, when the person made it higher than its content. Nil: as high as the content.
    public var openHeight: CGFloat?

    public init(width: CGFloat, height: CGFloat, zoom: CGFloat = 1, openHeight: CGFloat? = nil) {
        self.width = width
        self.height = height
        self.zoom = zoom
        self.openHeight = openHeight
    }

    /// The open bar was pulled to `height`. `content` is what it needs now, `limit` the most it gets at its usual size.
    func pulled(to height: CGFloat, content: CGFloat, limit: CGFloat) -> BarScale {
        var next = self
        if height > content {
            next.openHeight = height
            next.height = max(self.height, height / limit)
        } else {
            next.openHeight = nil
            // Content that has more to show takes the smaller size. Less than all of a short one cannot be shown.
            if content >= limit * min(self.height, 1) - 1 { next.height = height / limit }
        }
        return next.limited
    }

    static let zoomRange: ClosedRange<CGFloat> = 0.85...1.6
    static let range: ClosedRange<CGFloat> = 0.85...2
    private static let step: CGFloat = 0.15
    private static let widthKey = "zeus.hud.widthScale", heightKey = "zeus.hud.heightScale", zoomKey = "zeus.hud.zoom", openHeightKey = "zeus.hud.openHeight"
    public static let normal = BarScale(width: 1, height: 1)

    var limited: BarScale {
        func limit(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : 1
        }
        let zoom = limit(zoom, to: Self.zoomRange)
        // Large text must not also make the bar wider than a small screen.
        let widest = Self.range.upperBound / max(1, zoom)
        return BarScale(width: min(limit(width, to: Self.range), widest), height: limit(height, to: Self.range), zoom: zoom,
                        openHeight: openHeight.flatMap { $0.isFinite && $0 > 0 ? min($0, 2000) : nil })
    }

    public var larger: BarScale { BarScale(width: width, height: height, zoom: zoom + Self.step, openHeight: openHeight).limited }
    public var smaller: BarScale { BarScale(width: width, height: height, zoom: zoom - Self.step, openHeight: openHeight).limited }

    static func load(from defaults: UserDefaults) -> BarScale {
        func value(_ key: String) -> CGFloat { defaults.object(forKey: key) == nil ? 1 : defaults.double(forKey: key) }
        return BarScale(width: value(widthKey), height: value(heightKey), zoom: value(zoomKey),
                        openHeight: defaults.object(forKey: openHeightKey) == nil ? nil : defaults.double(forKey: openHeightKey)).limited
    }

    static var saved: BarScale { load(from: .standard) }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(Double(width), forKey: Self.widthKey)
        defaults.set(Double(height), forKey: Self.heightKey)
        defaults.set(Double(zoom), forKey: Self.zoomKey)
        defaults.set(openHeight.map(Double.init), forKey: Self.openHeightKey)
    }
}

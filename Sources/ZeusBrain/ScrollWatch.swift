import CoreGraphics
import Foundation
import ZeusCore
import ZeusDesktop

/// Whether scrolling moved what it was meant to move, and in the right direction.
enum ScrollCheck {
    enum Movement: Equatable {
        /// Share of the looked-at length; positive when the content went up or to the left, as after scrolling down.
        case moved(Double)
        case still
        /// Other things changed there, or there is nothing to compare.
        case unclear
    }

    /// Cells across, which are enough to tell lines of text apart, and cells along the direction of scrolling.
    private static let across = 32, along = 240
    /// Difference of one cell that counts, out of 255.
    private static let noise = 14
    /// A blinking caret, a clock or a pointer changes no more than this.
    private static let smallShare = 0.03
    /// The moved picture fits this much better than the picture that stayed.
    private static let clearlyBetter = 0.5
    private static let leastOverlap = 0.2
    /// Rows of a list look alike, so the expected direction wins when it fits nearly as well.
    private static let nearlyAsGood = 0.05

    /// `area` in points on the screen; `expected` is positive when the content should go up or to the left.
    static func movement(from old: CapturedFrame, to new: CapturedFrame, in area: CGRect, isHorizontal: Bool, expected: Double) -> Movement {
        guard let before = cells(old, area, isHorizontal), let after = cells(new, area, isHorizontal) else { return .unclear }
        let stayed = mismatch(before, after, shift: 0)
        if stayed <= smallShare { return hasPattern(before) ? .still : .unclear }
        let most = Int(Double(along) * (1 - leastOverlap))
        let all = (-most...most).filter { $0 != 0 }.map { (shift: $0, share: mismatch(before, after, shift: $0)) }
        guard let best = all.min(by: { ($0.share, abs($0.shift)) < ($1.share, abs($1.shift)) }), best.share <= stayed * clearlyBetter else { return .unclear }
        let asExpected = all.filter { Double($0.shift) * expected > 0 }.min { $0.share < $1.share }
        if let asExpected, asExpected.share <= best.share + nearlyAsGood { return .moved(Double(asExpected.shift) / Double(along)) }
        return .moved(Double(best.shift) / Double(along))
    }

    /// Share of cells that differ when the old picture is moved up by `shift` rows.
    private static func mismatch(_ old: [UInt8], _ new: [UInt8], shift: Int) -> Double {
        var differing = 0, count = 0
        for row in max(0, -shift)..<min(along, along - shift) {
            let from = (row + shift) * across, to = row * across
            for column in 0..<across where abs(Int(old[from + column]) - Int(new[to + column])) > noise { differing += 1 }
            count += across
        }
        return count == 0 ? 1 : Double(differing) / Double(count)
    }

    /// An empty area looks the same wherever it is scrolled to.
    private static func hasPattern(_ cells: [UInt8]) -> Bool { mismatch(cells, cells, shift: along / 12) > smallShare }

    private static func cells(_ frame: CapturedFrame, _ area: CGRect, _ isHorizontal: Bool) -> [UInt8]? {
        guard let image = TargetSample.picture(of: frame), frame.geometry.logicalWidth > 0, frame.geometry.logicalHeight > 0 else { return nil }
        let scaleX = Double(image.width) / frame.geometry.logicalWidth, scaleY = Double(image.height) / frame.geometry.logicalHeight
        let place = CGRect(x: (area.minX - frame.geometry.logicalOriginX) * scaleX, y: (area.minY - frame.geometry.logicalOriginY) * scaleY, width: area.width * scaleX, height: area.height * scaleY)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard place.width >= 8, place.height >= 8, let part = image.cropping(to: place) else { return nil }
        let width = isHorizontal ? along : across, height = isHorizontal ? across : along
        var pixels = [UInt8](repeating: 0, count: width * height)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        return isHorizontal ? (0..<along).flatMap { row in (0..<across).map { pixels[$0 * along + row] } } : pixels
    }
}

/// Notices scrolling that does nothing or goes the wrong way, and stops it from being repeated.
struct ScrollWatch {
    /// So many times without effect in one direction, and it is not sent again.
    static let most = 3
    /// Scrolling this close to the last place scrolls the same thing.
    private static let nearby = 80.0

    enum Direction: String { case up, down, left, right }

    private struct Sent { let direction: Direction, area: CGRect, window: UInt32, content: Int? }

    private var sent: [Sent?] = []
    private var stuck: (direction: Direction, place: CGPoint, count: Int)?
    private var last: (place: CGPoint, area: CGRect, isHorizontal: Bool)?

    static func direction(of action: DesktopAction) -> Direction? {
        guard case let .scroll(_, x, y) = action, x != 0 || y != 0 else { return nil }
        return abs(y) >= abs(x) ? (y < 0 ? .down : .up) : (x < 0 ? .right : .left)
    }

    /// Around the pointer, within the window: a band that is part of whatever scrolls there.
    static func area(around point: CGPoint, window: CGRect?, screen: CGRect, isHorizontal: Bool) -> CGRect {
        let half = 130.0, reach = 260.0, frame = (window ?? screen).intersection(screen)
        let band = isHorizontal ? CGRect(x: point.x - reach * 1.5, y: point.y - half, width: reach * 3, height: half * 2)
            : CGRect(x: point.x - half, y: point.y - reach, width: half * 2, height: reach * 2)
        return band.intersection(frame)
    }

    mutating func noteSent(_ action: DesktopAction, at point: CGPoint?, window: UInt32, frame: CGRect?, geometry: DisplayGeometry, content: Int?) {
        guard let direction = Self.direction(of: action), let point else {
            // Any other step can change what scrolls.
            stuck = nil
            return sent.append(nil)
        }
        let screen = CGRect(x: geometry.logicalOriginX, y: geometry.logicalOriginY, width: geometry.logicalWidth, height: geometry.logicalHeight)
        let area = Self.area(around: point, window: frame, screen: screen, isHorizontal: direction == .left || direction == .right)
        sent.append(Sent(direction: direction, area: area, window: window, content: content))
        last = (point, area, direction == .left || direction == .right)
    }

    /// Compares the picture before the last steps with the one after them. Returns what the planner should know, if anything.
    /// Only a scroll that was the one thing sent can be judged.
    mutating func look(from old: CapturedFrame?, to new: CapturedFrame, window: UInt32, content: Int?) -> String? {
        defer { sent = [] }
        guard let old else { return nil }
        guard !sent.isEmpty else {
            // A list that went on loading can be scrolled again. A film beside it says nothing about it.
            if stuck != nil, let last, ScrollCheck.movement(from: old, to: new, in: last.area, isHorizontal: last.isHorizontal, expected: 1) != .still { stuck = nil }
            return nil
        }
        guard sent.count == 1, let scroll = sent[0], scroll.window == window else { return nil }
        let isForward = scroll.direction == .down || scroll.direction == .right
        let movement = ScrollCheck.movement(from: old, to: new, in: scroll.area, isHorizontal: scroll.direction == .left || scroll.direction == .right, expected: isForward ? 1 : -1)
        // The picture can look the same while the controls that can be read are other ones.
        if movement == .still, let before = scroll.content, let content, before != content { stuck = nil; return nil }
        return note(scroll.direction, movement)
    }

    /// What the planner should know, if anything.
    mutating func note(_ wanted: Direction, _ movement: ScrollCheck.Movement) -> String? {
        switch movement {
        case .unclear: return nil
        case let .moved(share):
            stuck = nil
            guard (share > 0) != [.down, .right].contains(wanted) else { return nil }
            return "Scrolling \(wanted.rawValue) moved the content the other way. Look at where you are now before you scroll again."
        case .still:
            guard let place = last?.place else { return nil }
            let isSame = stuck.map { $0.direction == wanted && Self.isNear($0.place, place) } ?? false
            stuck = (wanted, place, isSame ? (stuck?.count ?? 0) + 1 : 1)
            return "Scrolling \(wanted.rawValue) moved nothing there: it is at its end, or something else has to be scrolled. Do not repeat it. "
                + "Read what is shown, scroll at another place, or use another way."
        }
    }

    func refusal(of action: DesktopAction, at point: CGPoint?) -> String? {
        guard let stuck, stuck.count >= Self.most, let point, Self.direction(of: action) == stuck.direction, Self.isNear(stuck.place, point) else { return nil }
        return "Scrolling \(stuck.direction.rawValue) there had no effect \(stuck.count) times. Do something else."
    }

    private static func isNear(_ one: CGPoint, _ other: CGPoint) -> Bool { hypot(one.x - other.x, one.y - other.y) <= nearby }
}

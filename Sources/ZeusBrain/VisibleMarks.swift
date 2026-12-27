import ZeusCore

/// The marks that can still be seen: the overlay takes each one away when its time is up, unless it is kept.
struct VisibleMarks {
    private var drawn: [(mark: ScreenAnnotation, at: ContinuousClock.Instant)] = []

    func items(at now: ContinuousClock.Instant = .now) -> [ScreenAnnotation] {
        drawn.filter { $0.mark.keep || $0.mark.ttlSeconds <= 0 || now - $0.at < .seconds($0.mark.ttlSeconds) }.map(\.mark)
    }

    mutating func add(_ mark: ScreenAnnotation, at now: ContinuousClock.Instant = .now) { drawn.append((mark, now)) }

    mutating func removeAll(where matches: (ScreenAnnotation) -> Bool = { _ in true }) { drawn.removeAll { matches($0.mark) } }
}

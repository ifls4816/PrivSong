import Foundation

/// When to reconnect a playing stream that a network change left on the old network's
/// connection, or at the quality set for the old network. With a long buffer ahead it plays on from
/// that buffer (up to 45 s, `preferredForwardBufferDuration`), and the reconnect waits until the
/// buffer runs low: reconnecting at once made a dropout and a rebuffer on every Wi-Fi↔cellular
/// handoff. A connection that really died drains the buffer, so the reconnect still comes in time.
enum DeferredReconnect {
    /// The reconnect waits only with more than this buffered ahead.
    static let deferAbove: TimeInterval = 15
    /// A waiting reconnect runs once less than this is buffered ahead.
    static let reconnectBelow: TimeInterval = 10

    /// Whether a reconnect can wait: the track is playing, with more than `deferAbove` buffered
    /// ahead of where it plays. Paused, or with little buffered, it reconnects at once.
    static func canDefer(bufferedAhead: TimeInterval?, isPlaying: Bool) -> Bool {
        guard isPlaying, let bufferedAhead else { return false }
        return bufferedAhead > deferAbove
    }

    /// Whether a waiting reconnect is due: less than `reconnectBelow` is buffered ahead, and the
    /// buffer doesn't reach the end of the track (`remaining`). One that does plays out, and the
    /// next track starts on the new network anyway.
    static func isDue(bufferedAhead: TimeInterval?, remaining: TimeInterval) -> Bool {
        let ahead = bufferedAhead ?? 0
        if remaining.isFinite, ahead >= remaining - 0.5 { return false }
        return ahead < reconnectBelow
    }

    /// Seconds loaded ahead of `position` in `ranges` (an item's loaded time ranges), or nil
    /// when none covers it. A position a moment before a range counts as in it: a seek can land
    /// just short of where loading resumed.
    static func bufferedAhead(of position: TimeInterval, in ranges: [ClosedRange<TimeInterval>]) -> TimeInterval? {
        guard position.isFinite else { return nil }
        return ranges
            .filter { $0.lowerBound - 0.5 <= position && position <= $0.upperBound }
            .map { $0.upperBound - position }
            .max()
    }
}

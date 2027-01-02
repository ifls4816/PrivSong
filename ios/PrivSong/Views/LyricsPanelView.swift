import SwiftUI

@MainActor
func effectivePlaybackDuration(
    timeline: PlaybackTimeline,
    fallbackDuration: TimeInterval,
    isPlaybackActive: Bool
) -> TimeInterval {
    isPlaybackActive ? timeline.duration : fallbackDuration
}

/// A timed lyric line's place in the list and its start time.
private struct TimedLyricAnchor {
    let lineIndex: Int
    let time: TimeInterval
}

/// The timed lines of one set of lyrics, in order. Built once per lyrics change; `lines` records
/// which lyrics it was built from.
private struct TimedLyrics {
    let lines: [LyricLine]
    let anchors: [TimedLyricAnchor]

    init(lines: [LyricLine]) {
        self.lines = lines
        anchors = lines.enumerated().compactMap { index, line in
            line.time.map { TimedLyricAnchor(lineIndex: index, time: $0) }
        }
    }

    /// Index of the last timed line that has started by `elapsed`, or nil before the first.
    func lineIndex(at elapsed: TimeInterval) -> Int? {
        var lowerBound = 0
        var upperBound = anchors.count
        var bestIndex: Int?

        while lowerBound < upperBound {
            let middle = (lowerBound + upperBound) / 2
            let anchor = anchors[middle]

            if anchor.time <= elapsed {
                bestIndex = anchor.lineIndex
                lowerBound = middle + 1
            } else {
                upperBound = middle
            }
        }

        return bestIndex
    }
}

struct LyricsPanelView: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let song: AudioItem
    /// Only `duration` and `seekTarget` are read, so the timeline's `elapsed` updates don't redraw
    /// the panel; the lyric clock below reads the position itself.
    let timeline: PlaybackTimeline
    let fallbackDuration: TimeInterval
    let isPlaybackActive: Bool
    let scrubElapsed: TimeInterval
    let isScrubbing: Bool
    @State private var timedLyrics = TimedLyrics(lines: [])

    /// Small head start so a line is highlighted as it begins, allowing for the scroll animation.
    private let lyricActivationLeadTime: TimeInterval = 0.15

    /// Position used to pick the active line. Reads AVPlayer directly: the shared timeline only
    /// updates every 0.5 s, which made lines switch up to half a second off.
    private var lyricElapsed: TimeInterval {
        guard isPlaybackActive else { return 0 }
        if isScrubbing {
            return scrubElapsed
        }
        // Use the target only while the seek is in flight. The player keeps `seekTarget` set
        // for up to ~1 s after the seek lands; reading it then froze the lyrics while the
        // audio had already moved on.
        if player.isSeeking, let seekTarget = timeline.seekTarget {
            return seekTarget
        }
        return player.precisePlaybackTime
    }

    private var isLyricClockRunning: Bool {
        isPlaybackActive && player.isPlaying && !isScrubbing
    }

    private var playbackDuration: TimeInterval {
        effectivePlaybackDuration(
            timeline: timeline,
            fallbackDuration: fallbackDuration,
            isPlaybackActive: isPlaybackActive
        )
    }

    private var lines: [LyricLine] {
        guard player.lyricsSongId == song.id else {
            // Requested on appear; about to start loading.
            return [LyricLine(id: -1, time: nil, text: "正在读取歌曲内置歌词")]
        }
        if !player.lyrics.isEmpty {
            return player.lyrics
        }
        if player.isLoadingLyrics {
            return [LyricLine(id: -1, time: nil, text: "正在读取歌曲内置歌词")]
        }
        return [LyricLine(id: -2, time: nil, text: "暂无歌词")]
    }

    var body: some View {
        let lines = self.lines

        ZStack {
            Color.clear
            if Self.isPlaceholder(lines) {
                placeholderView(lines)
            } else {
                lyricsScrollView(lines)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        // Lyrics are only read while this panel is on screen, and again when the track changes.
        .task(id: song.id) {
            player.loadLyricsIfNeeded(for: song)
        }
    }

    private func lyricsScrollView(_ lines: [LyricLine]) -> some View {
        GeometryReader { geometry in
            // Re-evaluated about 10 times a second while playing (paused otherwise) so the
            // highlighted line follows the audio closely. Only the active line is worked out
            // here; the list redraws just when it moves.
            TimelineView(.animation(minimumInterval: 0.1, paused: !isLyricClockRunning)) { _ in
                LyricLinesView(
                    lines: lines,
                    activeIndex: activeLyricIndex(at: lyricElapsed, in: lines),
                    minHeight: geometry.size.height,
                    reduceMotion: reduceMotion
                )
                .equatable()
            }
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.08),
                    .init(color: .black, location: 0.9),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .onChange(of: lines, initial: true) { _, newLines in
            timedLyrics = TimedLyrics(lines: newLines)
        }
    }

    private func placeholderView(_ lines: [LyricLine]) -> some View {
        Text(lines.first?.text ?? "暂无歌词")
            .font(.title3.bold())
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 24)
    }

    private static func isPlaceholder(_ lines: [LyricLine]) -> Bool {
        lines.count == 1 && lines[0].id < 0 && lines[0].time == nil
    }

    private func activeLyricIndex(at elapsed: TimeInterval, in lines: [LyricLine]) -> Int {
        guard !lines.isEmpty else { return 0 }
        // Array `==` returns at once while the lyrics are unchanged (both share one buffer). The
        // lines are only indexed here on the spot until `timedLyrics` catches up with new lyrics.
        let timed = timedLyrics.lines == lines ? timedLyrics : TimedLyrics(lines: lines)
        if let firstAnchor = timed.anchors.first {
            // Before the first timed line, stay on it rather than falling through to the
            // progress-based estimate meant for untimed lyrics.
            return timed.lineIndex(at: elapsed + lyricActivationLeadTime) ?? firstAnchor.lineIndex
        }

        // Untimed lyrics: approximate by playback progress.
        let duration = max(playbackDuration, 1)
        let progress = min(max(elapsed / duration, 0), 0.999)
        return min(Int(progress * Double(lines.count)), lines.count - 1)
    }
}

/// The lyric lines, the active one held a third of the way down, where the eye rests and more of
/// what's coming shows below. Takes only values, so a tick of the lyric clock that doesn't move
/// the active line redraws nothing.
///
/// The scroll view itself always does the scrolling, so dragging, flinging and bouncing stay the
/// system's own. When the song moves on a line, the lines below the one just left follow the
/// scroll a moment later each (`LyricGlide`): they open apart and close up again like a string
/// of beads. That lag is only drawn on top of each line's place in the column and comes back to
/// nothing by itself, so nothing ever jumps.
private struct LyricLinesView: View, Equatable {
    @State private var scrollPhase: ScrollPhase = .idle
    /// Moves still under way, oldest first. Each one adds its own lag to the lines.
    @State private var glides: [LyricGlide] = []
    /// When the user took hold of the lyrics during a move, or lines began changing too fast to
    /// string out. The lag still left fades out from then, so the lines line up under the finger
    /// (or with the column) instead of carrying on without it.
    @State private var glideRelease: Date?
    @State private var tracking = LyricScrollTracking()
    #if os(tvOS)
    /// The line the remote is on. The lyrics hold still for it, as they do under a finger.
    @FocusState private var focusedLine: Int?
    #endif
    let lines: [LyricLine]
    let activeIndex: Int
    let minHeight: CGFloat
    let reduceMotion: Bool

    nonisolated static func == (lhs: LyricLinesView, rhs: LyricLinesView) -> Bool {
        // Array `==` returns at once while the lyrics are unchanged: both share one buffer.
        lhs.activeIndex == rhs.activeIndex
            && lhs.minHeight == rhs.minHeight
            && lhs.reduceMotion == rhs.reduceMotion
            && lhs.lines == rhs.lines
    }

    private var activeLineID: Int? {
        lines.indices.contains(activeIndex) ? lines[activeIndex].id : nil
    }

    var body: some View {
        let space = Self.rowSpace
        // Numbered once per update, not again on every frame of a move.
        let rows = Array(lines.enumerated())
        ScrollViewReader { proxy in
            ScrollView {
                // Runs frame by frame only while a move is under way; paused, every lag is zero.
                TimelineView(.animation(paused: glides.isEmpty)) { context in
                    let release = releaseFactor(at: context.date)
                    // Not lazy: `scrollTo(_:anchor: .center)` needs real row heights. A lazy stack
                    // estimates heights for rows it hasn't built, which left the active line
                    // off-centre.
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(rows, id: \.element.id) { index, line in
                            LyricLineRow(
                                line: line,
                                distance: min(abs(index - activeIndex), LyricLineRow.maxDistance),
                                isReachable: isReachable(index),
                                reduceMotion: reduceMotion
                            )
                            .equatable()
                            #if os(tvOS)
                            .focused($focusedLine, equals: line.id)
                            #endif
                            // Only the drawing lags. The frame measured below stays the line's
                            // place in the column, which is what the scroll view lines up.
                            .offset(y: glideLag(ofRow: index, at: context.date, release: release))
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frame in
                                tracking.frames[line.id] = frame
                            }
                            .id(line.id)
                        }
                    }
                    .coordinateSpace(.named(space))
                }
                // Room above the first line and below the last, so either can come to rest at
                // the anchor.
                .padding(.top, max(minHeight, 1) * Self.anchor.y)
                .padding(.bottom, max(minHeight, 1) * (1 - Self.anchor.y))
                .frame(maxWidth: .infinity, alignment: .leading)
                #if os(tvOS)
                // Room for the light behind the line the remote is on, which grows to the right.
                .padding(.leading, 24)
                .padding(.trailing, 52)
                #endif
            }
            .scrollIndicators(.hidden)
            .onScrollPhaseChange { _, phase in
                scrollPhase = phase
                guard phase.isUserDriven else { return }
                // The user has the lyrics now. Leave them where they're put; the next line change
                // brings the column back in one piece.
                tracking.isFollowing = false
                if !glides.isEmpty, glideRelease == nil {
                    glideRelease = .now
                }
            }
            .onAppear {
                DispatchQueue.main.async {
                    scrollToActiveLine(activeLineID, using: proxy, animated: false)
                }
            }
            .onChange(of: lines) { _, _ in
                DispatchQueue.main.async {
                    scrollToActiveLine(activeLineID, using: proxy, animated: false)
                }
            }
            .onChange(of: activeLineID) { _, id in
                // Scroll on every line change. The old 0.35 s throttle dropped scrolls for
                // quick lines and never caught up, leaving the view behind the audio.
                scrollToActiveLine(id, using: proxy, animated: true)
            }
            .task(id: glidesEnd) {
                // Clear each move once its lines have settled, or have faded into line under the
                // user's finger; the frame clock stops with the last one.
                guard let end = glidesEnd else { return }
                try? await Task.sleep(for: .seconds(max(end.timeIntervalSinceNow, 0)))
                guard !Task.isCancelled else { return }
                // At least `end`, so a sleep that wakes a hair early still clears what's done and
                // the task, keyed on the end, doesn't wait for a change that never comes.
                finishGlides(at: max(end, .now))
            }
        }
    }

    /// The remote goes down through the lyrics a line at a time, and would have to go through all that are left to
    /// get out of them. A few lines past the active one is as far as it gets; from there down leads on to the controls.
    private func isReachable(_ index: Int) -> Bool {
        #if os(tvOS)
        index <= activeIndex + 3
        #else
        true
        #endif
    }

    /// Where the active line rests: a third of the way down the panel.
    private static let anchor = UnitPoint(x: 0.5, y: 0.32)
    private static let rowSpace = "PrivSong.lyricRows"

    private func scrollToActiveLine(_ id: Int?, using proxy: ScrollViewProxy, animated: Bool) {
        // Never pull the lyrics away from a finger, or from the fling it left behind.
        guard let id, scrollPhase == .idle || scrollPhase == .animating else { return }
        #if os(tvOS)
        guard focusedLine == nil else {
            tracking.isFollowing = false
            return
        }
        #endif
        let previousID = tracking.lineID
        let wasFollowing = tracking.isFollowing
        tracking.lineID = id
        tracking.isFollowing = true

        guard animated else {
            glides.removeAll()
            glideRelease = nil
            proxy.scrollTo(id, anchor: Self.anchor)
            return
        }
        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(id, anchor: Self.anchor)
            }
            return
        }
        // Lines changing faster than a move can be strung out (the progress bar dragged across the
        // lyrics): each move's lag would add to the ones before it, and the lines below, the
        // active one among them, would trail the column by several lines. The lags under way
        // fade out instead, and the column moves in one piece until the pace drops.
        let now = Date.now
        let isRapid = tracking.lastLineChange.map { now.timeIntervalSince($0) < LyricGlide.minimumInterval } ?? false
        tracking.lastLineChange = now
        if isRapid, !glides.isEmpty, glideRelease == nil {
            glideRelease = now
        }
        if !isRapid, wasFollowing, let previousID, let distance = glideDistance(from: previousID, to: id) {
            // Added outside the animation: a lag starts at zero and is never animated itself.
            glides.append(LyricGlide(start: now, distance: distance, target: activeIndex, rowCount: lines.count))
            withAnimation(LyricGlide.animation) {
                proxy.scrollTo(id, anchor: Self.anchor)
            }
        } else {
            // Back from wherever the user left the lyrics, a jump too long to string out, or
            // lines changing too fast to: the column moves in one piece on a well-damped spring.
            withAnimation(.spring(response: 0.62, dampingFraction: 0.9)) {
                proxy.scrollTo(id, anchor: Self.anchor)
            }
        }
    }

    /// How far the column scrolls to bring `id` to the anchor in place of `previousID`, when both
    /// lines have been laid out and the move is short enough to string out line by line.
    private func glideDistance(from previousID: Int, to id: Int) -> CGFloat? {
        guard let from = tracking.frames[previousID], let to = tracking.frames[id] else { return nil }
        let distance = (to.minY + to.height * Self.anchor.y) - (from.minY + from.height * Self.anchor.y)
        guard distance != 0, abs(distance) <= max(minHeight, 1) * 0.6 else { return nil }
        return distance
    }

    /// 1 until the user takes hold during a move, then easing down to 0 over a quarter second.
    private func releaseFactor(at date: Date) -> CGFloat {
        guard let glideRelease else { return 1 }
        let progress = min(max(date.timeIntervalSince(glideRelease) / LyricGlide.releaseDuration, 0), 1)
        return CGFloat(1 - progress * progress * (3 - 2 * progress))
    }

    private func glideLag(ofRow index: Int, at date: Date, release: CGFloat) -> CGFloat {
        guard !glides.isEmpty else { return 0 }
        var lag: CGFloat = 0
        for glide in glides {
            let rowLag = glide.lag(ofRow: index, at: date)
            if let glideRelease, glide.start <= glideRelease {
                lag += rowLag * release
            } else {
                lag += rowLag
            }
        }
        return lag
    }

    /// The next time a move is over: its lines have settled, or the lag let go has faded out.
    /// Moves end in their own time (a short one settles sooner), so this is the earliest of them.
    private var glidesEnd: Date? {
        guard let settled = glides.map(\.end).min() else { return nil }
        guard let glideRelease else { return settled }
        return min(settled, glideRelease.addingTimeInterval(LyricGlide.releaseDuration))
    }

    /// Drops the moves that are over by `date`. Compares the same dates `glidesEnd` hands out, so
    /// a wake-up at exactly that time always clears something and the task moves on.
    private func finishGlides(at date: Date) {
        let release = glideRelease
        let hasFadedOut = release.map { date >= $0.addingTimeInterval(LyricGlide.releaseDuration) } ?? false
        glides.removeAll { glide in
            date >= glide.end
                || (hasFadedOut && release.map { glide.start <= $0 } == true)
        }
        if let release, !glides.contains(where: { $0.start <= release }) {
            glideRelease = nil
        }
    }
}

/// What the lyric scrolling keeps between updates without redrawing for it.
@MainActor
private final class LyricScrollTracking {
    /// Each line's place in the column, by line ID.
    var frames: [Int: CGRect] = [:]
    /// The line last brought to the anchor.
    var lineID: Int?
    /// Whether the column still rests where it was last brought, so the next move can be strung
    /// out from there. False once the user has scrolled it themselves.
    var isFollowing = false
    /// When the active line last changed with the column following it, to tell lines changing too
    /// fast to string out (`LyricGlide.minimumInterval`).
    var lastLineChange: Date?
}

/// One move of the lyrics to a new active line. The column scrolls `distance` on `animation`;
/// past the line just left, each line runs the same spring a step later than the one before it,
/// in the direction of travel. Drawn as each line's lag behind the column, which starts and ends
/// at zero.
private struct LyricGlide {
    static let response = 0.6
    static let dampingFraction = 0.78
    static var animation: Animation { .spring(response: response, dampingFraction: dampingFraction) }
    /// How much later each line sets off than the one before it.
    static let stagger: TimeInterval = 0.055
    /// Lines further along all wait as long as this many steps, and move as one.
    static let maxSteps = 9
    /// A line change this soon after the last one isn't strung out. At ten lines a second (the
    /// progress bar dragged across the lyrics) the lags of the moves still under way add up to
    /// about three lines' worth; this far apart, to about a quarter of one.
    static let minimumInterval: TimeInterval = 0.3
    /// How quickly the lag left over fades once the user takes hold, or lines change too fast.
    static let releaseDuration: TimeInterval = 0.25
    /// A lag this small, in points, no longer shows; a move is over once every line is within it.
    static let settleThreshold = 0.5
    /// Added to each move's worked-out end, to be safe.
    static let settleMargin: TimeInterval = 0.05

    // The spring's terms: how fast it swings, how quickly the swing dies away, and how fast it
    // rings while it does.
    private static let omega = 2 * Double.pi / response
    private static let decay = dampingFraction * omega
    private static let ringing = omega * (1 - dampingFraction * dampingFraction).squareRoot()

    let start: Date
    /// How far the column scrolls: positive when it moves up to a later line.
    let distance: CGFloat
    /// Index of the new active line.
    let target: Int
    /// When every line of this move has settled to within `settleThreshold`.
    let end: Date

    /// `rowCount` is how many lyric lines there are, so a move near either end of the lyrics,
    /// with fewer lines left to set off, ends sooner.
    init(start: Date, distance: CGFloat, target: Int, rowCount: Int) {
        self.start = start
        self.distance = distance
        self.target = target
        // The line that sets off last: as many steps past the one just left as there are lines
        // that way, up to `maxSteps`.
        let steps = distance > 0 ? rowCount - target : target + 1
        let lastDelay = Self.stagger * Double(min(max(steps, 0), Self.maxSteps))
        end = start.addingTimeInterval(lastDelay + Self.settleTime(for: distance))
    }

    /// How long a line's lag takes, once the line has set off, to come within `settleThreshold`:
    /// its spring stays within (1 + decay / ringing) · e^(-decay · t) of rest, times the distance.
    private static func settleTime(for distance: CGFloat) -> TimeInterval {
        let swing = abs(Double(distance)) * (1 + decay / ringing)
        guard swing > settleThreshold else { return settleMargin }
        return log(swing / settleThreshold) / decay + settleMargin
    }

    func lag(ofRow index: Int, at date: Date) -> CGFloat {
        // The line just left, and everything ahead of it, moves with the column.
        let steps = distance > 0 ? index - target + 1 : target + 1 - index
        guard steps > 0 else { return 0 }
        let delay = Self.stagger * Double(min(steps, Self.maxSteps))
        let elapsed = date.timeIntervalSince(start)
        return distance * CGFloat(Self.progress(elapsed) - Self.progress(elapsed - delay))
    }

    /// How far along the spring is `time` seconds after setting off from rest, 0 to 1. The same
    /// curve SwiftUI runs for `animation`: unit mass, stiffness (2π / response)², damping
    /// 4π · dampingFraction / response.
    static func progress(_ time: TimeInterval) -> Double {
        guard time > 0 else { return 0 }
        return 1 - exp(-decay * time) * (cos(ringing * time) + decay / ringing * sin(ringing * time))
    }
}

private extension ScrollPhase {
    /// The user's finger, or the fling it left, is moving the lyrics.
    var isUserDriven: Bool {
        self == .interacting || self == .decelerating
    }
}

/// One lyric line; tapping it seeks there. The active line is bright, full size and faintly lit;
/// the others dim with distance and shrink a little. Past `maxDistance` every line looks the same,
/// so the distance is capped there and a move of the active line leaves the far rows untouched.
private struct LyricLineRow: View, Equatable {
    static let maxDistance = 3
    #if os(tvOS)
    private static let font = Font.title3.bold()
    #else
    private static let font = Font.title.bold()
    #endif

    @Environment(PlayerController.self) private var player
    @State private var seekFeedbackTrigger = 0
    let line: LyricLine
    let distance: Int
    let isReachable: Bool
    let reduceMotion: Bool

    nonisolated static func == (lhs: LyricLineRow, rhs: LyricLineRow) -> Bool {
        lhs.distance == rhs.distance && lhs.isReachable == rhs.isReachable
            && lhs.reduceMotion == rhs.reduceMotion && lhs.line == rhs.line
    }

    var body: some View {
        Button {
            player.seek(toLyric: line)
            seekFeedbackTrigger += 1
        } label: {
            // One text style for every line (scales with Dynamic Type); the active line is
            // emphasised with scale, and other lines fade with distance. A springy, slightly
            // staggered animation makes each line change ripple outward from the current line.
            Text(line.text)
                .font(Self.font)
                .lineSpacing(3)
                .multilineTextAlignment(.leading)
                .foregroundStyle(.primary)
                .opacity(opacity)
                // A faint glow lifts the current line off the cover's colours.
                .shadow(color: .white.opacity(distance == 0 ? 0.32 : 0), radius: distance == 0 ? 10 : 0)
                .scaleEffect(distance == 0 || reduceMotion ? 1 : 0.95, anchor: .leading)
                .animation(animation, value: distance)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        #if os(tvOS)
        .buttonStyle(LyricLineFocusStyle())
        #else
        .buttonStyle(.plain)
        #endif
        .disabled(line.time == nil || !isReachable)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: seekFeedbackTrigger)
    }

    private var opacity: Double {
        switch distance {
        case 0:
            return 1
        case 1:
            return 0.46
        case 2:
            return 0.32
        default:
            return 0.22
        }
    }

    private var animation: Animation {
        guard !reduceMotion else {
            return .easeOut(duration: 0.2)
        }
        // Lines further from the current one start a touch later, so the change ripples out.
        return .spring(response: 0.45, dampingFraction: 0.82)
            .delay(Double(distance) * 0.04)
    }
}

#if os(tvOS)
/// The line under the remote lights up and grows a little, without the platter a plain button gets.
private struct LyricLineFocusStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration)
    }

    private struct Label: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .padding(.horizontal, 24)
                .padding(.vertical, 6)
                .background(.white.opacity(isFocused ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, -24)
                .padding(.vertical, -6)
                .scaleEffect(configuration.isPressed ? 0.98 : isFocused ? 1.03 : 1, anchor: .leading)
                .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isFocused)
                .animation(.spring(response: 0.3, dampingFraction: 0.65), value: configuration.isPressed)
        }
    }
}
#endif

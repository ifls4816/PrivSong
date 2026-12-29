import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

struct MiniPlayerView: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var accessoryPlacement
    @Environment(AppStore.self) private var store
    @Environment(PlayerController.self) private var player
    /// Bumped by the play and next buttons, for their light tap.
    @State private var transportFeedbackTrigger = 0

    @Namespace private var barSpace
    @State private var artworkFrame = CGRect.zero
    @State private var titleFrame = CGRect.zero
    let sources: MiniPlayerSources
    let expand: () -> Void

    var body: some View {
        let song = player.currentSong ?? player.restoredSong ?? store.lastPlayedSong
        let isInline = accessoryPlacement == .inline
        let artworkURL = song.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.thumbnail) }
        let artworkSize: CGFloat = 36
        let artworkCornerRadius = CornerRadius.artwork(artworkSize)
        let cornerRadius: CGFloat = isInline ? 26 : 16
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let space = barSpace

        HStack(spacing: 10) {
            // A real button (not a tap gesture) so VoiceOver and keyboard users can open the player.
            Button(action: openPlayer) {
                HStack(spacing: 10) {
                    // Stacked, so a new song's cover fades in over the last one in place.
                    ZStack {
                        if let song {
                            ArtworkView(url: artworkURL, cornerRadius: artworkCornerRadius)
                                .id(song.id)
                                .transition(.opacity)
                        } else {
                            RoundedRectangle(cornerRadius: artworkCornerRadius, style: .continuous)
                                .fill(.primary.opacity(0.08))
                            Image(systemName: "music.note")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: artworkSize, height: artworkSize)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { artworkFrame = $0 }

                    // Stacked too, so the old and new titles crossfade in place.
                    ZStack(alignment: .leading) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song?.name ?? "暂无歌曲")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(miniSubtitle(for: song))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(song?.id)
                        .transition(.opacity)
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { titleFrame = $0 }
                }
                // The bar turns animation off (see the end of `body`); a change of song still
                // crossfades the cover and the titles.
                .animation(.easeInOut(duration: 0.3), value: song?.id)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .accessibilityElement(children: .combine)
            .accessibilityHint("打开播放页")

            Button {
                transportFeedbackTrigger += 1
                if player.currentSong != nil {
                    player.togglePlayPause()
                } else if let song {
                    // Continue the queue saved from the last run; otherwise start this song.
                    if !player.resumeRestoredQueue() {
                        store.play(song: song, in: store.songs)
                    }
                }
            } label: {
                PlayButtonLabel(isLoading: player.currentSong != nil && player.isBuffering) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .foregroundStyle(.primary.opacity(song == nil ? 0.35 : 1))
                        // Play and pause morph into each other. The bar turns animation off,
                        // so the symbol brings its own.
                        .contentTransition(.symbolEffect(.replace))
                        .animation(.default, value: player.isPlaying)
                } spinner: {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.primary)
                }
                .frame(width: 36, height: 36)
                // Tappable over 44 pt, within the bar's 48 and without moving anything.
                .minimumHitTarget()
            }
            .buttonStyle(.plain)
            .disabled(song == nil)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

            Button {
                transportFeedbackTrigger += 1
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title3)
                    .frame(width: 36, height: 36)
                    .foregroundStyle(.primary.opacity(canSkip ? 1 : 0.35))
                    .minimumHitTarget()
            }
            .buttonStyle(.plain)
            .disabled(!canSkip)
            .accessibilityLabel("下一首")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .frame(maxWidth: 430, alignment: .leading)
        .coordinateSpace(name: barSpace)
        .background { MiniPlayerSource(sources: sources, id: barSpace, artwork: artworkFrame, titles: titleFrame) }
        // The accessory bar has a fixed height; cap text growth so it never clips.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        // No custom fill: the bottom accessory already sits in the system Liquid Glass capsule,
        // the same material as the tab bar. Painting over it made the two look different.
        .contentShape(shape)
        .transaction { transaction in
            transaction.animation = nil
        }
        .sensoryFeedback(.impact(weight: .light), trigger: transportFeedbackTrigger)
        // Only here: the bar is always on screen, so a failure is felt once wherever it happens.
        .sensoryFeedback(.error, trigger: player.hasPlaybackFailed) { _, failed in failed }
    }

    /// 下一首 also works on the queue saved from the last run, before anything has played.
    private var canSkip: Bool {
        player.currentSong != nil || player.restoredSong != nil
    }

    private func miniSubtitle(for song: AudioItem?) -> String {
        if player.hasPlaybackFailed {
            return "播放失败，点按播放重试"
        }
        return song.map { $0.artistLine.isEmpty ? "暂无艺术家" : $0.artistLine } ?? "播放后会显示当前歌曲"
    }

    private func openPlayer() {
        guard player.currentSong != nil || player.restoredSong != nil || store.lastPlayedSong != nil else { return }
        sources.select(barSpace)
        expand()
    }
}

private extension View {
    /// Goes on a menu whose label is framed to at least 44 points square (around a `width` ×
    /// `height` glyph slot): hands the extra room back to the row, so the glyph and everything
    /// around it stay where they were while the menu itself keeps its 44 points. Buttons use
    /// `minimumHitTarget()` on the label instead, which only spills a tappable background past
    /// it; a menu may be hosted by UIKit, which takes taps only inside the menu's own frame.
    func menuHitTargetOverhang(width: CGFloat, height: CGFloat) -> some View {
        padding(.horizontal, -max(44 - width, 0) / 2)
            .padding(.vertical, -max(44 - height, 0) / 2)
    }
}

struct NowPlayingView: View {
    @Environment(AppStore.self) private var store
    @Environment(PlayerController.self) private var player
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sources: MiniPlayerSources
    let sourceColorScheme: ColorScheme
    let keepsHeaderAppearance: Bool
    let close: () -> Void
    let onOpenAlbum: (AudioItem) -> Bool
    let onOpenArtist: (AudioItem) -> Bool
    /// Told when the page comes to cover the tabs completely, and again as soon as it stops
    /// (a drag or a dismissal moving it), so the tabs can pause animations no one can see.
    let onCoverChange: (Bool) -> Void

    @State private var mode: PlayerMode = .nowPlaying
    @State private var scrubElapsed: TimeInterval = 0
    @State private var isScrubbing = false
    @State private var source: MiniPlayerFrames?
    @State private var presentation = PlayerPresentationProgress()
    @State private var pullStart: CGFloat?
    @State private var prefersDarkChrome = false
    @State private var viewportSize: CGSize = .zero
    @State private var isVerticalPull: Bool?
    @State private var didReleaseLanding = false
    @State private var isClosing = false
    @GestureState private var isDragging = false
    // Haptic triggers, bumped only by the user's own taps, so a like synced from elsewhere or
    // a sleep timer running out stays silent.
    @State private var favoriteFeedbackTrigger = 0
    @State private var sleepTimerFeedbackTrigger = 0
    @State private var playlistFeedbackTrigger = 0
    /// The song the 加入歌单 sheet is open for: the one playing when it was opened.
    @State private var songForPlaylist: AudioItem?
    /// The song whose cover was last shown, to tell a change of song from the page opening.
    @State private var artworkSongID: String?
    /// A new song's cover, held at its paused size until the song is playing.
    @State private var waitingArtworkSongID: String?
    /// Whether the held cover has been small long enough to be seen; it grows only after that.
    @State private var hasShownWaitingArtwork = false
    /// Bumped by play, pause and the skip buttons, for their light tap.
    @State private var transportFeedbackTrigger = 0
    /// The side the next song's titles come in from: trailing for 下一首 and an automatic
    /// advance, leading for 上一首.
    @State private var titleEntryEdge: Edge = .trailing

    private let sleepTimerOptions: [(title: String, duration: TimeInterval)] = [
        ("8小时", 8 * 60 * 60),
        ("6小时", 6 * 60 * 60),
        ("5小时", 5 * 60 * 60),
        ("4小时", 4 * 60 * 60),
        ("3小时", 3 * 60 * 60),
        ("2小时", 2 * 60 * 60),
        ("60分钟", 60 * 60),
        ("30分钟", 30 * 60),
        ("15分钟", 15 * 60)
    ]

    private var motionProgress: CGFloat {
        reduceMotion || source == nil ? 1 : presentation.visible
    }

    var body: some View {
        if let song = player.currentSong ?? player.restoredSong ?? store.lastPlayedSong {
            GeometryReader { safeArea in
                playerSurface(song: song, insets: safeArea.safeAreaInsets)
                    .ignoresSafeArea(.container)
            }
            // The page fits a cover and fixed rows of controls into one screen; text larger than
            // this pushed the 歌词, 定时 and 队列 row off a small phone.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .onAppear {
                UIApplication.shared.isIdleTimerDisabled = store.keepsScreenAwakeOnPlayerPage
            }
            .task {
                // Start after the transparent presentation has laid out its collapsed frame.
                await Task.yield()
                guard !Task.isCancelled, !isClosing, pullStart == nil else { return }
                expandPlayer()
            }
            .onDisappear {
                presentation.stop()
                if !didReleaseLanding { sources.cancelLanding() }
                UIApplication.shared.isIdleTimerDisabled = false
                onCoverChange(false)
            }
            .onChange(of: presentation.visible >= 1) { _, covers in
                onCoverChange(covers)
            }
            .onChange(of: presentation.visible) { previous, current in
                if current <= 0.12 && (isClosing || pullStart != nil) {
                    updateLanding(at: current)
                } else if current > previous {
                    sources.cancelLanding()
                    didReleaseLanding = false
                }
            }
            .allowsHitTesting(!isClosing)
            .preferredColorScheme(prefersDarkChrome ? .dark : nil)
            .accessibilityAction(.escape, dismissPlayer)
            .onChange(of: isDragging) { _, dragging in
                guard !dragging else { return }
                isVerticalPull = nil
                if pullStart != nil && !isClosing { expandPlayer() }
                pullStart = nil
            }
            .onChange(of: store.keepsScreenAwakeOnPlayerPage) { _, enabled in
                UIApplication.shared.isIdleTimerDisabled = enabled
            }
            .sensoryFeedback(.impact(weight: .light), trigger: favoriteFeedbackTrigger)
            .sensoryFeedback(.selection, trigger: sleepTimerFeedbackTrigger)
            .sensoryFeedback(.success, trigger: playlistFeedbackTrigger)
            .sensoryFeedback(.impact(weight: .light), trigger: transportFeedbackTrigger)
            .sheet(item: $songForPlaylist) { song in
                AddToPlaylistSheet(song: song) { playlistFeedbackTrigger += 1 }
                    .presentationDetents([.medium, .large])
                    .environment(store)
            }
            .task(id: song.id) {
                await settleArtwork(for: song.id)
            }
            // A held cover grows as soon as its song is really playing.
            .onChange(of: player.isPlaying && !player.isBuffering) {
                releaseWaitingArtwork()
            }
            // Once a song has come in, the next change is a step forward unless 上一首 says
            // otherwise.
            .onChange(of: song.id) {
                titleEntryEdge = .trailing
            }
        } else {
            Color.clear.onAppear(perform: close)
        }
    }

    private func expandPlayer() {
        let curve = reduceMotion ? UnitCurve.easeOut : PlayerPresentationProgress.openingCurve
        presentation.animate(to: 1, duration: reduceMotion ? 0.16 : 0.38, curve: curve) {
            // The hero pages already own the status bar backdrop. Switching the entire
            // window to dark and back makes UIKit recolor its foreground during dismissal.
            prefersDarkChrome = !keepsHeaderAppearance
        }
    }

    private func playerSurface(song: AudioItem, insets: EdgeInsets) -> some View {
        // This initializer looks up the cached cover. Keep it outside the per-frame layout.
        let background = PlayerPageBackground(imageURL: store.imageURL(for: song, size: ArtworkPixelSize.large))
        return GeometryReader { viewport in
            let bounds = viewport.frame(in: .global)
            let origin = (source?.bar ?? bounds).offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            // Fully open, the backdrop is opaque from edge to edge and the panel is the whole
            // window, so the material under the backdrop and the panel's silhouette only cost
            // GPU time. Both are switched in place (never added or removed), so nothing on the
            // page is rebuilt on the way in or out of rest.
            let isAtRest = presentation.visible >= 1
            ZStack(alignment: .top) {
                // Continue the mini player's material behind the artwork color as the panel grows.
                // At rest the opaque backdrop hides it completely, so it isn't drawn.
                Rectangle()
                    .fill(.regularMaterial)
                    .background(.background.opacity(0.78))
                    .environment(\.colorScheme, sourceColorScheme)
                    .opacity(isAtRest ? 0 : 1)
                background
                    .modifier(PlayerSurfaceFade(progress: motionProgress))
                GeometryReader { page in
                    let size = sanitizedPageSize(page.size)
                    if usesWideLayout(size) {
                        widePage(song: song, size: size)
                    } else {
                        nowPlayingPage(song: song, size: size)
                    }
                }
                .padding(insets)

                Button(action: dismissPlayer) {
                    Capsule()
                        .fill(.white.opacity(0.55))
                        .frame(width: 36, height: 5)
                        .modifier(PlayerControlsReveal(progress: motionProgress))
                        .frame(width: 88, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起播放页")
                // Lyrics and queue own their scrolling area; the entire top strip still dismisses.
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .simultaneousGesture(dismissDrag, isEnabled: mode != .nowPlaying)
                .padding(.top, max(insets.top - 8, 0))
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
            .mask {
                // At rest the panel is a full-window ConcentricRectangle: the window's own
                // corners, which the window clips to anyway. A plain rectangle matches it there
                // and is the cheapest mask to draw. The modifier itself stays, since taking it off
                // would give the whole page a new identity and reset the lyrics and queue.
                if isAtRest {
                    Rectangle()
                } else {
                    PlayerPanelMask(source: origin, progress: motionProgress)
                }
            }
            // Hand the surface back only once the panel nearly matches the bar.
            .modifier(PlayerSurfaceFade(progress: motionProgress / 0.035))
            .opacity(reduceMotion || source == nil ? Double(presentation.visible) : 1)
            // Keep the recognizer on a stationary surface throughout the animated mask.
            .contentShape(Rectangle())
            .simultaneousGesture(dismissDrag, isEnabled: mode == .nowPlaying)
            .onChange(of: bounds.size, initial: true) { _, size in
                viewportSize = size
                refreshSource()
            }
        }
    }

    private func refreshSource() {
        guard let frames = sources.frames(),
              abs(frames.windowSize.width - viewportSize.width) < 1,
              abs(frames.windowSize.height - viewportSize.height) < 1 else {
            // The native accessory may detach briefly during a handoff. Keep its last
            // measured position unless the window itself resized.
            if source?.windowSize != viewportSize { source = nil }
            return
        }
        source = frames
    }

    private func updateLanding(at progress: CGFloat) {
        guard !didReleaseLanding, !reduceMotion, source != nil else { return }
        sources.compressLanding((0.12 - progress) / 0.09)
        if isClosing && progress <= 0.03 {
            sources.releaseLanding()
            didReleaseLanding = true
        }
    }

    private func dismissPlayer() {
        guard !isClosing else { return }
        let visible = presentation.visible
        if visible >= 1 { refreshSource() }
        isClosing = true
        if visible <= 0.12 { updateLanding(at: visible) }
        let duration = reduceMotion ? 0.16 : 0.13 + 0.19 * Double(visible)
        presentation.animate(to: 0, duration: duration, curve: .easeOut) {
            updateLanding(at: 0)
            close()
        }
    }

    private var dismissDrag: some Gesture {
        let height = viewportSize.height
        return DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                guard !isClosing else { return }
                if isVerticalPull == nil {
                    isVerticalPull = !isScrubbing && PlayerPull.startsDismissal(value.translation)
                }
                guard isVerticalPull == true else { return }
                updatePull(distance: value.translation.height, height: height)
            }
            .onEnded { value in
                guard isVerticalPull == true, !isClosing else { return }
                endPull(distance: value.translation.height, velocity: value.velocity.height, height: height)
            }
    }

    private func updatePull(distance: CGFloat, height: CGFloat) {
        let start = pullStart ?? presentation.visible
        if pullStart == nil {
            pullStart = start
            if start >= 1 { refreshSource() }
        }
        presentation.track(PlayerPull.expansion(from: start, distance: distance, height: height))
    }

    private func endPull(distance: CGFloat, velocity: CGFloat, height: CGFloat) {
        guard let start = pullStart else { return }
        pullStart = nil
        if PlayerPull.shouldDismiss(from: start, distance: distance, velocity: velocity, height: height) {
            dismissPlayer()
        } else {
            expandPlayer()
        }
    }

    /// On a change of song the new cover starts at its paused size and grows once the song is
    /// actually playing, as it does when playback is resumed. The wait for playback isn't a loop
    /// here: `releaseWaitingArtwork()` also runs whenever the player starts playing or stops
    /// buffering.
    private func settleArtwork(for songID: String) async {
        let previousID = artworkSongID
        artworkSongID = songID
        // Opening the page shows the cover as it is.
        guard let previousID, previousID != songID else { return }

        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            waitingArtworkSongID = songID
            hasShownWaitingArtwork = false
        }

        // Long enough to see the cover start small. A newer song or closing the page cancels it.
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        hasShownWaitingArtwork = true
        releaseWaitingArtwork()
    }

    /// Grows a held cover once it has been seen small and its song is playing, not buffering.
    private func releaseWaitingArtwork() {
        guard waitingArtworkSongID != nil,
              hasShownWaitingArtwork,
              player.isPlaying,
              !player.isBuffering else { return }
        withAnimation(.smooth(duration: 0.4, extraBounce: 0)) {
            waitingArtworkSongID = nil
        }
    }

    /// Two columns when the page is clearly wider than tall (iPhone landscape, iPad split view,
    /// resizable windows). Judged by the space the page gets, not by the device.
    private func usesWideLayout(_ size: CGSize) -> Bool {
        size.width > size.height * 1.15 || (verticalSizeClass == .compact && size.width > size.height)
    }

    private func nowPlayingPage(song: AudioItem, size: CGSize) -> some View {
        let pageWidth = safeDimension(size.width)
        let pageHeight = safeDimension(size.height)
        let contentWidth = min(max(pageWidth - 48, 1), 352)
        let compactHeight = pageHeight < 760
        let artworkSlotSize = min(contentWidth * (compactHeight ? 0.92 : 1.0), compactHeight ? 312 : 352)
        let playingArtworkSize = artworkSlotSize * (compactHeight ? 0.84 : 0.86)
        let pausedArtworkScale = compactHeight ? CGFloat(0.82) : CGFloat(0.84)
        let upperHeight = min(artworkSlotSize + (compactHeight ? 58 : 92), compactHeight ? 370 : 444)
        let topOffset: CGFloat = compactHeight ? 22 : 28
        let titleGap: CGFloat = compactHeight ? 22 : 32
        let progressGap: CGFloat = compactHeight ? 9 : 10

        return VStack(spacing: 0) {
            Color.clear.frame(height: topOffset)

            upperContent(
                song: song,
                width: contentWidth,
                height: upperHeight,
                artworkSize: playingArtworkSize,
                pausedArtworkScale: pausedArtworkScale
            )
            // Sized first, but only into the room the rows below leave it: on a short screen or
            // with large text the cover shrinks rather than pushing 歌词, 定时 and 队列 off the
            // bottom.
            .layoutPriority(1)

            Color.clear.frame(height: titleGap)

            VStack(alignment: .leading, spacing: progressGap) {
                songHeader(song)
                progressControls(song: song)
            }
            .frame(width: contentWidth)

            GeometryReader { lowerProxy in
                lowerControls(
                    contentWidth: contentWidth,
                    screenWidth: pageWidth,
                    height: lowerProxy.size.height,
                    compactHeight: compactHeight,
                    song: song
                )
            }
            .frame(minHeight: PlayerLowerControlsMetrics.minimumHeight(compactHeight: compactHeight), maxHeight: .infinity)
            .modifier(PlayerControlsReveal(progress: motionProgress))
        }
        .frame(width: pageWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 4)
    }

    private func lowerControls(contentWidth: CGFloat, screenWidth: CGFloat, height: CGFloat, compactHeight: Bool, song: AudioItem) -> some View {
        let contentWidth = safeDimension(contentWidth)
        let screenWidth = safeDimension(screenWidth)
        let height = safeDimension(height)
        let transportHeight = PlayerLowerControlsMetrics.transportHeight
        let volumeHeight = PlayerVolumeMetrics.height
        let bottomBarHeight = PlayerLowerControlsMetrics.bottomBarHeight(compactHeight: compactHeight)
        let availableGap = max(0, height - transportHeight - volumeHeight - bottomBarHeight)
        let targetTopGap = compactHeight ? CGFloat(24) : CGFloat(30)
        let targetMiddleGap = compactHeight ? CGFloat(34) : CGFloat(42)
        let targetLowerGap = compactHeight ? CGFloat(36) : CGFloat(44)
        let targetGap = targetTopGap + targetMiddleGap + targetLowerGap
        let gapScale = targetGap > 0 ? min(1, availableGap / targetGap) : 1
        let topGap = targetTopGap * gapScale
        let middleGap = targetMiddleGap * gapScale
        let lowerGap = targetLowerGap * gapScale

        return VStack(spacing: 0) {
            Color.clear.frame(height: topGap)

            transportControls(width: contentWidth, song: song)
                .frame(width: contentWidth, height: transportHeight, alignment: .center)

            Color.clear.frame(height: middleGap)

            volumeControl
                .frame(width: contentWidth, height: volumeHeight, alignment: .center)

            Color.clear.frame(height: lowerGap)

            bottomBar(width: screenWidth)
                .frame(height: bottomBarHeight, alignment: .top)
        }
        .frame(width: screenWidth, height: height, alignment: .top)
    }

    /// Square artwork on the left, the controls in a column on the right. In lyrics or queue
    /// mode the column shows that panel above one compact row of controls.
    private func widePage(song: AudioItem, size: CGSize) -> some View {
        let horizontalPadding: CGFloat = 24
        let columnSpacing = min(max(size.width * 0.05, 20), 56)
        let artworkEdge = max(min(size.height - 32, size.width * 0.42), 0)
        let columnWidth = max(min(380, size.width - horizontalPadding * 2 - columnSpacing - artworkEdge), 1)

        return HStack(spacing: columnSpacing) {
            artwork(song, edge: artworkEdge, pausedScale: 0.84)

            wideColumn(song: song, width: columnWidth)
                .padding(.vertical, 16)
        }
        .frame(width: size.width, height: size.height)
    }

    /// The right-hand column of the wide layout: the same controls as the portrait page, with
    /// gaps that shrink to fit a short window.
    @ViewBuilder
    private func wideColumn(song: AudioItem, width: CGFloat) -> some View {

        switch mode {
        case .nowPlaying:
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    songHeader(song)
                    progressControls(song: song)
                }

                controlGap(minLength: 8, maxLength: 28)

                transportControls(width: width, song: song)
                    .modifier(PlayerControlsReveal(progress: motionProgress))

                controlGap(minLength: 8, maxLength: 28)

                volumeRow
                    .modifier(PlayerControlsReveal(progress: motionProgress))
                    .layoutPriority(2)

                controlGap(minLength: 8, maxLength: 28)

                bottomBar(width: width)
                    .modifier(PlayerControlsReveal(progress: motionProgress))
            }
            .frame(width: width)
            .frame(maxHeight: .infinity)
        case .lyrics, .queue:
            VStack(spacing: 12) {
                // Stacked so the outgoing and incoming panels share one place while they cross.
                ZStack {
                    modePanel(song: song)
                        .id(mode)
                        .transition(panelTransition)
                }
                .frame(maxHeight: .infinity)
                .modifier(PlayerControlsReveal(progress: motionProgress))

                compactControls(song: song, width: width)
                    .modifier(PlayerControlsReveal(progress: motionProgress))
            }
            .frame(width: width)
            .overlay(alignment: .topLeading) {
                songHeader(song)
                    .opacity(1 - Double(motionProgress))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .transition(panelTransition)
        }
    }

    /// Space between control rows: at least `minLength`, growing to `maxLength` when there's room.
    private func controlGap(minLength: CGFloat, maxLength: CGFloat) -> some View {
        Color.clear
            .frame(minHeight: minLength, maxHeight: maxLength)
            .accessibilityHidden(true)
    }

    private func sanitizedPageSize(_ size: CGSize) -> CGSize {
        CGSize(width: safeDimension(size.width), height: safeDimension(size.height))
    }

    private func safeDimension(_ value: CGFloat) -> CGFloat {
        guard value.isFinite, value > 0 else { return 1 }
        return value
    }

    /// The cover, lyrics or queue above the titles: `height` tall when there's room, shorter
    /// (down to a floor) when the rows below need it.
    @ViewBuilder
    private func upperContent(
        song: AudioItem,
        width: CGFloat,
        height: CGFloat,
        artworkSize: CGFloat,
        pausedArtworkScale: CGFloat
    ) -> some View {
        let minimumHeight = min(height, 120)

        ZStack {
            GeometryReader { proxy in
                let edge = artworkSize * min(proxy.size.height / max(height, 1), 1)
                artwork(song, edge: edge, pausedScale: pausedArtworkScale)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .opacity(mode == .nowPlaying ? 1 : 1 - Double(motionProgress))
            .allowsHitTesting(mode == .nowPlaying)

            if mode != .nowPlaying {
                modePanel(song: song)
                    .modifier(PlayerControlsReveal(progress: motionProgress))
                    // A new identity per mode, so going straight between lyrics and the queue
                    // crosses over with the same rise and fade as opening either one.
                    .id(mode)
                    .transition(panelTransition)
            }
        }
        .frame(width: width)
        .frame(minHeight: minimumHeight, maxHeight: height)
    }

    /// Lyrics and the queue rise a little into place as they fade in, and sink as they fade out.
    private var panelTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12))
    }

    @ViewBuilder
    private func modePanel(song: AudioItem) -> some View {
        switch mode {
        case .nowPlaying:
            EmptyView()
        case .lyrics:
            LyricsPanelView(
                song: song,
                timeline: player.timeline,
                fallbackDuration: song.duration,
                isPlaybackActive: player.currentSong != nil,
                scrubElapsed: scrubElapsed,
                isScrubbing: isScrubbing
            )
        case .queue:
            QueuePlayerView()
        }
    }

    /// The cover, shrunk to `pausedScale` while paused and grown back when playback starts.
    private func artwork(_ song: AudioItem, edge: CGFloat, pausedScale: CGFloat) -> some View {
        let isExpanded = player.isPlaying && waitingArtworkSongID != song.id
        let visibleEdge = edge * (isExpanded ? 1 : pausedScale)
        // Lay out the cover once; only its transform and outer silhouette follow the drag.
        let cover = ArtworkView(url: store.imageURL(for: song, size: ArtworkPixelSize.large), cornerRadius: 0)
            .frame(width: edge, height: edge)
        return GeometryReader { slot in
            let frame = slot.frame(in: .global)
            let start = source?.artwork ?? frame
            let p = motionProgress
            let side = start.width + (visibleEdge - start.width) * p
            let startRadius = CornerRadius.artwork(start.width)
            let endRadius = CornerRadius.artwork(edge) * (isExpanded ? 1 : pausedScale)
            cover
                .scaleEffect(side / max(edge, 1))
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: startRadius + (endRadius - startRadius) * p, style: .continuous))
                .shadow(color: .black.opacity(0.26 * Double(p)), radius: 20 * p, y: 10 * p)
                .position(
                    x: edge / 2 + (start.midX - frame.midX) * (1 - p),
                    y: edge / 2 + (start.midY - frame.midY) * (1 - p)
                )
        }
        .frame(width: edge, height: edge)
        .contentShape(Rectangle())
        .animation(.smooth(duration: 0.32, extraBounce: 0), value: isExpanded)
    }

    /// The title and artist, with 喜欢 beside them.
    private func songHeader(_ song: AudioItem) -> some View {
        let start = source?.titles
        let remaining = 1 - motionProgress
        return HStack(alignment: .center, spacing: 12) {
            // A new song's titles push the old ones out, coming in from `titleEntryEdge`.
            // Stacked so both have the same place while they pass, and clipped to the column so
            // they don't slide over 喜欢 or past the page margin. The clip reaches a little above
            // and below, so tall glyphs aren't cut.
            ZStack(alignment: .leading) {
                songTitles(song)
                    .id(song.id)
                    .transition(.push(from: titleEntryEdge))
            }
            .padding(.vertical, 6)
            .clipped()
            .padding(.vertical, -6)
            .animation(.smooth(duration: 0.35), value: song.id)
            .visualEffect { effect, proxy in
                let frame = proxy.frame(in: .global)
                let origin = start ?? frame
                let scale = min(origin.height / max(frame.height, 1), 1)
                return effect
                    .scaleEffect(1 - (1 - scale) * remaining, anchor: .topLeading)
                    .offset(x: (origin.minX - frame.minX) * remaining,
                            y: (origin.minY - frame.minY) * remaining)
            }

            favoriteButton(song)
                .modifier(PlayerControlsReveal(progress: motionProgress))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func songTitles(_ song: AudioItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                if onOpenAlbum(song) { dismissPlayer() }
            } label: {
                Text(song.name)
                    .font(.headline.weight(.bold))
                    .modifier(PlayerTitleInk(label: .primary, sourceScheme: sourceColorScheme, progress: motionProgress))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityHint("前往专辑")

            Button {
                if onOpenArtist(song) { dismissPlayer() }
            } label: {
                Text(song.artistLine)
                    .font(.subheadline.weight(.semibold))
                    .modifier(PlayerTitleInk(label: .secondary, sourceScheme: sourceColorScheme, progress: motionProgress))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityHint("前往艺术家")

            if player.hasPlaybackFailed {
                Label("播放失败，点按播放重试", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func progressControls(song: AudioItem) -> some View {
        let remaining = 1 - motionProgress
        let titleBottom = source?.titles.maxY
        return PlaybackProgressControls(
            songID: song.id,
            timeline: player.timeline,
            fallbackDuration: song.duration,
            isPlaybackActive: player.currentSong != nil,
            scrubElapsed: $scrubElapsed,
            isScrubbing: $isScrubbing
        ) { targetElapsed in
            player.seek(toElapsed: targetElapsed)
        }
        // Follow the title as the slider fades so the thumb never crosses the moving text.
        .modifier(PlayerControlsReveal(start: 0.74, progress: motionProgress))
        .visualEffect { effect, proxy in
            let top = proxy.frame(in: .global).minY
            return effect.offset(y: ((titleBottom ?? top) - top) * remaining)
        }
    }

    private func transportControls(width: CGFloat, song: AudioItem) -> some View {
        let spacing = min(max((width - 236) / 4, 8), 22)

        return HStack(spacing: spacing) {
            moreMenu(song)
            skipButton(forward: false, compact: false)
            playPauseButton(song: song, compact: false)
            skipButton(forward: true, compact: false)
            PlaybackModeButton(width: 36, height: 44)
        }
        .frame(width: width)
        .foregroundStyle(.primary)
    }

    /// Previous or next track. `compact` is the smaller size used under lyrics or the queue in
    /// the wide layout.
    private func skipButton(forward: Bool, compact: Bool) -> some View {
        Button {
            skip(forward: forward)
        } label: {
            Image(systemName: forward ? "forward.fill" : "backward.fill")
                .font(.system(size: compact ? 22 : 28, weight: .semibold))
                .frame(width: 48, height: compact ? 48 : 52)
        }
        // The queue saved from the last run can be skipped through before anything has played.
        .disabled(player.currentSong == nil && player.restoredSong == nil)
        .opacity(player.currentSong == nil && player.restoredSong == nil ? 0.42 : 1)
        .buttonStyle(.plain)
        .accessibilityLabel(forward ? "下一首" : "上一首")
    }

    /// 上一首 or 下一首, with a light tap. The new titles come in from the side skipped toward.
    /// Titles on their way out keep the transition they were last drawn with, so when the side
    /// changes, the current titles are redrawn with it first and the song changes a moment later.
    private func skip(forward: Bool) {
        transportFeedbackTrigger += 1
        let edge: Edge = forward ? .trailing : .leading
        guard titleEntryEdge != edge else {
            changeSong(forward: forward)
            return
        }
        titleEntryEdge = edge
        Task {
            try? await Task.sleep(for: .milliseconds(20))
            changeSong(forward: forward)
        }
    }

    private func changeSong(forward: Bool) {
        let songID = player.currentSong?.id
        if forward {
            player.next()
        } else {
            player.previous()
        }
        // 上一首 that only went back to the start of the song changes nothing, so the next
        // change, likely an automatic advance, comes in from the trailing side again.
        if player.currentSong?.id == songID {
            titleEntryEdge = .trailing
        }
    }

    private func playPauseButton(song: AudioItem, compact: Bool) -> some View {
        let isLoading = player.isBuffering || player.isSeeking
        let loadingStatus = player.isSeeking ? "正在跳转" : "正在缓冲"

        return Button {
            transportFeedbackTrigger += 1
            if player.currentSong == nil {
                // Continue the queue saved from the last run; otherwise start this song.
                if !player.resumeRestoredQueue() {
                    store.play(song: song, in: store.songs)
                }
            } else {
                player.togglePlayPause()
            }
        } label: {
            PlayButtonLabel(
                isLoading: isLoading,
                loadingAnimation: reduceMotion ? nil : .easeInOut(duration: 0.18)
            ) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: compact ? 34 : 45, weight: .semibold))
                    // Play and pause morph into each other; a symbol change only morphs
                    // inside an animation.
                    .contentTransition(.symbolEffect(.replace))
                    .animation(.default, value: player.isPlaying)
            } spinner: {
                PlaybackLoadingWave(reduceMotion: reduceMotion)
                    .scaleEffect(compact ? 0.82 : 1)
                    .accessibilityHidden(true)
            }
            .frame(width: compact ? 56 : 68, height: compact ? 52 : 62)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
        .accessibilityValue(isLoading ? loadingStatus : "")
    }

    private func favoriteButton(_ song: AudioItem) -> some View {
        let isFavorite = store.isFavorite(song)
        return Button {
            store.toggleFavorite(song)
            favoriteFeedbackTrigger += 1
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.system(size: 18, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: isFavorite)
                .animation(.default, value: isFavorite)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
                // 36 pt wide in the row, tappable over 44.
                .minimumHitTarget()
                .foregroundStyle(isFavorite ? .primary : .secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFavorite ? "取消喜欢" : "喜欢")
    }

    /// 加入歌单, then 前往专辑 and 前往艺术家, which the title and artist also open.
    private func moreMenu(_ song: AudioItem) -> some View {
        let hasAlbum = song.album?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        return Menu {
            Button {
                songForPlaylist = song
            } label: {
                Label("加入歌单", systemImage: "music.note.list")
            }
            .disabled(!song.canJoinPlaylists)

            Divider()

            Button {
                if onOpenAlbum(song) { dismissPlayer() }
            } label: {
                Label("前往专辑", systemImage: "square.stack")
            }
            // Album and artist pages list the server's library, which has no NetEase songs.
            .disabled(song.netease != nil || !hasAlbum)

            Button {
                if onOpenArtist(song) { dismissPlayer() }
            } label: {
                Label("前往艺术家", systemImage: "music.mic")
            }
            .disabled(song.netease != nil)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 36, height: 44)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        // The transport row keeps laying it out 36 pt wide.
        .menuHitTargetOverhang(width: 36, height: 44)
        .accessibilityLabel("更多")
    }

    /// The volume row of the wide layout, left out only when the window is too short for every
    /// control; the volume buttons still work.
    private var volumeRow: some View {
        ViewThatFits(in: .vertical) {
            volumeControl
            Color.clear
                .frame(height: 0)
        }
    }

    private var volumeControl: some View {
        let iconOffsetY: CGFloat = -0.4
        let height = PlayerVolumeMetrics.height

        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 18, height: height, alignment: .center)
                .offset(y: iconOffsetY)
                .accessibilityHidden(true)
            SystemVolumeSlider()
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .transaction { transaction in
                    transaction.disablesAnimations = true
                }
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 18, height: height, alignment: .center)
                .offset(y: iconOffsetY)
                .accessibilityHidden(true)
        }
        .frame(height: height, alignment: .center)
        .frame(maxWidth: .infinity)
        .foregroundStyle(.secondary)
    }

    private func bottomBar(width: CGFloat) -> some View {
        HStack(spacing: 48) {
            playerModeButton(.lyrics, icon: "quote.bubble")
            sleepTimerButton
            playerModeButton(.queue, icon: "list.bullet")
        }
        .frame(width: width)
    }

    /// The one row kept under lyrics or the queue in the wide layout: playback, and the way back.
    private func compactControls(song: AudioItem, width: CGFloat) -> some View {
        HStack(spacing: 0) {
            playerModeButton(.lyrics, icon: "quote.bubble")
            Spacer(minLength: 4)
            HStack(spacing: 12) {
                skipButton(forward: false, compact: true)
                playPauseButton(song: song, compact: true)
                skipButton(forward: true, compact: true)
            }
            .foregroundStyle(.primary)
            Spacer(minLength: 4)
            playerModeButton(.queue, icon: "list.bullet")
        }
        .frame(width: width)
    }

    private var sleepTimerButton: some View {
        Menu {
            if let sleepTimerRemainingText {
                Section {
                    Text("剩余 \(sleepTimerRemainingText)")
                }
            }

            Section("睡眠播放") {
                Picker("睡眠播放", selection: sleepTimerSelection) {
                    ForEach(sleepTimerOptions, id: \.title) { option in
                        Text(option.title)
                            .tag(option.title)
                    }
                }
            }

            if player.sleepTimerEndDate != nil {
                Section {
                    Button("关闭睡眠播放", role: .destructive) {
                        player.cancelSleepTimer()
                        sleepTimerFeedbackTrigger += 1
                    }
                }
            }
        } label: {
            Image(systemName: "moon.zzz")
                .font(.system(size: 18, weight: .semibold))
                .symbolEffect(.breathe, isActive: player.sleepTimerEndDate != nil)
                .frame(width: 34, height: 28)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .foregroundStyle(player.sleepTimerEndDate == nil ? .secondary : .primary)
        }
        .buttonStyle(.plain)
        // The bottom bar keeps laying it out as 34 × 28, 48 from its neighbours.
        .menuHitTargetOverhang(width: 34, height: 28)
        .accessibilityLabel("睡眠定时")
        .accessibilityValue(sleepTimerRemainingText.map { "剩余 \($0)" } ?? "关")
    }

    /// Checks the option of the running timer, read from the player so it survives reopening the
    /// player page and clears when the timer fires or is cancelled.
    private var sleepTimerSelection: Binding<String> {
        Binding(
            get: {
                let duration = player.sleepTimerDuration
                return sleepTimerOptions.first { $0.duration == duration }?.title ?? ""
            },
            set: { title in
                guard let option = sleepTimerOptions.first(where: { $0.title == title }) else { return }
                player.setSleepTimer(after: option.duration)
                sleepTimerFeedbackTrigger += 1
            }
        )
    }

    private var sleepTimerRemainingText: String? {
        player.sleepTimerEndDate.map { sleepTimerRemainingText(until: $0, from: Date()) }
    }

    private func sleepTimerRemainingText(until endDate: Date, from referenceDate: Date) -> String {
        let remainingSeconds = max(0, endDate.timeIntervalSince(referenceDate))
        guard remainingSeconds >= 60 else { return "不到1分钟" }

        let totalMinutes = max(1, Int((remainingSeconds / 60).rounded()))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0, minutes > 0 {
            return "\(hours)小时\(minutes)分钟"
        }
        if hours > 0 {
            return "\(hours)小时"
        }
        return "\(minutes)分钟"
    }

    /// Shows the cover, lyrics or the queue, with the spring every way of switching uses.
    private func switchMode(to target: PlayerMode) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.35, dampingFraction: 0.86)) {
            mode = target
        }
    }

    private func playerModeButton(_ target: PlayerMode, icon: String) -> some View {
        Button {
            switchMode(to: mode == target ? .nowPlaying : target)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 34, height: 28)
                // Laid out at 34 × 28 in the bottom bar and the wide layout's compact row,
                // tappable over 44.
                .minimumHitTarget()
                .foregroundStyle(mode == target ? .primary : .secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(target.accessibilityLabel)
        .accessibilityAddTraits(mode == target ? .isSelected : [])
    }
}

private struct PlaybackProgressControls: View {
    let songID: String
    let timeline: PlaybackTimeline
    let fallbackDuration: TimeInterval
    let isPlaybackActive: Bool
    @Binding var scrubElapsed: TimeInterval
    @Binding var isScrubbing: Bool
    let seek: (TimeInterval) -> Void
    /// The song the scrub under way began on.
    @State private var scrubbedSongID: String?

    private var duration: TimeInterval {
        effectivePlaybackDuration(
            timeline: timeline,
            fallbackDuration: fallbackDuration,
            isPlaybackActive: isPlaybackActive
        )
    }

    private var elapsed: TimeInterval {
        displayedPlaybackElapsed(
            timeline: timeline,
            fallbackDuration: fallbackDuration,
            isPlaybackActive: isPlaybackActive,
            isScrubbing: isScrubbing,
            scrubElapsed: scrubElapsed
        )
    }

    private func beginScrubbing() {
        guard !isScrubbing else { return }
        isScrubbing = true
        scrubbedSongID = songID
    }

    var body: some View {
        let sliderUpperBound = max(duration, 1)

        VStack(spacing: 4) {
            Slider(value: Binding(
                get: { elapsed },
                set: { value in
                    beginScrubbing()
                    scrubElapsed = value
                }
            ), in: 0...sliderUpperBound) { editing in
                if editing {
                    if !isScrubbing {
                        scrubElapsed = elapsed
                    }
                    beginScrubbing()
                } else {
                    let targetElapsed = min(max(scrubElapsed, 0), duration)
                    isScrubbing = false
                    // The song ended under the finger: the position picked wasn't meant for the
                    // one playing now.
                    guard scrubbedSongID == songID else { return }
                    seek(targetElapsed)
                }
            }
            .tint(.primary)
            .allowsHitTesting(isPlaybackActive && duration > 0)
            .accessibilityLabel("播放进度")
            .accessibilityValue("\(elapsed.playbackClockText) / \(duration.playbackClockText)")

            HStack {
                Text(elapsed.playbackClockText)
                    .monospacedDigit()
                Spacer()
                Text("-\((duration - elapsed).playbackClockText)")
                    .monospacedDigit()
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            // The slider already announces the position.
            .accessibilityHidden(true)
        }
    }
}

@MainActor
private func displayedPlaybackElapsed(
    timeline: PlaybackTimeline,
    fallbackDuration: TimeInterval,
    isPlaybackActive: Bool,
    isScrubbing: Bool,
    scrubElapsed: TimeInterval
) -> TimeInterval {
    guard isPlaybackActive else { return 0 }
    let duration = effectivePlaybackDuration(
        timeline: timeline,
        fallbackDuration: fallbackDuration,
        isPlaybackActive: isPlaybackActive
    )
    let upperBound = duration > 0 ? duration : max(timeline.elapsed, 0)
    if isScrubbing {
        return min(max(scrubElapsed, 0), upperBound)
    }
    if let seekTarget = timeline.seekTarget, duration > 0 {
        return min(max(seekTarget, 0), duration)
    }
    return min(max(timeline.elapsed, 0), upperBound)
}

private enum PlayerVolumeMetrics {
    static let height: CGFloat = 32
}

/// The fixed rows under the portrait player's progress bar.
private enum PlayerLowerControlsMetrics {
    static let transportHeight: CGFloat = 62

    static func bottomBarHeight(compactHeight: Bool) -> CGFloat {
        compactHeight ? 56 : 62
    }

    /// The least room the rows are left: all three, with the gaps between them closed. The
    /// cover above gives way before they do.
    static func minimumHeight(compactHeight: Bool) -> CGFloat {
        transportHeight + PlayerVolumeMetrics.height + bottomBarHeight(compactHeight: compactHeight)
    }
}

private struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> VolumeSliderContainer {
        VolumeSliderContainer()
    }

    func updateUIView(_ view: VolumeSliderContainer, context: Context) {
        view.refreshIfNeeded()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: VolumeSliderContainer, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.bounds.width, height: PlayerVolumeMetrics.height)
    }
}

final class VolumeSliderContainer: UIView {
    private let visibleSlider = UISlider(frame: .zero)
    private let hiddenVolumeView = MPVolumeView(frame: .zero)
    private var systemSlider: UISlider?
    private var volumeObservation: NSKeyValueObservation?
    private var isPushingVolumeToSystem = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    deinit {
        volumeObservation?.invalidate()
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: PlayerVolumeMetrics.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        visibleSlider.frame = bounds
        hiddenVolumeView.frame = CGRect(x: -1000, y: -1000, width: 1, height: 1)
        refreshSystemSlider()
    }

    func refreshIfNeeded() {
        refreshSystemSlider()
    }

    private func configure() {
        clipsToBounds = false

        hiddenVolumeView.showsVolumeSlider = true
        hiddenVolumeView.alpha = 0.01
        hiddenVolumeView.isUserInteractionEnabled = false
        hiddenVolumeView.clipsToBounds = false
        hiddenVolumeView.setContentHuggingPriority(.required, for: .vertical)
        hiddenVolumeView.setContentCompressionResistancePriority(.required, for: .vertical)

        visibleSlider.minimumValue = 0
        visibleSlider.maximumValue = 1
        visibleSlider.value = AVAudioSession.sharedInstance().outputVolume
        visibleSlider.minimumTrackTintColor = .label
        visibleSlider.accessibilityLabel = "音量"
        visibleSlider.clipsToBounds = false
        visibleSlider.layer.masksToBounds = false
        visibleSlider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        visibleSlider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        visibleSlider.addTarget(self, action: #selector(volumeChanged(_:)), for: .valueChanged)

        addSubview(hiddenVolumeView)
        addSubview(visibleSlider)

        volumeObservation = AVAudioSession.sharedInstance().observe(
            \.outputVolume,
            options: [.initial, .new]
        ) { [weak self] session, _ in
            DispatchQueue.main.async {
                self?.syncVisibleVolume(session.outputVolume)
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.refreshSystemSlider()
            self?.syncVisibleVolume(AVAudioSession.sharedInstance().outputVolume)
        }
    }

    private func refreshSystemSlider() {
        guard let slider = hiddenVolumeView.subviews.compactMap({ $0 as? UISlider }).first else {
            return
        }
        systemSlider = slider
        slider.isHidden = true
        slider.isUserInteractionEnabled = false
    }

    private func syncVisibleVolume(_ value: Float) {
        guard !visibleSlider.isTracking, !isPushingVolumeToSystem else { return }
        visibleSlider.value = value
    }

    @objc
    private func volumeChanged(_ sender: UISlider) {
        refreshSystemSlider()
        guard let slider = systemSlider else { return }
        isPushingVolumeToSystem = true
        slider.setValue(sender.value, animated: false)
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpInside)
        isPushingVolumeToSystem = false
    }
}

struct QueuePlayerView: View {
    @Environment(AppStore.self) private var store
    @Environment(PlayerController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editMode: EditMode = .inactive
    // Haptic triggers, bumped only by the user's own reorder and 清空待播放.
    @State private var moveFeedbackTrigger = 0
    @State private var clearFeedbackTrigger = 0

    /// For rows that leave through a button, so they go the way a swipe-delete or a reorder
    /// moves them instead of the list jumping.
    private var queueAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.18) : .snappy
    }

    var body: some View {
        let upcoming = player.upcomingQueueSnapshot

        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Text("接下来播放")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                PlaybackModeButton(width: 32, height: 30)

                Button {
                    withAnimation(queueAnimation) {
                        player.clearUpcomingQueue()
                    }
                    clearFeedbackTrigger += 1
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 32, height: 30)
                        .foregroundStyle(upcoming.isEmpty ? Color.secondary.opacity(0.35) : Color.secondary)
                        // 32 × 30 in the header, tappable over 44.
                        .minimumHitTarget()
                }
                .buttonStyle(.plain)
                .disabled(upcoming.isEmpty)
                .accessibilityLabel("清空待播放")

                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        editMode = editMode.isEditing ? .inactive : .active
                    }
                } label: {
                    Image(systemName: editMode.isEditing ? "checkmark" : "arrow.up.arrow.down")
                        .frame(width: 32, height: 30)
                        .foregroundStyle(.primary)
                        .minimumHitTarget()
                }
                .buttonStyle(.plain)
                .disabled(upcoming.isEmpty)
                .accessibilityLabel(editMode.isEditing ? "完成" : "调整顺序")
            }

            // Stacked, so the list and the empty state cross-fade in one place rather than
            // sharing the column for the length of the fade.
            ZStack {
                if upcoming.isEmpty {
                    ContentUnavailableView("没有待播放歌曲", systemImage: "music.note.list")
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                } else {
                    queueList(upcoming)
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .scrollIndicators(.hidden)
                        .environment(\.editMode, $editMode)
                        .transition(.opacity)
                }
            }
            // However the last row goes (清空, a swipe, playing it), the swap fades.
            .animation(queueAnimation, value: upcoming.isEmpty)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: upcoming.isEmpty) { _, isEmpty in
            if isEmpty {
                editMode = .inactive
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: moveFeedbackTrigger)
        .sensoryFeedback(.warning, trigger: clearFeedbackTrigger)
    }

    private func queueList(_ upcoming: ArraySlice<PlaybackQueueEntry>) -> some View {
        List {
            ForEach(upcoming) { entry in
                queueRow(entry)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
            }
            .onMove { source, destination in
                guard let from = source.first else { return }
                player.moveUpcomingQueueItem(from: from, to: destination > from ? destination - 1 : destination)
                moveFeedbackTrigger += 1
            }
            .onDelete(perform: removeRows)
        }
    }

    private func removeRows(_ offsets: IndexSet) {
        for index in offsets.sorted(by: >) {
            player.removeUpcomingQueueItem(at: index)
        }
    }

    private func queueRow(_ entry: PlaybackQueueEntry) -> some View {
        let song = entry.song
        let artworkSize = QueueRowLayout.artworkSize
        return Button {
            // The rows up to this one leave the list as it starts; let them go as a swipe-delete does.
            withAnimation(queueAnimation) {
                player.playQueued(entryID: entry.id)
            }
        } label: {
            HStack(spacing: 10) {
                ArtworkView(url: store.imageURL(for: song, size: ArtworkPixelSize.thumbnail), cornerRadius: CornerRadius.artwork(artworkSize))
                    .frame(width: artworkSize, height: artworkSize)

                VStack(alignment: .leading, spacing: 2) {
                    Text(song.name)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(song.artistLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, QueueRowLayout.verticalPadding)
            // Each row is a rounded card of its own, so the row lifted for a drag is that card,
            // rounded, instead of a square on the drag's black backing.
            .background(Color.white.opacity(0.08), in: QueueRowLayout.shape)
            .contentShape(QueueRowLayout.shape)
            .contentShape(.dragPreview, QueueRowLayout.shape)
        }
        .buttonStyle(.plain)
        .disabled(editMode.isEditing)
        .accessibilityElement(children: .combine)
    }
}

private enum QueueRowLayout {
    static let artworkSize: CGFloat = 38
    static let verticalPadding: CGFloat = 7
    /// Rounded like a cover as tall as the row.
    static let shape = RoundedRectangle(
        cornerRadius: CornerRadius.artwork(artworkSize + verticalPadding * 2),
        style: .continuous
    )
}

private struct PlaybackModeButton: View {
    @Environment(PlayerController.self) private var player
    // Counts this button's taps: the queue header and the transport row can show the button at
    // the same time, and a trigger on the mode itself would fire from both.
    @State private var feedbackTrigger = 0
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        let isShuffleEnabled = player.isShuffleEnabled
        let repeatMode = player.repeatMode
        let isShuffling = isShuffleEnabled && repeatMode == .none
        let icon = isShuffling ? "shuffle" : repeatMode.iconName
        let modeLabel = isShuffling ? "随机播放" : repeatMode.accessibilityValue

        return Button {
            player.cyclePlaybackMode()
            feedbackTrigger += 1
        } label: {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                // Every mode has its own icon, so the brightening or dimming rides the same quick
                // animation as the icon swap. The default replace felt slow for a tap that cycles.
                .foregroundStyle(isShuffleEnabled || repeatMode != .none ? .primary : .secondary)
                .contentTransition(.symbolEffect(.replace, options: .speed(2)))
                .animation(.snappy(duration: 0.18), value: icon)
                .frame(width: width, height: height)
                .contentShape(Rectangle())
                // Laid out at `width` × `height`, tappable over at least 44.
                .minimumHitTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("播放模式")
        .accessibilityValue(modeLabel)
        .accessibilityHint("切换到下一个播放模式")
        .sensoryFeedback(.selection, trigger: feedbackTrigger)
    }
}

private enum PlayerMode {
    case nowPlaying
    case lyrics
    case queue

    var accessibilityLabel: String {
        switch self {
        case .nowPlaying:
            return "正在播放"
        case .lyrics:
            return "歌词"
        case .queue:
            return "播放队列"
        }
    }
}

private extension RepeatMode {
    var accessibilityValue: String {
        switch self {
        case .none:
            return "顺序播放"
        case .all:
            return "列表循环"
        case .one:
            return "单曲循环"
        }
    }
}

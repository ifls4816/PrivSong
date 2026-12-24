import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

/// The NetEase tab: a header in the theme red with the account's avatar and a greeting, 每日推荐
/// and 私人雷达 as two cards side by side, then the first songs of 我喜欢的.
struct NeteaseHomeView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Binding private var path: [HomeRoute]
    @State private var isShowingAccount = false

    init(path: Binding<[HomeRoute]> = .constant([])) {
        _path = path
    }

    var body: some View {
        let netease = store.netease

        NavigationStack(path: $path) {
            ScrollView {
                if netease.isSignedIn {
                    VStack(alignment: .leading, spacing: 20) {
                        NeteaseGreetingHeader(profile: netease.profile) {
                            isShowingAccount = true
                        }

                        NeteaseFeatureCards(
                            daily: netease.state(for: .daily),
                            radar: netease.state(for: .radar),
                            reload: reload
                        )

                        likesSection(netease.state(for: .likes))
                            .padding(.top, 6)
                            // The loaded list fades in over its skeleton instead of replacing it at once.
                            .animation(.easeInOut(duration: 0.3), value: netease.state(for: .likes).songs.isEmpty)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                    .padding(.bottom, 16)
                    .background(alignment: .top) {
                        NeteaseHeaderBackdrop()
                    }
                } else {
                    signInPrompt
                        .padding(.horizontal, 18)
                        .padding(.top, 14)
                        .padding(.bottom, 16)
                }
            }
            .headerPageChrome(title: "云音乐", isActive: netease.isSignedIn)
            .scrollContentBackground(.hidden)
            .background(Color.musicPageBackground.ignoresSafeArea())
            .homeRouteDestinations()
            .sheet(isPresented: $isShowingAccount) {
                SheetPage("云音乐") {
                    NeteaseAccountView()
                }
                .environment(store)
            }
            .alert("云音乐登录提示", isPresented: Binding(
                get: { netease.loginNotice != nil },
                set: { if !$0 { netease.loginNotice = nil } }
            )) {
                Button("重新登录") {
                    if netease.isSignedIn { netease.signOut() }
                    path.removeAll()
                    isShowingAccount = true
                }
                Button("稍后", role: .cancel) {}
            } message: {
                Text(netease.loginNotice ?? "")
            }
            .refreshable {
                await netease.refreshAll()
            }
            // Loads run outside the view's lifetime, so opening a list while the others are still
            // loading doesn't cancel them.
            .onAppear(perform: loadLists)
            .onChange(of: netease.isSignedIn) { loadLists() }
            .onChange(of: scenePhase) { _, phase in
                // 每日推荐 and 私人雷达 change overnight while the app sits in the background.
                guard phase == .active else { return }
                loadLists()
            }
        }
    }

    @ViewBuilder
    private func likesSection(_ state: NeteaseStore.SourceState) -> some View {
        if !state.songs.isEmpty {
            let list = store.netease.songList(for: .likes)
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "我喜欢的", route: .neteaseSource(.likes))
                SongRowsCard(
                    songs: list.songs,
                    playbackSongs: list.playableSongs,
                    limit: 10,
                    unavailableSongIds: list.unavailableIds,
                    embySourceSongIds: list.libraryIds
                )
            }
            .transition(.opacity)
        } else if let message = Self.message(for: state, whenEmpty: "还没有红心歌曲。") {
            NeteaseSectionMessage(title: "我喜欢的", message: message) { reload(.likes) }
                .transition(.opacity)
        } else {
            ListSkeletonSection()
                .transition(.opacity)
        }
    }

    private var signInPrompt: some View {
        ContentUnavailableView {
            Label("登录云音乐", systemImage: "music.note.square.stack")
        } description: {
            Text("扫码登录后，这里会显示你的每日推荐、私人雷达和「我喜欢的」。")
        } actions: {
            Button("扫码登录") {
                isShowingAccount = true
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.musicRed)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 90)
    }

    /// What an empty section says in place of its skeleton once nothing is loading, or nil
    /// while it should keep showing the skeleton.
    private static func message(for state: NeteaseStore.SourceState, whenEmpty emptyMessage: String) -> String? {
        guard !state.isLoading else { return nil }
        if let errorMessage = state.errorMessage {
            return errorMessage
        }
        return state.hasLoaded ? emptyMessage : nil
    }

    private func loadLists() {
        let netease = store.netease
        Task { await netease.loadAllIfNeeded() }
    }

    private func reload(_ source: NeteaseSource) {
        let netease = store.netease
        Task { await netease.refresh(source) }
    }
}

/// The colors of the NetEase tab's cards; the header's reds are `ThemeRed.netease` and
/// `ThemeRed.neteaseDeep`.
private enum NeteaseColors {
    /// The 每日推荐 card's red, the app's own, which keeps its contrast in both appearances.
    static let accent = Color.musicRed
    // 私人雷达 in each appearance: a bright teal in light mode, a deep navy in dark mode, with
    // white text on both.
    static let radarTop = adaptive(light: (0.10, 0.52, 0.58), dark: (0.08, 0.13, 0.19))
    static let radarBottom = adaptive(light: (0.06, 0.33, 0.46), dark: (0.13, 0.23, 0.33))
    static let radarAccent = adaptive(light: (0.82, 1.00, 0.95), dark: (0.50, 0.83, 0.78))
    static let radarPlayFill = adaptive(light: (1.00, 1.00, 1.00), dark: (0.50, 0.83, 0.78))
    static let radarPlayGlyph = adaptive(light: (0.06, 0.40, 0.48), dark: (0.08, 0.13, 0.19))

    private static func adaptive(
        light: (Double, Double, Double),
        dark: (Double, Double, Double)
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        })
    }
}

private enum NeteaseCardLayout {
    static let minHeight: CGFloat = 176
}

/// The red wash behind the top of the NetEase tab, fading into the page under the cards. It
/// reaches far up, so pulling the page down shows more of it rather than a gap.
private struct NeteaseHeaderBackdrop: View {
    var body: some View {
        VStack(spacing: 0) {
            ThemeRed.netease
                .frame(height: 600)
            LinearGradient(
                colors: [ThemeRed.netease, ThemeRed.neteaseDeep, ThemeRed.neteaseDeep.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 260)
        }
        .padding(.top, -600)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The account's avatar, a greeting for the time of day and the nickname; opens the account.
private struct NeteaseGreetingHeader: View {
    let profile: NeteaseProfile?
    let openAccount: () -> Void

    var body: some View {
        Button(action: openAccount) {
            HStack(spacing: 12) {
                ArtworkView(
                    url: profile?.avatarURL.map { AuthenticatedURL(url: $0, artworkCacheScope: "netease") },
                    cornerRadius: 26
                )
                .frame(width: 52, height: 52)
                .overlay {
                    Circle()
                        .strokeBorder(.white.opacity(0.7), lineWidth: 2)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.greeting(at: .now))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.9))
                    Text(profile?.nickname ?? "云音乐用户")
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开云音乐账号")
    }

    private static func greeting(at date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<11:
            return "早上好"
        case 11..<13:
            return "中午好"
        case 13..<18:
            return "下午好"
        default:
            return "晚上好"
        }
    }
}

/// 每日推荐 and 私人雷达 side by side, or one above the other at accessibility text sizes.
private struct NeteaseFeatureCards: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let daily: NeteaseStore.SourceState
    let radar: NeteaseStore.SourceState
    let reload: (NeteaseSource) -> Void

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))

        layout {
            NeteaseDailyCard(state: daily) { reload(.daily) }
            NeteaseRadarCard(state: radar) { reload(.radar) }
        }
        // Both cards as tall as the taller one.
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Today's date in large type, how many songs, the first covers and a play button.
private struct NeteaseDailyCard: View {
    @Environment(AppStore.self) private var store
    let state: NeteaseStore.SourceState
    let reload: () -> Void

    var body: some View {
        // Stacked, so the card fades in over its placeholder in the same place.
        ZStack {
            if state.songs.isEmpty {
                NeteaseCardPlaceholder(title: "每日推荐", kind: .daily, state: state, emptyMessage: "这次没有返回每日推荐。", reload: reload)
                    .transition(.opacity)
            } else {
                PlayableLinkCard(route: .neteaseSource(.daily)) {
                    content
                } playButton: {
                    Button(action: play) {
                        // The 34 pt circle, tappable over 44 pt.
                        playCircle
                            .minimumHitTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("播放每日推荐")
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: state.songs.isEmpty)
    }

    private var content: some View {
        let now = Date.now
        let day = String(format: "%02d", Calendar.current.component(.day, from: now))

        return VStack(alignment: .leading, spacing: 0) {
            Text("每日推荐")
                .font(.footnote.weight(.bold))
                .foregroundStyle(NeteaseColors.accent)
            Spacer(minLength: 10)
            Text(day)
                .font(.system(size: 52, weight: .heavy))
                .foregroundStyle(NeteaseColors.accent)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("\(now.formatted(.dateTime.month(.wide))) · \(state.songs.count) 首")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 10)
            HStack(spacing: 4) {
                coverStrip
                Spacer(minLength: 0)
                playCircle
                    .overlaidButtonPlaceholder()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .frame(minHeight: NeteaseCardLayout.minHeight)
        .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
        .shadow(color: ThemeRed.neteaseDeep.opacity(0.15), radius: 12, y: 8)
        .contentShape(RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var coverStrip: some View {
        let edge: CGFloat = 28
        let radius = CornerRadius.artwork(edge)

        return HStack(spacing: -8) {
            ForEach(state.songs.prefix(3)) { song in
                ArtworkView(url: store.imageURL(for: song, size: ArtworkPixelSize.thumbnail), cornerRadius: radius)
                    .frame(width: edge, height: edge)
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(Color.musicCardBackground, lineWidth: 2)
                    }
            }
        }
    }

    private var playCircle: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(NeteaseColors.accent, in: Circle())
            .contentShape(Circle())
    }

    /// Plays the list from its first song, in order, whatever shuffle or repeat was on: a card's
    /// play button means "play this". `shuffle: false` also sets the player to 顺序播放.
    private func play() {
        let songs = store.netease.songList(for: .daily).playableSongs
        guard let first = songs.first else { return }
        store.play(song: first, in: songs, shuffle: false)
    }
}

/// 私人雷达 on navy, with radar rings in the corner and a play button.
private struct NeteaseRadarCard: View {
    @Environment(AppStore.self) private var store
    let state: NeteaseStore.SourceState
    let reload: () -> Void

    var body: some View {
        // Stacked, so the card fades in over its placeholder in the same place.
        ZStack {
            if state.songs.isEmpty {
                NeteaseCardPlaceholder(title: "私人雷达", kind: .radar, state: state, emptyMessage: "这次没有返回私人雷达。", reload: reload)
                    .transition(.opacity)
            } else {
                PlayableLinkCard(route: .neteaseSource(.radar)) {
                    content
                } playButton: {
                    Button(action: play) {
                        // The 34 pt circle, tappable over 44 pt.
                        playCircle
                            .minimumHitTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("播放私人雷达")
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: state.songs.isEmpty)
    }

    private var content: some View {
        let shape = RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)

        return VStack(alignment: .leading, spacing: 0) {
            Text("私人雷达")
                .font(.footnote.weight(.bold))
                .foregroundStyle(NeteaseColors.radarAccent)
            Spacer(minLength: 10)
            Text("为你探测")
                .font(.title3.bold())
                .foregroundStyle(.white)
            Text("\(state.songs.count) 首 · 按你的口味推荐")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(2)
            Spacer(minLength: 10)
            HStack {
                Spacer(minLength: 0)
                playCircle
                    .overlaidButtonPlaceholder()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .frame(minHeight: NeteaseCardLayout.minHeight)
        .background(alignment: .topTrailing) {
            rings
                .offset(x: 56, y: -56)
        }
        .background(
            LinearGradient(
                colors: [NeteaseColors.radarTop, NeteaseColors.radarBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(shape)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
    }

    private var rings: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .strokeBorder(.white.opacity(0.16 - Double(index) * 0.04), lineWidth: 1)
                    .frame(width: 110 + CGFloat(index) * 48, height: 110 + CGFloat(index) * 48)
            }
        }
        .accessibilityHidden(true)
    }

    private var playCircle: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(NeteaseColors.radarPlayGlyph)
            .frame(width: 34, height: 34)
            .background(NeteaseColors.radarPlayFill, in: Circle())
            .contentShape(Circle())
    }

    /// Plays the list from its first song, in order, as the 每日推荐 card does.
    private func play() {
        let songs = store.netease.songList(for: .radar).playableSongs
        guard let first = songs.first else { return }
        store.play(song: first, in: songs, shuffle: false)
    }
}

/// A 每日推荐 or 私人雷达 card with no songs yet: a spinner while loading, else why and a way to
/// try again.
private struct NeteaseCardPlaceholder: View {
    enum Kind {
        case daily
        case radar
    }

    let title: String
    let kind: Kind
    let state: NeteaseStore.SourceState
    let emptyMessage: String
    let reload: () -> Void

    private var message: String? {
        guard !state.isLoading else { return nil }
        if let errorMessage = state.errorMessage {
            return errorMessage
        }
        return state.hasLoaded ? emptyMessage : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.footnote.weight(.bold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                Button("重新加载", action: reload)
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(Color.musicRed)
                Spacer(minLength: 0)
            } else {
                skeleton
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .frame(minHeight: NeteaseCardLayout.minHeight)
        .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
        // Only the skeleton shimmers; the message doesn't need the clock running.
        .skeletonShimmer(isActive: message == nil)
    }
}

extension NeteaseCardPlaceholder {
    /// The loaded card's layout in placeholder blocks: the date, count and covers of 每日推荐,
    /// or the title and caption of 私人雷达, with the play button in its corner.
    @ViewBuilder
    fileprivate var skeleton: some View {
        switch kind {
        case .daily:
            SkeletonBlock(cornerRadius: 8)
                .frame(width: 64, height: 44)
            SkeletonBlock(cornerRadius: 4)
                .frame(width: 92, height: 11)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in
                    SkeletonBlock(cornerRadius: CornerRadius.artwork(28))
                        .frame(width: 28, height: 28)
                }
                Spacer(minLength: 0)
                SkeletonBlock(cornerRadius: 17)
                    .frame(width: 34, height: 34)
            }
        case .radar:
            SkeletonBlock(cornerRadius: 6)
                .frame(width: 84, height: 22)
            SkeletonBlock(cornerRadius: 4)
                .frame(width: 110, height: 11)
            Spacer(minLength: 0)
            HStack {
                Spacer(minLength: 0)
                SkeletonBlock(cornerRadius: 17)
                    .frame(width: 34, height: 34)
            }
        }
    }
}

/// A section of the NetEase tab that has no songs to show: why, and a way to try again.
private struct NeteaseSectionMessage: View {
    let title: String
    let message: String
    let reload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 12) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("重新加载", action: reload)
                    .buttonStyle(.bordered)
                    .tint(Color.musicRed)
            }
            .padding(16)
            .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
        }
    }
}

/// The songs of one NetEase entry point.
struct NeteaseSourceView: View {
    @Environment(AppStore.self) private var store
    let source: NeteaseSource
    /// Bumped when 刷新 has loaded the list; a failed refresh shows its message instead.
    @State private var refreshFeedbackTrigger = 0
    /// Rows a page at a time, as on the library's song lists: the list arrives whole (its
    /// endpoint has no paging), but building every row of a long 我喜欢的 at once is slow.
    @State private var pager = ListPager(pageSize: 80)

    var body: some View {
        let netease = store.netease
        let state = netease.state(for: source)

        ScrollView {
            VStack(spacing: 14) {
                if !netease.isSignedIn {
                    ContentUnavailableView(
                        "未登录云音乐",
                        systemImage: "person.crop.circle.badge.questionmark",
                        description: Text("请在「云音乐」页扫码登录。")
                    )
                    .padding(.top, 90)
                } else if state.songs.isEmpty {
                    emptyContent(state)
                } else {
                    if let errorMessage = state.errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    let list = netease.songList(for: source)
                    let playableSongs = list.playableSongs
                    SongListPlaybackControls(songs: playableSongs)
                    SongRowsCard(
                        songs: pager.visibleItems(of: list.songs),
                        playbackSongs: playableSongs,
                        unavailableSongIds: list.unavailableIds,
                        embySourceSongIds: list.libraryIds
                    ) { index in
                        pager.rowAppeared(at: index, of: list.songs.count)
                    }

                    if pager.visibleCount < list.songs.count {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.vertical, 10)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 16)
        }
        .scrollContentBackground(.hidden)
        .background(Color.musicPageBackground.ignoresSafeArea())
        .navigationTitle(source.title)
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task {
                        await netease.refresh(source)
                        if netease.state(for: source).errorMessage == nil {
                            refreshFeedbackTrigger += 1
                        }
                    }
                } label: {
                    if state.isLoading {
                        ProgressView()
                    } else {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(state.isLoading || !netease.isSignedIn)
            }
        }
        .sensoryFeedback(.success, trigger: refreshFeedbackTrigger)
        .refreshable {
            await netease.refresh(source)
        }
        .task {
            await netease.loadIfNeeded(source)
        }
    }

    @ViewBuilder
    private func emptyContent(_ state: NeteaseStore.SourceState) -> some View {
        if state.isLoading || (!state.hasLoaded && state.errorMessage == nil) {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.top, 120)
        } else if let errorMessage = state.errorMessage {
            ContentUnavailableView {
                Label("加载失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") {
                    Task { await store.netease.refresh(source) }
                }
            }
            .padding(.top, 90)
        } else {
            ContentUnavailableView("暂无歌曲", systemImage: "music.note", description: Text(emptyHint))
                .padding(.top, 90)
        }
    }

    private var emptyHint: String {
        switch source {
        case .likes:
            return "还没有红心歌曲。"
        case .daily, .radar:
            return "云音乐这次没有返回歌曲。"
        }
    }
}

/// The NetEase account: QR login, or the signed-in account and sign-out. Shown in a sheet from
/// the 云音乐 page, or pushed from 设置, which each give it its title.
struct NeteaseAccountView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var qrCode: NeteaseStore.LoginQRCode?
    @State private var qrImage: UIImage?
    @State private var loginStatus: NeteaseStore.LoginStatus?
    @State private var errorMessage: String?
    /// A check failed on the network; polling continues with the same QR code.
    @State private var connectionNote: String?
    @State private var appLinkNote: String?
    @State private var isCheckingLogin = false
    @State private var loginAttempt = UUID()
    @State private var isConfirmingSignOut = false

    var body: some View {
        let netease = store.netease

        Form {
            if netease.isSignedIn {
                signedInSections(netease)
            } else {
                loginSections
            }
        }
        .formStyle(.grouped)
        .task(id: loginAttempt) {
            guard !store.netease.isSignedIn else { return }
            await runLogin()
        }
        .onChange(of: scenePhase) { _, phase in
            // Back from scanning in the NetEase app: check right away instead of waiting for the
            // next poll, which may also have been cut off while this app was suspended.
            guard phase == .active,
                  let qrCode,
                  !store.netease.isSignedIn,
                  loginStatus != .expired,
                  errorMessage == nil else { return }
            Task { _ = try? await checkLogin(qrCode) }
        }
        .onChange(of: store.netease.isSignedIn) { _, isSignedIn in
            if isSignedIn {
                // Closes the sheet, or goes back to 设置, which now shows the account.
                dismiss()
            } else {
                // Signed out here, or NetEase expired the login while the page was open: either
                // way the login section needs a fresh QR code.
                loginAttempt = UUID()
            }
        }
        .confirmationDialog("退出云音乐账号？", isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) {
                store.netease.signOut()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除本机保存的云音乐登录信息。")
        }
    }

    @ViewBuilder
    private func signedInSections(_ netease: NeteaseStore) -> some View {
        Section {
            HStack(spacing: 14) {
                ArtworkView(
                    url: netease.profile?.avatarURL.map { AuthenticatedURL(url: $0, artworkCacheScope: "netease") },
                    cornerRadius: 26
                )
                .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 3) {
                    Text(netease.profile?.nickname ?? "云音乐用户")
                        .font(.headline)
                    if let userId = netease.profile?.userId {
                        Text("用户 ID \(String(userId))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .task {
            if netease.profile == nil {
                await netease.loadProfile()
            }
        }

        Section {
            Toggle("VIP 歌曲用 Emby 音源", isOn: Bindable(netease).playsVIPLikesFromEmby)
                .tint(Color.musicRed)
        } footer: {
            Text("「我喜欢的」里的 VIP 歌曲改为播放 Emby 资料库中歌名和歌手相同的歌曲，并标上「EMBY」；资料库里没有的会置灰，不能播放。非 VIP 歌曲不受影响。")
        }

        Section {
            Button(role: .destructive) {
                isConfirmingSignOut = true
            } label: {
                Text("退出登录")
            }
        }
    }

    @ViewBuilder
    private var loginSections: some View {
        Section {
            VStack(spacing: 14) {
                qrCodeView
                Text(statusText)
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                if let connectionNote, errorMessage == nil {
                    Text(connectionNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 8)

            if let qrCode, loginStatus != .expired {
                Button {
                    Task { await openInNeteaseApp(qrCode.url) }
                } label: {
                    Label("在本机云音乐中打开", systemImage: "arrow.up.forward.app")
                }
                if let appLinkNote {
                    Text(appLinkNote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let qrImage {
                ShareLink(
                    item: Image(uiImage: qrImage),
                    preview: SharePreview("云音乐登录二维码", image: Image(uiImage: qrImage))
                ) {
                    Label("分享或保存二维码", systemImage: "square.and.arrow.up")
                }
            }

            if loginStatus == .expired || errorMessage != nil {
                Button {
                    loginAttempt = UUID()
                } label: {
                    Label("刷新二维码", systemImage: "arrow.clockwise")
                }
            }
        } header: {
            Text("扫码登录")
        } footer: {
            Text("本机登录：先试「在本机云音乐中打开」；打不开就把二维码保存到相册，在云音乐的「扫一扫」里从相册选取，确认登录后回到这里。也可以用另一台设备上的云音乐直接扫码。")
        }
    }

    private var qrCodeView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)
                .fill(Color.white)
            if let qrImage {
                Image(uiImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(14)
                    .opacity(loginStatus == .expired ? 0.2 : 1)
                    .accessibilityLabel("云音乐登录二维码")
            } else if errorMessage == nil {
                ProgressView()
                    .tint(.gray)
            } else {
                Image(systemName: "qrcode")
                    .font(.system(size: 48))
                    .foregroundStyle(.gray)
            }
        }
        .frame(width: 220, height: 220)
        .frame(maxWidth: .infinity)
    }

    private var statusText: String {
        if let errorMessage {
            return errorMessage
        }
        switch loginStatus {
        case .waitingForScan, nil:
            return qrCode == nil ? "正在生成二维码" : "等待扫码"
        case .waitingForConfirmation(let nickname):
            if let nickname, !nickname.isEmpty {
                return "\(nickname) 已扫码，请在云音乐中确认登录"
            }
            return "已扫码，请在云音乐中确认登录"
        case .expired:
            return "二维码已过期，请刷新"
        case .signedIn:
            return "登录成功"
        }
    }

    /// Shows a fresh QR code and polls it until it's confirmed, expires, or the page closes.
    private func runLogin() async {
        qrCode = nil
        qrImage = nil
        loginStatus = nil
        errorMessage = nil
        connectionNote = nil
        appLinkNote = nil
        do {
            let code = try await store.netease.createLoginQRCode()
            qrCode = code
            qrImage = Self.qrImage(for: code.url)
            loginStatus = .waitingForScan
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(2))
                if try await checkLogin(code) {
                    return
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = NeteaseStore.message(for: error)
        }
    }

    /// One status check. Returns true once polling can stop (signed in or expired).
    ///
    /// Network errors don't end the login: iOS suspends this app while the user scans in the
    /// NetEase app, which cuts off the request in flight, and the QR code stays valid meanwhile.
    private func checkLogin(_ code: NeteaseStore.LoginQRCode) async throws -> Bool {
        // The check made on returning to the app may already have signed in.
        guard !store.netease.isSignedIn else { return true }
        guard !isCheckingLogin else { return false }
        isCheckingLogin = true
        defer { isCheckingLogin = false }
        do {
            let status = try await store.netease.checkLoginQRCode(code)
            guard code == qrCode else { return true }
            connectionNote = nil
            loginStatus = status
            return status == .expired || status == .signedIn
        } catch let error as URLError {
            guard code == qrCode, error.code != .cancelled else { return false }
            connectionNote = "网络连接中断，正在重试…"
            return false
        }
    }

    /// Tries the login link as a universal link, which only the NetEase app can take; it never
    /// falls back to a browser.
    private func openInNeteaseApp(_ url: URL) async {
        appLinkNote = nil
        let opened = await UIApplication.shared.open(url, options: [.universalLinksOnly: true])
        if !opened {
            appLinkNote = "本机的云音乐没有打开这个链接。请用「分享或保存二维码」存到相册，再在云音乐的「扫一扫」中从相册选取。"
        }
    }

    private static func qrImage(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

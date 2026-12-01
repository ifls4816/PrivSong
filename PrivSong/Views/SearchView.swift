import SwiftUI
import UIKit

struct SearchView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Cleared when a search is chosen on the page, so the keyboard steps aside for its results.
    /// Only the keyboard goes: the search stays open with its text and scope.
    @FocusState private var isSearchFocused: Bool
    @State private var searchText = ""
    @State private var scope: SearchResultScope = .all
    /// Library artists, albums and completions for the term, matched again on every keystroke.
    @State private var matches = LocalSearchMatches()
    /// The search `matches` were made for: its term against that library.
    @State private var matchedRequest: SongSearchRequest?
    /// Matches the library for a term chosen from 最近搜索 before the term goes in.
    @State private var recentSearchTask: Task<Void, Never>?
    /// The song search last started; `store.searchResults` belong to it.
    @State private var startedSongSearch: SongSearchRequest?
    /// The term last searched with Return or from 最近搜索. Its suggestions stay hidden so they
    /// don't cover the results that were asked for.
    @State private var submittedTerm: String?
    /// The song rows' delete dialog and menu haptics, held once for the song results.
    @State private var songRowActions = SongRowActions()
    /// The browse list opened from the start page. Its own state rather than the tab's path:
    /// see `RouteLink` for why the search tab's pushes stay off the path.
    @State private var openedSongList: LibrarySongList?
    @Binding private var path: [HomeRoute]

    init(path: Binding<[HomeRoute]> = .constant([])) {
        _path = path
    }

    private var term: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var songSearchRequest: SongSearchRequest {
        SongSearchRequest(term: term, accountId: store.session?.account.id, libraryVersion: store.libraryVersion)
    }

    var body: some View {
        let liveSearch = LiveSearch(request: songSearchRequest, isSubmitted: term == submittedTerm)

        NavigationStack(path: $path) {
            ZStack {
                Color.musicPageBackground
                    .ignoresSafeArea()

                // In a ZStack, so the outgoing page fades over the incoming one instead of
                // stacking beside it while both are shown.
                if term.isEmpty {
                    startPage
                        .transition(pageTransition)
                } else {
                    resultsPage
                        .transition(pageTransition)
                }
            }
            .animation(motion, value: term.isEmpty)
            .mainPageToolbar("搜索")
            .homeRouteDestinations()
            .navigationDestination(item: $openedSongList) { list in
                HomeRouteDestination(route: .songList(list))
            }
            .searchable(text: $searchText, placement: .automatic, prompt: "歌曲、专辑、艺人")
            .searchFocused($isSearchFocused)
            .searchSuggestions {
                ForEach(visibleSuggestions) { completion in
                    TermCompletionRow(completion: completion)
                        .searchCompletion(completion.text)
                }
            }
            // Only the scope bar changes the scope, so this ticks for the user's own choice.
            .sensoryFeedback(.selection, trigger: scope)
            .submitLabel(.search)
            .onSubmit(of: .search) {
                submit(term)
            }
            .task(id: liveSearch) {
                await updateLiveResults(for: liveSearch.request)
            }
        }
        // Reaches every page pushed here, so their links push as views too.
        .environment(\.pushesRoutesOffPath, true)
    }

    /// Hidden for the term just searched. Completions of the previous term that no longer
    /// continue this one are left out until its own arrive.
    private var visibleSuggestions: [TermCompletion] {
        let term = self.term
        guard !term.isEmpty, term != submittedTerm else { return [] }
        return matches.completions.filter { MatchRank.of($0.text, for: term) == 2 }
    }

    /// The start page and the results changing places, and results arriving: quick, without
    /// bounce. With Reduce Motion, a short fade between the pages only.
    private var motion: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.3)
    }

    /// The incoming page rises a little as it fades in. Only fades with Reduce Motion.
    private var pageTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 12)), removal: .opacity)
    }

    // MARK: Empty field

    @ViewBuilder
    private var startPage: some View {
        let categories = BrowseCategory.allCases.filter { !$0.songs(in: store).isEmpty }

        if store.recentSearches.isEmpty && categories.isEmpty {
            ContentUnavailableView(
                "搜索音乐",
                systemImage: "magnifyingglass",
                description: Text("输入歌曲、专辑或艺人名称")
            )
        } else {
            List {
                if !store.recentSearches.isEmpty {
                    Section {
                        ForEach(store.recentSearches, id: \.self) { recent in
                            recentSearchRow(recent)
                        }
                    } header: {
                        recentSearchesHeader
                    }
                }

                if !categories.isEmpty {
                    Section("浏览") {
                        browseGrid(categories)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .headerProminence(.increased)
            .scrollContentBackground(.hidden)
            .contentMargins(.horizontal, SearchLayout.horizontalMargin, for: .scrollContent)
        }
    }

    private var recentSearchesHeader: some View {
        HStack {
            Text("最近搜索")
            Spacer()
            Button("清除") {
                withAnimation {
                    store.clearRecentSearches()
                }
            }
            .buttonStyle(.plain)
            .font(.body)
            .foregroundStyle(Color.musicRed)
            .accessibilityLabel("清除最近搜索")
        }
        .textCase(nil)
    }

    private func recentSearchRow(_ recent: String) -> some View {
        Button {
            searchAgain(recent)
        } label: {
            Label {
                Text(recent)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            } icon: {
                Image(systemName: "clock")
                    .foregroundStyle(.secondary)
            }
        }
        .swipeActions(edge: .trailing) {
            Button("删除", systemImage: "trash", role: .destructive) {
                store.removeRecentSearch(recent)
            }
        }
    }

    /// Plain buttons rather than navigation links: links sharing one list row would all fire
    /// when any of them is tapped. Each opens its list through `openedSongList`.
    private func browseGrid(_ categories: [BrowseCategory]) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(categories) { category in
                Button {
                    // The keyboard would cover the list it opens.
                    dismissKeyboard()
                    openedSongList = category.songList
                } label: {
                    BrowseCategoryCard(category: category, songCount: category.songs(in: store).count)
                }
                .buttonStyle(.plain)
            }
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // MARK: Results

    private var resultsPage: some View {
        let isSongSearchPending = startedSongSearch != songSearchRequest || store.isSearching
        let artists = scope.includesArtists ? matches.artists : []
        let albums = scope.includesAlbums ? matches.albums : []
        let songs = scope.includesSongs ? store.searchResults : []
        let hasResults = !artists.isEmpty || !albums.isEmpty || !songs.isEmpty
        // Artists and albums are known as soon as the term is typed; songs wait on the server.
        let isSettled = !scope.includesSongs || !isSongSearchPending
        let songError = scope.includesSongs && !isSongSearchPending ? store.searchErrorMessage : nil
        let isLimited = scope == .all
        let best = isLimited ? bestMatch(artists: artists, albums: albums, songs: songs) : nil
        let sections = ResultSections(
            bestMatchID: best?.id,
            showsArtists: !artists.isEmpty,
            showsAlbums: !albums.isEmpty,
            songIDs: songs.map(\.id),
            isSongSearchPending: isSongSearchPending
        )

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if let best {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "最佳匹配")
                        // A new match fades in over the old one; in a ZStack, so the two don't
                        // stack while both are shown.
                        ZStack {
                            BestMatchCard(match: best, songs: songs)
                                .id(best.id)
                                .transition(.opacity)
                        }
                    }
                }

                if !artists.isEmpty {
                    artistSection(artists, isLimited: isLimited)
                }

                if !albums.isEmpty {
                    albumSection(albums, isLimited: isLimited)
                }

                if !songs.isEmpty || (scope.includesSongs && isSongSearchPending) {
                    songSection(songs, isLimited: isLimited, isSearching: isSongSearchPending)
                }

                if let songError {
                    searchFailure(songError, hasOtherResults: hasResults)
                } else if isSettled && !hasResults {
                    ContentUnavailableView.search(text: term)
                        .padding(.top, 70)
                }
            }
            .padding(.horizontal, SearchLayout.horizontalMargin)
            .padding(.top, 14)
            .padding(.bottom, 16)
            // Not with Reduce Motion: a section arriving slides the ones below it.
            .animation(reduceMotion ? nil : motion, value: sections)
        }
        .safeAreaBar(edge: .top) {
            scopeBar
        }
    }

    /// 全部, 歌曲, 专辑 and 艺人, over every term's results. The page's own rather than
    /// `searchScopes`: the system's scope bar only comes up as a term is typed, so a term from
    /// 最近搜索 or a suggestion got its results without it.
    private var scopeBar: some View {
        Picker("搜索范围", selection: $scope) {
            ForEach(SearchResultScope.allCases) { scope in
                Text(scope.title)
                    .tag(scope)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, SearchLayout.horizontalMargin)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private func artistSection(_ artists: [MusicArtist], isLimited: Bool) -> some View {
        let shown = isLimited ? Array(artists.prefix(SearchLayout.artistLimit)) : artists

        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "艺人",
                route: shown.count < artists.count ? HomeRoute.searchResults(.artists(artists.map(\.id))) : nil
            )
            ResultCard {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, artist in
                    ArtistResultLink(artist: artist)

                    if index < shown.count - 1 {
                        Divider()
                            .padding(.leading, SearchLayout.rowArtworkEdge + 12)
                    }
                }
            }
        }
    }

    private func albumSection(_ albums: [MusicAlbum], isLimited: Bool) -> some View {
        let shown = isLimited ? Array(albums.prefix(SearchLayout.albumLimit)) : albums

        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "专辑",
                route: shown.count < albums.count ? HomeRoute.searchResults(.albums(albums.map(\.id))) : nil
            )
            ResultCard {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, album in
                    AlbumResultLink(album: album)

                    if index < shown.count - 1 {
                        Divider()
                            .padding(.leading, SearchLayout.rowArtworkEdge + 12)
                    }
                }
            }
        }
    }

    /// Shown with only its title while the first results for a term load, so 搜索中 has a place.
    private func songSection(_ songs: [EmbyAudioItem], isLimited: Bool, isSearching: Bool) -> some View {
        let shown = isLimited ? Array(songs.prefix(SearchLayout.songLimit)) : songs

        return VStack(alignment: .leading, spacing: 12) {
            SectionHeader(
                title: "歌曲",
                route: shown.count < songs.count ? HomeRoute.searchResults(.songs) : nil,
                isSearching: isSearching
            )

            if !shown.isEmpty {
                // Song rows carry their own side inset, as in `SongRowsCard`.
                ResultCard(insetsRows: false) {
                    ForEach(SongListEntry.entries(for: shown)) { entry in
                        SongRow(
                            song: entry.song,
                            imageURL: store.imageURL(for: entry.song, size: ArtworkPixelSize.thumbnail),
                            songs: songs,
                            actions: songRowActions
                        )

                        if entry.index < shown.count - 1 {
                            SongRowDivider()
                        }
                    }
                }
                .songRowActions(songRowActions)
            }
        }
    }

    /// The result whose name is closest to the term (see `MatchRank`). Ties go to the artist,
    /// then the album: they come from the library at once, so the card doesn't change to a song
    /// as one of the same rank arrives from the server.
    private func bestMatch(artists: [MusicArtist], albums: [MusicAlbum], songs: [EmbyAudioItem]) -> BestMatch? {
        let term = self.term
        var best: (rank: Int, match: BestMatch)?

        func consider(_ name: String, _ match: BestMatch) {
            let rank = MatchRank.of(name, for: term)
            if rank > (best?.rank ?? 0) {
                best = (rank, match)
            }
        }

        // Each list is sorted best first.
        if let artist = artists.first {
            consider(artist.name, .artist(artist))
        }
        if let album = albums.first {
            consider(album.title, .album(album))
        }
        for song in songs {
            consider(song.name, .song(song))
        }
        return best?.match
    }

    /// The server search failed. Artist and album matches come from the library in memory, so
    /// they may still be listed above; otherwise this takes the place of "no results".
    @ViewBuilder
    private func searchFailure(_ message: String, hasOtherResults: Bool) -> some View {
        if hasOtherResults {
            Label("歌曲搜索失败：\(message)", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            ContentUnavailableView {
                Label("搜索失败", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重试") {
                    startSongSearch(songSearchRequest)
                }
            }
            .padding(.top, 70)
        }
    }

    // MARK: Searching

    /// Matches the library for the term off the main thread, then starts the song search, so the
    /// best match, artists and albums are in place before the songs arrive below them. A typed
    /// term waits for typing to pause, so a request isn't sent for every keystroke; a term searched
    /// with Return or from 最近搜索 doesn't wait.
    private func updateLiveResults(for request: SongSearchRequest) async {
        let term = request.term
        guard !term.isEmpty else {
            matches = LocalSearchMatches()
            matchedRequest = nil
            submittedTerm = nil
            if startedSongSearch != nil {
                startedSongSearch = nil
                await store.search("")
            }
            return
        }

        // Coming back from a result reruns this task; the library isn't matched again.
        if matchedRequest != request {
            if term != submittedTerm {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            guard let found = await matchLibrary(for: term) else { return }
            matches = found
            matchedRequest = request
        }

        // Nor is the song search already done.
        guard startedSongSearch != request else { return }
        startSongSearch(request)
    }

    /// The library's artists, albums and completions for the term, or nil if this was cancelled
    /// first. A large library has thousands of names to compare, so they're compared off the main
    /// thread.
    private func matchLibrary(for term: String) async -> LocalSearchMatches? {
        let artists = store.artists
        let albums = store.albums
        let songs = store.songs
        let scan = Task.detached(priority: .userInitiated) {
            LocalSearchMatches(term: term, artists: artists, albums: albums, songs: songs)
        }
        let found = await awaitCancellably(scan)
        return Task.isCancelled ? nil : found
    }

    private func startSongSearch(_ request: SongSearchRequest) {
        startedSongSearch = request
        let term = request.term
        // Not tied to this view, so opening a result doesn't cancel it; a newer search supersedes
        // it inside the store.
        Task { await store.search(term) }
    }

    /// Drops focus from the search field but keeps the search, its text and scope. The bottom
    /// search tab on iOS 26 doesn't always follow `searchFocused`, so the keyboard is also asked
    /// to resign directly.
    private func dismissKeyboard() {
        isSearchFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func submit(_ term: String) {
        guard !term.isEmpty else { return }
        // The results were asked for, so the keyboard steps aside for them, as it does for
        // Return; a term chosen from 最近搜索 otherwise left it covering them.
        dismissKeyboard()
        submittedTerm = term
        store.addRecentSearch(term)
        let request = SongSearchRequest(term: term, accountId: store.session?.account.id, libraryVersion: store.libraryVersion)
        // Until the library is matched for the term, the live search starts the songs once it
        // is, without the typing pause (see `LiveSearch`). A search already running or finished
        // for the term isn't repeated, unless it failed.
        guard matchedRequest == request else { return }
        if startedSongSearch != request || (!store.isSearching && store.searchErrorMessage != nil) {
            startSongSearch(request)
        }
    }

    /// Matches the library before the term goes in the field, so its results open the way a
    /// typed term's settle: the best match, artists and albums in place and the songs loading
    /// below them. Put in at once, the songs came first and were pushed down as the rest arrived.
    private func searchAgain(_ recent: String) {
        dismissKeyboard()
        let request = SongSearchRequest(term: recent, accountId: store.session?.account.id, libraryVersion: store.libraryVersion)
        recentSearchTask?.cancel()
        recentSearchTask = Task {
            if matchedRequest != request {
                guard let found = await matchLibrary(for: recent) else { return }
                matches = found
                matchedRequest = request
            }
            // A term typed in the meantime wins over the tap.
            guard term.isEmpty else { return }
            searchText = recent
            submit(recent)
        }
    }
}

/// What the live search follows: the song search for the term, and whether the term was searched
/// with Return or from 最近搜索, which ends the typing pause the live search waits through.
private struct LiveSearch: Equatable {
    let request: SongSearchRequest
    let isSubmitted: Bool
}

// MARK: - Model

/// The scope bar's choices: which kinds of result are listed.
private enum SearchResultScope: Hashable, CaseIterable, Identifiable {
    case all
    case songs
    case albums
    case artists

    var id: Self { self }

    var title: String {
        switch self {
        case .all:
            return "全部"
        case .songs:
            return "歌曲"
        case .albums:
            return "专辑"
        case .artists:
            return "艺人"
        }
    }

    var includesSongs: Bool { self == .all || self == .songs }
    var includesAlbums: Bool { self == .all || self == .albums }
    var includesArtists: Bool { self == .all || self == .artists }
}

/// A song search: the term, and the account it ran against, since signing in clears the results.
private struct SongSearchRequest: Equatable, Sendable {
    let term: String
    let accountId: String?
    let libraryVersion: Int
}

/// How closely a name matches the term: 3 for the whole name, 2 for its beginning, 1 for anywhere
/// in it, 0 for no match. Case, accents and full-width forms are ignored.
private enum MatchRank {
    static var options: String.CompareOptions {
        [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
    }

    static func of(_ name: String, for term: String) -> Int {
        // The first occurrence; if the name starts with the term, it's that one.
        guard let range = name.range(of: term, options: options) else { return 0 }
        guard range.lowerBound == name.startIndex else { return 1 }
        return range.upperBound == name.endIndex ? 3 : 2
    }
}

/// A library name that starts with the typed term, offered as a search suggestion.
private struct TermCompletion: Identifiable, Sendable {
    /// The whole name, which becomes the search text when chosen.
    let text: String
    /// The part of `text` the term matched, and the rest of it.
    let typedPart: String
    let remainder: String

    var id: String { text }
}

/// What the library holds for a term. Built off the main thread: a large library has thousands
/// of names to compare on every keystroke.
private struct LocalSearchMatches: Sendable {
    /// The same cap as the server's song search.
    private static let resultLimit = 100
    private static let completionLimit = 4

    private(set) var artists: [MusicArtist] = []
    private(set) var albums: [MusicAlbum] = []
    private(set) var completions: [TermCompletion] = []

    init() {}

    init(term: String, artists allArtists: [MusicArtist], albums allAlbums: [MusicAlbum], songs: [EmbyAudioItem]) {
        artists = Self.ranked(allArtists) { MatchRank.of($0.name, for: term) }
        // Albums by a matching artist are listed too, after those whose own title matches.
        albums = Self.ranked(allAlbums) { album in
            let titleRank = MatchRank.of(album.title, for: term)
            if titleRank > 0 { return titleRank + 1 }
            return MatchRank.of(album.artist, for: term) > 0 ? 1 : 0
        }
        completions = Self.completions(of: term, artists: allArtists, albums: allAlbums, songs: songs)
    }

    /// The matching items, best first and otherwise in library order.
    private static func ranked<Item>(_ items: [Item], rank: (Item) -> Int) -> [Item] {
        var matched: [(rank: Int, offset: Int, item: Item)] = []
        for (offset, item) in items.enumerated() {
            if Task.isCancelled { return [] }
            let value = rank(item)
            if value > 0 {
                matched.append((value, offset, item))
            }
        }
        matched.sort { $0.rank != $1.rank ? $0.rank > $1.rank : $0.offset < $1.offset }
        return matched.prefix(resultLimit).map { $0.item }
    }

    /// Up to four names that continue the term: artists first, then albums, then songs. None once
    /// the term is a whole name, so the suggestions step aside for that name's results.
    private static func completions(
        of term: String,
        artists: [MusicArtist],
        albums: [MusicAlbum],
        songs: [EmbyAudioItem]
    ) -> [TermCompletion] {
        var found: [TermCompletion] = []
        var seen = Set<String>()
        var isWholeName = false

        func consider(_ name: String) {
            guard let range = name.range(of: term, options: MatchRank.options.union(.anchored)) else { return }
            if range.upperBound == name.endIndex {
                isWholeName = true
            } else if found.count < completionLimit, seen.insert(name.lowercased()).inserted {
                found.append(TermCompletion(
                    text: name,
                    typedPart: String(name[..<range.upperBound]),
                    remainder: String(name[range.upperBound...])
                ))
            }
        }

        for artist in artists where !isWholeName {
            if Task.isCancelled { return [] }
            consider(artist.name)
        }
        for album in albums where !isWholeName {
            if Task.isCancelled { return [] }
            consider(album.title)
        }
        for song in songs where !isWholeName && !song.isAudiobookAudio {
            if Task.isCancelled { return [] }
            consider(song.name)
        }
        return isWholeName ? [] : found
    }
}

private enum BestMatch: Identifiable {
    case artist(MusicArtist)
    case album(MusicAlbum)
    case song(EmbyAudioItem)

    /// Prefixed with the kind, since an artist's and an album's ids may coincide.
    var id: String {
        switch self {
        case .artist(let artist):
            return "artist:\(artist.id)"
        case .album(let album):
            return "album:\(album.id)"
        case .song(let song):
            return "song:\(song.id)"
        }
    }
}

/// What the results page animates when it changes: a section coming or going, the best match
/// changing, the songs arriving from the server and the 搜索中 state around them. Artist and album
/// rows changing as the term is typed are left out, so typing doesn't set the page moving.
private struct ResultSections: Equatable {
    let bestMatchID: String?
    let showsArtists: Bool
    let showsAlbums: Bool
    let songIDs: [String]
    let isSongSearchPending: Bool
}

/// The song lists under 浏览 on the start page.
private enum BrowseCategory: Hashable, CaseIterable, Identifiable {
    case recentlyAdded
    case mostPlayed
    case dailyRecommended
    case favorites

    var id: Self { self }

    /// The list the category opens.
    var songList: LibrarySongList {
        switch self {
        case .recentlyAdded:
            return .recentlyAdded
        case .mostPlayed:
            return .mostPlayed
        case .dailyRecommended:
            return .dailyRecommended
        case .favorites:
            return .favorites
        }
    }

    var title: String {
        songList.title
    }

    var systemImage: String {
        switch self {
        case .recentlyAdded:
            return "sparkles"
        case .mostPlayed:
            return "flame.fill"
        case .dailyRecommended:
            return "sun.max.fill"
        case .favorites:
            return "star.fill"
        }
    }

    var color: Color {
        switch self {
        case .recentlyAdded:
            return Color(red: 0.12, green: 0.48, blue: 0.88)
        case .mostPlayed:
            return Color(red: 0.93, green: 0.45, blue: 0.10)
        case .dailyRecommended:
            return Color(red: 0.48, green: 0.22, blue: 0.82)
        case .favorites:
            return Color.musicRed
        }
    }

    @MainActor
    func songs(in store: AppStore) -> [EmbyAudioItem] {
        switch self {
        case .recentlyAdded:
            return store.recentlyAddedSongs
        case .mostPlayed:
            return store.mostPlayedSongs
        case .dailyRecommended:
            return store.dailyRecommendedSongs
        case .favorites:
            return store.favoriteSongs
        }
    }
}

private enum SearchLayout {
    /// The same side margin as 发现 and the song lists.
    static let horizontalMargin: CGFloat = 18
    static let rowArtworkEdge: CGFloat = 52
    static let bestMatchArtworkEdge: CGFloat = 64
    /// Rows a section shows under 全部 before its title links to the rest.
    static let artistLimit = 3
    static let albumLimit = 4
    static let songLimit = 8
}

// MARK: - Views

private struct TermCompletionRow: View {
    let completion: TermCompletion

    var body: some View {
        Label {
            Text("\(Text(completion.typedPart).foregroundStyle(.primary))\(Text(completion.remainder).foregroundStyle(.secondary))")
                .lineLimit(1)
        } icon: {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
        }
    }
}

private struct BrowseCategoryCard: View {
    let category: BrowseCategory
    let songCount: Int

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)

        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: category.systemImage)
                .font(.title3.weight(.semibold))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(category.title)
                    .font(.headline)
                    .lineLimit(1)
                Text("\(songCount) 首")
                    .font(.caption.weight(.medium))
                    .opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(category.color.gradient, in: shape)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
    }
}

/// The card a section's rows sit on.
private struct ResultCard<Content: View>: View {
    /// Off for song rows, which carry the same side inset themselves (see `SongRow`).
    let insetsRows: Bool
    let content: Content

    init(insetsRows: Bool = true, @ViewBuilder content: () -> Content) {
        self.insetsRows = insetsRows
        self.content = content()
    }

    var body: some View {
        LazyVStack(spacing: 0) {
            content
        }
        .padding(.horizontal, insetsRows ? 12 : 0)
        .padding(.vertical, 6)
        .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
    }
}

/// The 最佳匹配 card. An artist or album opens its page; a song plays, in the song results.
private struct BestMatchCard: View {
    @Environment(AppStore.self) private var store
    let match: BestMatch
    let songs: [EmbyAudioItem]

    var body: some View {
        switch match {
        case .artist(let artist):
            RouteLink(route: .artist(artist.id)) {
                card(title: artist.name, subtitle: "艺人", artwork: .artist(imageURL(for: artist.representativeSong)), plays: false)
            }
            .buttonStyle(.plain)
        case .album(let album):
            RouteLink(route: .album(album.id)) {
                card(
                    title: album.title,
                    subtitle: "专辑 · \(album.artist)",
                    artwork: .cover(imageURL(for: album.representativeSong)),
                    plays: false
                )
            }
            .buttonStyle(.plain)
        case .song(let song):
            Button {
                store.play(song: song, in: songs)
            } label: {
                card(title: song.name, subtitle: "歌曲 · \(song.artistLine)", artwork: .cover(imageURL(for: song)), plays: true)
            }
            .buttonStyle(.plain)
            .accessibilityHint("播放")
        }
    }

    private func imageURL(for song: EmbyAudioItem?) -> AuthenticatedURL? {
        song.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.thumbnail) }
    }

    private func card(title: String, subtitle: String, artwork: ResultArtwork, plays: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous)

        return HStack(spacing: 14) {
            ResultArtworkView(artwork: artwork, edge: SearchLayout.bestMatchArtworkEdge)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if plays {
                Image(systemName: "play.fill")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.musicRed, in: Circle())
            } else {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.musicCardBackground, in: shape)
        .contentShape(shape)
        .accessibilityElement(children: .combine)
    }
}

private struct ArtistResultLink: View {
    @Environment(AppStore.self) private var store
    let artist: MusicArtist

    var body: some View {
        RouteLink(route: .artist(artist.id)) {
            SearchResultRow(
                title: artist.name,
                subtitle: "\(artist.songs.count) 首歌曲",
                artwork: .artist(artist.representativeSong.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.thumbnail) })
            )
        }
        .buttonStyle(.plain)
    }
}

private struct AlbumResultLink: View {
    @Environment(AppStore.self) private var store
    let album: MusicAlbum

    var body: some View {
        RouteLink(route: .album(album.id)) {
            SearchResultRow(
                title: album.title,
                subtitle: album.artist,
                artwork: .cover(album.representativeSong.flatMap { store.imageURL(for: $0, size: ArtworkPixelSize.thumbnail) })
            )
        }
        .buttonStyle(.plain)
    }
}

/// What 查看全部 on a result section opens (see `HomeRoute.searchResults`).
enum SearchResultList: Hashable {
    /// The artists found, by id and in their order. The matches belong to the search page, so the
    /// route carries them.
    case artists([String])
    /// The albums found, by id and in their order.
    case albums([String])
    /// The store's song results, which belong to the search the page is showing.
    case songs
}

/// Every result of one kind, opened from its section's 查看全部 under 全部.
struct SearchResultListPage: View {
    @Environment(AppStore.self) private var store
    let list: SearchResultList

    var body: some View {
        switch list {
        case .artists(let ids):
            AllResultsPage(title: "艺人", items: Self.items(ids, in: store.artists)) { ArtistResultLink(artist: $0) }
        case .albums(let ids):
            AllResultsPage(title: "专辑", items: Self.items(ids, in: store.albums)) { AlbumResultLink(album: $0) }
        case .songs:
            SongListView(title: "歌曲", songs: store.searchResults)
        }
    }

    /// The library's items with these ids, in the ids' order. Any no longer in the library are
    /// left out.
    private static func items<Item: Identifiable>(_ ids: [String], in library: [Item]) -> [Item] where Item.ID == String {
        let byID = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }
}

/// Every artist or album found, listed by `SearchResultListPage`.
private struct AllResultsPage<Item: Identifiable, Row: View>: View {
    let title: String
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        ScrollView {
            ResultCard {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    row(item)

                    if index < items.count - 1 {
                        Divider()
                            .padding(.leading, SearchLayout.rowArtworkEdge + 12)
                    }
                }
            }
            .padding(.horizontal, SearchLayout.horizontalMargin)
            .padding(.top, 14)
            .padding(.bottom, 16)
        }
        .scrollContentBackground(.hidden)
        .background(Color.musicPageBackground.ignoresSafeArea())
        .navigationTitle(title)
        .toolbarTitleDisplayMode(.inline)
    }
}

/// An artist or album result: artwork, two lines of text and a chevron.
private struct SearchResultRow: View {
    let title: String
    let subtitle: String
    let artwork: ResultArtwork

    var body: some View {
        HStack(spacing: 12) {
            ResultArtworkView(artwork: artwork, edge: SearchLayout.rowArtworkEdge)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private enum ResultArtwork {
    /// An album or song cover.
    case cover(AuthenticatedURL?)
    /// Artists here have no picture of their own, so this is the cover of one of their songs, as
    /// on the artist's page, cut to a circle like artist pictures across iOS.
    case artist(AuthenticatedURL?)
}

private struct ResultArtworkView: View {
    let artwork: ResultArtwork
    let edge: CGFloat

    var body: some View {
        switch artwork {
        case .cover(let url):
            ArtworkView(url: url, cornerRadius: CornerRadius.artwork(edge))
                .frame(width: edge, height: edge)
        case .artist(let url):
            artistPicture(url)
                .frame(width: edge, height: edge)
                .clipShape(Circle())
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func artistPicture(_ url: AuthenticatedURL?) -> some View {
        if let url {
            ArtworkView(url: url, cornerRadius: 0)
        } else {
            // Gray: red is kept for what can be tapped.
            Image(systemName: "music.mic")
                .font(.system(size: edge * 0.4, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.gray.opacity(0.18))
        }
    }
}

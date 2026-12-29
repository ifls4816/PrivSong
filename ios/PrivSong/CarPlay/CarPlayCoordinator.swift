import CarPlay
import Foundation
import Observation
import UIKit

@MainActor
final class CarPlayCoordinator: NSObject {
    private weak var interfaceController: CPInterfaceController?
    private let store: AppStore
    private let player: PlayerController
    private var isObservingStore = false
    private var tabBarTemplate: CPTabBarTemplate?
    private var homeListTemplate: CPListTemplate?
    private var discoveryListTemplate: CPListTemplate?
    private var refreshTask: Task<Void, Never>?
    private var cardArtworkTasks: [Task<Void, Never>] = []
    /// Card art already sized for CarPlay, keyed by artwork URL or placeholder symbol plus size, so
    /// a refresh reuses it instead of re-rendering every card on the main thread.
    private let cardImageCache = NSCache<NSString, UIImage>()
    private var observedAccountID: String?
    private var playlistTask: Task<Void, Never>?
    private var observedStoreContentSignature = ""
    /// The store changed while another template (usually Now Playing) covered the root tabs.
    private var needsRootRefresh = false

    init(interfaceController: CPInterfaceController, store: AppStore, player: PlayerController) {
        self.interfaceController = interfaceController
        self.store = store
        self.player = player
        super.init()
        // About two refreshes' worth of cards (8 + 8 + 3) plus the placeholders.
        cardImageCache.countLimit = 48
    }

    func connect() {
        interfaceController?.delegate = self
        setRootTemplate(animated: false)
        observeStoreChanges()
    }

    func disconnect() {
        refreshTask?.cancel()
        refreshTask = nil
        playlistTask?.cancel()
        cardArtworkTasks.forEach { $0.cancel() }
        cardArtworkTasks.removeAll()
        cardImageCache.removeAllObjects()
        isObservingStore = false
        needsRootRefresh = false
        interfaceController?.delegate = nil
        interfaceController = nil
        tabBarTemplate = nil
        homeListTemplate = nil
        discoveryListTemplate = nil
    }

    private func observeStoreChanges() {
        observedAccountID = store.session?.account.id
        isObservingStore = true
        observedStoreContentSignature = trackedStoreContentSignature()
    }

    /// Computes the signature while registering for changes to exactly the store properties it
    /// reads; `onChange` fires once, so each change re-registers.
    private func trackedStoreContentSignature() -> String {
        withObservationTracking {
            storeContentSignature()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isObservingStore else { return }
                let signature = self.trackedStoreContentSignature()
                let accountID = self.store.session?.account.id
                if self.observedAccountID != accountID {
                    self.observedAccountID = accountID
                    self.observedStoreContentSignature = signature
                    self.playlistTask?.cancel()
                    self.refreshTask?.cancel()
                    self.needsRootRefresh = false
                    self.cardImageCache.removeAllObjects()
                    self.setRootTemplate(animated: false)
                    return
                }
                guard self.observedStoreContentSignature != signature else { return }
                self.observedStoreContentSignature = signature
                self.scheduleRootRefresh()
            }
        }
    }

    private func scheduleRootRefresh() {
        guard let interfaceController, tabBarTemplate != nil else { return }

        // Off screen, remember the change and apply it when the tabs show again
        // (`templateWillAppear`); otherwise it was lost, e.g. stuck on 正在加载资料库.
        guard isRootTemplate(interfaceController.topTemplate) else {
            needsRootRefresh = true
            return
        }

        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            self?.refreshRootTabs()
        }
    }

    private func isRootTemplate(_ template: CPTemplate?) -> Bool {
        guard let template else { return false }
        return template === tabBarTemplate || template === homeListTemplate || template === discoveryListTemplate
    }

    private func storeContentSignature() -> String {
        let playlistSignature = store.orderedPlaylists
            .map { playlist in
                [
                    playlist.id,
                    playlist.name,
                    "\(playlist.displaySongCount)",
                    playlist.songs.first?.id ?? ""
                ].joined(separator: ":")
            }
            .joined(separator: "|")
        let audiobookSignature = store.audiobooks
            .map { audiobook in
                [
                    audiobook.id,
                    audiobook.title,
                    "\(audiobook.episodeCount)",
                    audiobook.representativeEpisode?.id ?? ""
                ].joined(separator: ":")
            }
            .joined(separator: "|")
        let discoverySignature = [
            store.dailyRecommendedSongs.map(\.id).joined(separator: ","),
            store.recentlyAddedSongs.map(\.id).joined(separator: ","),
            store.mostPlayedSongs.map(\.id).joined(separator: ",")
        ].joined(separator: "|")

        return [
            store.session?.account.id ?? "signed-out",
            store.hasLoadedInitialContent ? "loaded" : "not-loaded",
            store.isLoadingContent ? "loading" : "idle",
            store.libraryStatus,
            playlistSignature,
            audiobookSignature,
            discoverySignature
        ].joined(separator: "#")
    }

    private func setRootTemplate(animated: Bool) {
        let template = makeTabBarTemplate()
        tabBarTemplate = template
        interfaceController?.setRootTemplate(template, animated: animated, completion: nil)
    }

    private func refreshRootTabs() {
        needsRootRefresh = false
        cardArtworkTasks.forEach { $0.cancel() }
        cardArtworkTasks.removeAll()
        homeListTemplate?.updateSections(homeTabSections())
        discoveryListTemplate?.updateSections(discoveryTabSections())
    }

    private func makeTabBarTemplate() -> CPTabBarTemplate {
        let templates = makeTabTemplates()
        return CPTabBarTemplate(templates: templates)
    }

    private func makeTabTemplates() -> [CPTemplate] {
        cardArtworkTasks.forEach { $0.cancel() }
        cardArtworkTasks.removeAll()

        let home = configuredTab(
            listTemplate(title: nil, sections: homeTabSections()),
            title: "主页",
            imageName: "house.fill"
        )
        let discovery = configuredTab(
            listTemplate(title: nil, sections: discoveryTabSections()),
            title: "发现",
            imageName: "sparkles"
        )
        homeListTemplate = home
        discoveryListTemplate = discovery
        return [home, discovery]
    }

    private func configuredTab<T: CPTemplate>(_ template: T, title: String, imageName: String) -> T {
        template.tabTitle = title
        template.tabImage = UIImage(systemName: imageName)
        return template
    }

    private func rootStatusSections() -> [CPListSection]? {
        if store.session == nil {
            return [statusSection(title: "未连接服务器", detail: "请先在 iPhone 上连接资料库", imageName: "antenna.radiowaves.left.and.right.slash")]
        }
        if !store.hasLoadedInitialContent && store.isLoadingContent {
            return [statusSection(title: "正在加载资料库", detail: "请稍候", imageName: "arrow.clockwise")]
        }
        return nil
    }

    private func homeTabSections() -> [CPListSection] {
        if let statusSections = rootStatusSections() {
            return statusSections
        }

        var sections: [CPListSection] = []

        let playlistCards = previewItems(store.orderedPlaylists).map { playlist in
            CarPlayCardDescriptor(
                title: playlist.name,
                subtitle: nil,
                imageURL: playlist.songs.first.flatMap { store.imageURL(for: $0, size: 360) },
                placeholderSystemImageName: "music.note.list",
                tintColor: .secondarySystemBackground
            )
        }
        if !playlistCards.isEmpty {
            sections.append(
                CPListSection(
                    items: [
                        makeCardRow(
                            title: "我的歌单",
                            cards: playlistCards,
                            rowSelection: { [weak self] in
                                self?.pushPlaylists()
                            }
                        ) { [weak self] index in
                            guard let playlist = self?.store.orderedPlaylists[safe: index] else { return }
                            self?.loadAndPushPlaylist(playlist)
                        }
                    ],
                    header: nil,
                    sectionIndexTitle: nil
                )
            )
        }

        let audiobookCards = previewItems(store.audiobooks).map { audiobook in
            CarPlayCardDescriptor(
                title: audiobook.title,
                subtitle: nil,
                imageURL: audiobook.representativeEpisode.flatMap { store.imageURL(for: $0, size: 360) },
                placeholderSystemImageName: "book.closed.fill",
                tintColor: .secondarySystemBackground
            )
        }
        if !audiobookCards.isEmpty {
            sections.append(
                CPListSection(
                    items: [
                        makeCardRow(
                            title: "有声书",
                            cards: audiobookCards,
                            rowSelection: { [weak self] in
                                self?.pushAudiobooks()
                            }
                        ) { [weak self] index in
                            guard let audiobook = self?.store.audiobooks[safe: index] else { return }
                            self?.pushAudiobook(audiobook)
                        }
                    ],
                    header: nil,
                    sectionIndexTitle: nil
                )
            )
        }

        if sections.isEmpty {
            return [statusSection(title: "暂无主页内容", detail: store.libraryStatus, imageName: "music.note.list")]
        }

        return [homeTopSpacerSection()] + sections
    }

    private func discoveryTabSections() -> [CPListSection] {
        if let statusSections = rootStatusSections() {
            return statusSections
        }

        let discoveryCards = [
            CarPlayCardDescriptor(
                title: "每日推荐",
                subtitle: nil,
                imageURL: store.dailyRecommendedSongs.first.flatMap { store.imageURL(for: $0, size: 360) },
                placeholderSystemImageName: "sparkles",
                tintColor: .secondarySystemBackground
            ),
            CarPlayCardDescriptor(
                title: "最近添加",
                subtitle: nil,
                imageURL: store.recentlyAddedSongs.first.flatMap { store.imageURL(for: $0, size: 360) },
                placeholderSystemImageName: "clock",
                tintColor: .secondarySystemBackground
            ),
            CarPlayCardDescriptor(
                title: "最常播放",
                subtitle: nil,
                imageURL: store.mostPlayedSongs.first.flatMap { store.imageURL(for: $0, size: 360) },
                placeholderSystemImageName: "chart.bar.fill",
                tintColor: .secondarySystemBackground
            )
        ]
        return [
            homeTopSpacerSection(),
            CPListSection(
                items: [
                    makeCardRow(
                        title: "发现",
                        cards: discoveryCards,
                        rowSelection: { [weak self] in
                            self?.pushDiscovery()
                        }
                    ) { [weak self] index in
                        switch index {
                        case 0:
                            self?.pushSongCollection(title: "每日推荐", songs: self?.store.dailyRecommendedSongs ?? [])
                        case 1:
                            self?.pushSongCollection(title: "最近添加", songs: self?.store.recentlyAddedSongs ?? [])
                        case 2:
                            self?.pushSongCollection(title: "最常播放", songs: self?.store.mostPlayedSongs ?? [])
                        default:
                            break
                        }
                    }
                ],
                header: nil,
                sectionIndexTitle: nil
            )
        ]
    }

    private func makeCardRow(
        title: String? = nil,
        cards: [CarPlayCardDescriptor],
        rowSelection: (() -> Void)? = nil,
        selection: @escaping (Int) -> Void
    ) -> CPListImageRowItem {
        let size = cardImageSize
        let cachedImages = cards.map { cachedCardImage(for: $0, size: size) }
        // Art not sized yet shows the placeholder until `loadArtwork` replaces it.
        let images = zip(cards, cachedImages).map { card, image in
            image ?? placeholderImage(systemName: card.placeholderSystemImageName, size: size)
        }
        let row = CPListImageRowItem(
            text: title,
            cardElements: zip(cards, images).map { cardElement(for: $0, image: $1) },
            allowsMultipleLines: false
        )

        let accountID = store.session?.account.id
        if let rowSelection {
            row.handler = { [weak self] _, completion in
                Task { @MainActor in
                    completion()
                    guard let self, self.store.session?.account.id == accountID else { return }
                    rowSelection()
                }
            }
        }

        row.listImageRowHandler = { [weak self] _, index, completion in
            Task { @MainActor in
                completion()
                guard let self, self.store.session?.account.id == accountID else { return }
                selection(index)
            }
        }

        loadArtwork(
            for: row,
            cards: cards,
            images: images,
            pendingIndices: cachedImages.indices.filter { cachedImages[$0] == nil },
            size: size
        )
        return row
    }

    private func previewItems<Item>(_ cards: [Item]) -> ArraySlice<Item> {
        let limit = Int(CPMaximumNumberOfGridImages)
        guard limit > 0, cards.count > limit else { return cards[...] }
        return cards.prefix(limit)
    }

    /// Loads and sizes the cards at `pendingIndices` off the main thread, caching each result for
    /// later refreshes. Art already decoded in memory, even at another size, goes first, so a card
    /// waiting on the disk or network doesn't hold back the rest of the row.
    private func loadArtwork(
        for row: CPListImageRowItem,
        cards: [CarPlayCardDescriptor],
        images: [UIImage],
        pendingIndices: [Int],
        size: CGSize
    ) {
        var decodedJobs: [CarPlayCardImageJob] = []
        var fetchJobs: [CarPlayCardImageJob] = []
        for index in pendingIndices {
            guard let imageURL = cards[index].imageURL else { continue }
            if let image = ArtworkLoader.shared.cachedImage(for: imageURL) {
                decodedJobs.append(CarPlayCardImageJob(index: index, imageURL: imageURL, source: image, isFinal: true))
                continue
            }
            if let fallback = ArtworkLoader.shared.cachedImage(for: imageURL, allowsFallback: true) {
                decodedJobs.append(CarPlayCardImageJob(index: index, imageURL: imageURL, source: fallback, isFinal: false))
            }
            fetchJobs.append(CarPlayCardImageJob(index: index, imageURL: imageURL, source: nil, isFinal: true))
        }
        let stages = [decodedJobs, fetchJobs].filter { !$0.isEmpty }
        guard !stages.isEmpty else { return }

        // Rendered off the main thread, so pin the scale its default renderer would use.
        let scale = UIGraphicsImageRendererFormat.preferred().scale
        let task = Task { @MainActor [weak self, weak row] in
            var updatedImages = images
            for jobs in stages {
                let results = await CarPlayCardArtwork.preparedImages(for: jobs, size: size, scale: scale)
                guard let self else { return }
                // Cached even if a refresh replaced this row meanwhile, so the new row reuses it.
                for (job, image) in results {
                    updatedImages[job.index] = image
                    if job.isFinal {
                        self.cardImageCache.setObject(image, forKey: self.cardImageKey(for: job.imageURL, size: size))
                    }
                }
                guard !Task.isCancelled else { return }
                guard !results.isEmpty else { continue }
                row?.elements = zip(cards, updatedImages).map { self.cardElement(for: $0, image: $1) }
            }
        }
        cardArtworkTasks.append(task)
    }

    private func cardElement(for card: CarPlayCardDescriptor, image: UIImage) -> CPListImageRowItemCardElement {
        CPListImageRowItemCardElement(
            image: image,
            showsImageFullHeight: true,
            title: card.title,
            subtitle: card.subtitle,
            tintColor: card.tintColor
        )
    }

    private var cardImageSize: CGSize {
        let maximumSize = CPListImageRowItemCardElement.maximumFullHeightImageSize
        return maximumSize.width > 1 && maximumSize.height > 1 ? maximumSize : CGSize(width: 240, height: 240)
    }

    /// The card's finished image (the placeholder when it has no artwork), or nil while its art
    /// still needs loading and sizing.
    private func cachedCardImage(for card: CarPlayCardDescriptor, size: CGSize) -> UIImage? {
        guard let imageURL = card.imageURL else {
            return placeholderImage(systemName: card.placeholderSystemImageName, size: size)
        }
        return cardImageCache.object(forKey: cardImageKey(for: imageURL, size: size))
    }

    private func cardImageKey(for resource: AuthenticatedURL, size: CGSize) -> NSString {
        "card\n\(resource.artworkCacheScope ?? "")\n\(resource.url.absoluteString)\n\(size.width)x\(size.height)" as NSString
    }

    /// Drawn on the main thread like before, as its colours resolve against the current traits; the
    /// light/dark style is part of the key so a cached copy never shows the wrong one.
    private func placeholderImage(systemName: String, size: CGSize) -> UIImage {
        let style = UITraitCollection.current.userInterfaceStyle.rawValue
        let key = "placeholder\n\(systemName)\n\(size.width)x\(size.height)\n\(style)" as NSString
        if let cached = cardImageCache.object(forKey: key) { return cached }

        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.secondarySystemBackground.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            let symbolSize = min(size.width, size.height) * 0.34
            let configuration = UIImage.SymbolConfiguration(pointSize: symbolSize, weight: .semibold)
            let symbol = UIImage(systemName: systemName, withConfiguration: configuration)?
                .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
            let origin = CGPoint(
                x: (size.width - symbolSize) / 2,
                y: (size.height - symbolSize) / 2
            )
            symbol?.draw(in: CGRect(origin: origin, size: CGSize(width: symbolSize, height: symbolSize)))
        }
        cardImageCache.setObject(image, forKey: key)
        return image
    }

    private func loadAndPushPlaylist(_ playlist: MusicPlaylist) {
        playlistTask?.cancel()
        let accountID = store.session?.account.id
        playlistTask = Task { [weak self] in
            guard let self, store.session?.account.id == accountID else { return }
            do {
                let songs = try await store.loadPlaylistSongsIfNeeded(playlistId: playlist.id)
                guard !Task.isCancelled, store.session?.account.id == accountID else { return }
                pushSongCollection(title: playlist.name, songs: songs)
            } catch {
                guard !Task.isCancelled, store.session?.account.id == accountID else { return }
                pushStatusTemplate(title: playlist.name, message: error.localizedDescription, imageName: "exclamationmark.triangle")
            }
        }
    }

    private func pushPlaylists() {
        guard !store.orderedPlaylists.isEmpty else {
            pushStatusTemplate(title: "我的歌单", message: "暂无歌单", imageName: "music.note.list")
            return
        }

        let items = store.orderedPlaylists.map { playlist in
            navigationItem(
                title: playlist.name,
                detail: nil,
                imageName: "music.note.list"
            ) { [weak self] in
                self?.loadAndPushPlaylist(playlist)
            }
        }
        pushList(title: "我的歌单", sections: [CPListSection(items: items, header: nil, sectionIndexTitle: nil)])
    }

    private func pushAudiobooks() {
        guard !store.audiobooks.isEmpty else {
            pushStatusTemplate(title: "有声书", message: "暂无有声书", imageName: "book.closed")
            return
        }

        let items = store.audiobooks.map { audiobook in
            navigationItem(
                title: audiobook.title,
                detail: audiobook.author.isEmpty ? nil : audiobook.author,
                imageName: "book.closed.fill"
            ) { [weak self] in
                self?.pushAudiobook(audiobook)
            }
        }
        pushList(title: "有声书", sections: [CPListSection(items: items, header: nil, sectionIndexTitle: nil)])
    }

    private func pushDiscovery() {
        let items = [
            navigationItem(
                title: "每日推荐",
                detail: nil,
                imageName: "music.note.list"
            ) { [weak self] in
                self?.pushSongCollection(title: "每日推荐", songs: self?.store.dailyRecommendedSongs ?? [])
            },
            navigationItem(
                title: "最近添加",
                detail: nil,
                imageName: "music.note.list"
            ) { [weak self] in
                self?.pushSongCollection(title: "最近添加", songs: self?.store.recentlyAddedSongs ?? [])
            },
            navigationItem(
                title: "最常播放",
                detail: nil,
                imageName: "music.note.list"
            ) { [weak self] in
                self?.pushSongCollection(title: "最常播放", songs: self?.store.mostPlayedSongs ?? [])
            }
        ]
        pushList(title: "发现", sections: [CPListSection(items: items, header: nil, sectionIndexTitle: nil)])
    }

    private func pushAudiobook(_ audiobook: Audiobook) {
        guard !audiobook.episodes.isEmpty else {
            pushStatusTemplate(title: audiobook.title, message: "暂无分集", imageName: "book.closed")
            return
        }

        let continueItem = playableItem(
            title: "继续播放",
            detail: store.audiobookListSubtitle(for: audiobook),
            imageName: "play.fill"
        ) { [weak self] in
            self?.store.playAudiobook(audiobook)
            self?.showNowPlayingAfterPlaybackStarts()
        }

        let shownCount = cappedRowCount(audiobook.episodes.count, reserving: 1)
        var episodeItems = audiobook.episodes.prefix(shownCount).enumerated().map { index, episode in
            playableItem(
                title: episodeTitle(for: episode, index: index),
                detail: episodeDetailText(for: episode),
                imageName: "book.pages"
            ) { [weak self] in
                self?.store.playAudiobookEpisode(episode, in: audiobook)
                self?.showNowPlayingAfterPlaybackStarts()
            }
        }
        if shownCount < audiobook.episodes.count {
            episodeItems.append(
                statusItem(title: "仅显示前 \(shownCount) 集", detail: "共 \(audiobook.episodes.count) 集", imageName: "ellipsis")
            )
        }

        let sections = [
            CPListSection(items: [continueItem], header: "\(audiobook.author) - \(audiobook.episodeCount) 集", sectionIndexTitle: nil),
            CPListSection(items: episodeItems, header: "分集", sectionIndexTitle: nil)
        ]
        pushList(title: audiobook.title, sections: sections)
    }

    private func pushSongCollection(title: String, songs: [AudioItem]) {
        guard !songs.isEmpty else {
            pushStatusTemplate(title: title, message: "暂无歌曲", imageName: "music.note")
            return
        }

        // Rows and header buttons still play the full `songs`, even when only some rows are built.
        let shownCount = cappedRowCount(songs.count)
        var items = songs.prefix(shownCount).enumerated().map { index, song in
            let isMissing = song.isMissing == true
            let item = playableItem(
                title: song.name,
                detail: isMissing ? "文件不可用" : song.artistLine.isEmpty ? "未知艺术家" : song.artistLine,
                imageName: "music.note"
            ) { [weak self] in
                self?.store.play(song: song, in: songs, selectedQueueIndex: index)
                self?.showNowPlayingAfterPlaybackStarts()
            }
            item.isEnabled = !isMissing
            return item
        }
        if shownCount < songs.count {
            items.append(
                statusItem(title: "仅显示前 \(shownCount) 首", detail: "顺序/随机播放包含全部 \(songs.count) 首", imageName: "ellipsis")
            )
        }
        let sections = [CPListSection(items: items, header: nil, sectionIndexTitle: nil)]
        let template = listTemplate(
            title: title,
            sections: sections,
            headerGridButtons: songPlaybackButtons(songs: songs)
        )
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
    }

    /// How many of `count` rows to build beside `reserved` other rows. CarPlay shows at most
    /// `maximumItemCount` across all sections, so building every row of a long list only stalls the
    /// tap; one slot is kept for the 「仅显示前 N」 note when the list is cut.
    private func cappedRowCount(_ count: Int, reserving reserved: Int = 0) -> Int {
        let available = CPListTemplate.maximumItemCount - reserved
        guard available > 1, count > available else { return count }
        return available - 1
    }

    private func songPlaybackButtons(songs: [AudioItem]) -> [CPGridButton] {
        let accountID = store.session?.account.id
        return [
            CPGridButton(
                titleVariants: ["顺序播放"],
                image: UIImage(systemName: "play.fill") ?? UIImage()
            ) { [weak self] _ in
                Task { @MainActor in
                    guard self?.store.session?.account.id == accountID, let first = songs.first else { return }
                    self?.store.play(song: first, in: songs, shuffle: false)
                    self?.showNowPlayingAfterPlaybackStarts()
                }
            },
            CPGridButton(
                titleVariants: ["随机播放"],
                image: UIImage(systemName: "shuffle") ?? UIImage()
            ) { [weak self] _ in
                Task { @MainActor in
                    guard self?.store.session?.account.id == accountID, let randomSong = songs.randomElement() else { return }
                    self?.store.play(song: randomSong, in: songs, shuffle: true)
                    self?.showNowPlayingAfterPlaybackStarts()
                }
            }
        ]
    }

    private func pushNowPlayingTemplate() {
        guard player.currentSong != nil else { return }
        guard interfaceController?.topTemplate !== CPNowPlayingTemplate.shared else { return }
        interfaceController?.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }

    private func pushList(title: String, sections: [CPListSection]) {
        let template = listTemplate(title: title, sections: sections)
        interfaceController?.pushTemplate(template, animated: true, completion: nil)
    }

    private func listTemplate(
        title: String?,
        sections: [CPListSection],
        headerGridButtons: [CPGridButton]? = nil
    ) -> CPListTemplate {
        CPListTemplate(
            title: title,
            sections: sections,
            assistantCellConfiguration: nil,
            headerGridButtons: headerGridButtons
        )
    }

    private func pushStatusTemplate(title: String, message: String, imageName: String) {
        pushList(title: title, sections: [statusSection(title: message, detail: nil, imageName: imageName)])
    }

    private func navigationItem(
        title: String,
        detail: String?,
        imageName: String,
        action: @escaping () -> Void
    ) -> CPListItem {
        let item = CPListItem(
            text: title,
            detailText: detail,
            image: UIImage(systemName: imageName),
            accessoryImage: nil,
            accessoryType: .disclosureIndicator
        )
        let accountID = store.session?.account.id
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                completion()
                guard let self, self.store.session?.account.id == accountID else { return }
                action()
            }
        }
        return item
    }

    private func playableItem(
        title: String,
        detail: String?,
        imageName: String,
        action: @escaping () -> Void
    ) -> CPListItem {
        let item = CPListItem(
            text: title,
            detailText: detail,
            image: UIImage(systemName: imageName),
            accessoryImage: nil,
            accessoryType: .none
        )
        let accountID = store.session?.account.id
        item.handler = { [weak self] _, completion in
            Task { @MainActor in
                completion()
                guard let self, self.store.session?.account.id == accountID else { return }
                action()
            }
        }
        return item
    }

    private func showNowPlayingAfterPlaybackStarts() {
        let accountID = store.session?.account.id
        Task { @MainActor [weak self] in
            await Task.yield()
            guard self?.store.session?.account.id == accountID else { return }
            self?.pushNowPlayingTemplate()
        }
    }

    private func statusSection(title: String, detail: String?, imageName: String) -> CPListSection {
        CPListSection(items: [statusItem(title: title, detail: detail, imageName: imageName)])
    }

    private func homeTopSpacerSection() -> CPListSection {
        CPListSection(items: [], header: " ", sectionIndexTitle: nil)
    }

    private func statusItem(title: String, detail: String?, imageName: String) -> CPListItem {
        let item = CPListItem(
            text: title,
            detailText: detail,
            image: UIImage(systemName: imageName),
            accessoryImage: nil,
            accessoryType: .none
        )
        item.isEnabled = false
        return item
    }

    private func episodeTitle(for episode: AudioItem, index: Int) -> String {
        if let number = episode.indexNumber, number > 0 {
            return "第 \(number) 集 \(episode.name)"
        }
        return "第 \(index + 1) 集 \(episode.name)"
    }

    private func episodeDetailText(for episode: AudioItem) -> String {
        var parts: [String] = []
        if episode.duration > 0 {
            parts.append(episode.duration.musicDurationText)
        }
        if let progress = store.audiobookProgressText(for: episode) {
            parts.append(progress)
        }
        return parts.isEmpty ? " " : parts.joined(separator: " - ")
    }
}

extension CarPlayCoordinator: CPInterfaceControllerDelegate {
    /// Applies store changes that arrived while the root tabs were covered, as they show again.
    func templateWillAppear(_ aTemplate: CPTemplate, animated: Bool) {
        guard needsRootRefresh, isRootTemplate(aTemplate) else { return }
        refreshTask?.cancel()
        refreshRootTabs()
    }
}

private struct CarPlayCardDescriptor {
    let title: String
    let subtitle: String?
    let imageURL: AuthenticatedURL?
    let placeholderSystemImageName: String
    let tintColor: UIColor?
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

private struct CarPlayCardImageJob: Sendable {
    let index: Int
    let imageURL: AuthenticatedURL
    /// Art already decoded in memory; nil loads `imageURL` from the disk or network.
    let source: UIImage?
    /// False for another size of the same art, shown only until the exact one loads.
    let isFinal: Bool
}

/// Nonisolated, so the resizing runs on the concurrent pool instead of the main thread.
private enum CarPlayCardArtwork {
    /// A few at a time, so a refresh doesn't flood the disk, network and CPU at once.
    private static let maximumConcurrentJobs = 3

    /// Each job's art sized to fill `size`; jobs whose art couldn't be loaded are left out.
    static func preparedImages(
        for jobs: [CarPlayCardImageJob],
        size: CGSize,
        scale: CGFloat
    ) async -> [(CarPlayCardImageJob, UIImage)] {
        await withTaskGroup(of: (CarPlayCardImageJob, UIImage?).self) { group in
            var remainingJobs = jobs.makeIterator()
            var runningCount = 0
            var results: [(CarPlayCardImageJob, UIImage)] = []
            while true {
                while runningCount < maximumConcurrentJobs, let job = remainingJobs.next() {
                    group.addTask {
                        let image = await CarPlayCardArtwork.preparedImage(for: job, size: size, scale: scale)
                        return (job, image)
                    }
                    runningCount += 1
                }
                guard let result = await group.next() else { break }
                runningCount -= 1
                if let image = result.1 {
                    results.append((result.0, image))
                }
            }
            return results
        }
    }

    private static func preparedImage(for job: CarPlayCardImageJob, size: CGSize, scale: CGFloat) async -> UIImage? {
        let loaded: UIImage?
        if let source = job.source {
            loaded = source
        } else {
            loaded = await ArtworkLoader.shared.image(for: job.imageURL)
        }
        guard let image = loaded else { return nil }
        return autoreleasepool {
            image.aspectFillResized(to: size, displayScale: scale)
        }
    }
}

private extension UIImage {
    /// Runs off the main thread, so the bitmap scale comes from the caller, not the renderer's default.
    func aspectFillResized(to targetSize: CGSize, displayScale: CGFloat) -> UIImage {
        guard targetSize.width > 0, targetSize.height > 0, size.width > 0, size.height > 0 else {
            return self
        }

        let widthScale = targetSize.width / size.width
        let heightScale = targetSize.height / size.height
        let scale = max(widthScale, heightScale)
        let scaledSize = CGSize(width: size.width * scale, height: size.height * scale)
        let drawRect = CGRect(
            x: (targetSize.width - scaledSize.width) / 2,
            y: (targetSize.height - scaledSize.height) / 2,
            width: scaledSize.width,
            height: scaledSize.height
        )

        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = displayScale
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            draw(in: drawRect)
        }
    }
}

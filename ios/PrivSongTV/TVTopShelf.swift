import CryptoKit
import SwiftUI
import TVServices
import UIKit

extension AppStore {
    /// The song a card on the home screen stands for and the list to play it in, 每日推荐. The card may be one of
    /// yesterday's picks, which is then played ahead of today's.
    func topShelfPlayback(for link: TopShelfLink) -> (song: AudioItem, songs: [AudioItem])? {
        let list = dailyRecommendedSongs
        if let song = list.first(where: { $0.id == link.songId }) { return (song, list) }
        return songs.first { $0.id == link.songId }.map { ($0, [$0] + list) }
    }
}

/// Keeps what the home screen shows in step with 每日推荐, for as long as the app runs.
@MainActor
final class TopShelfPublisher {
    /// A look at the picks rather than all 50 of them: three fit on the screen.
    private static let songLimit = 6

    private struct Card {
        let song: AudioItem
        let artwork: AuthenticatedURL?
    }

    private let store: AppStore
    private let storage: TopShelfStorage
    private var accountId: String?
    private var publishing: Task<Void, Never>?

    /// Nil when the app's signature doesn't let it share anything with the extension.
    init?(store: AppStore) {
        guard let storage = TopShelfStorage.shared else { return nil }
        self.store = store
        self.storage = storage
        accountId = store.session?.account.id
        if accountId == nil { clear() }
        observe()
    }

    /// Registers again on each change: `onChange` fires once.
    private func observe() {
        let (accountId, cards) = withObservationTracking {
            (store.session?.account.id, currentCards())
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        publishing?.cancel()
        if self.accountId != accountId {
            self.accountId = accountId
            clear()
        }
        // Nothing yet while the library loads: what was there the last time stays until then.
        guard !cards.isEmpty else { return }
        publishing = Task { [weak self] in
            // Loading changes the list several times over.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await self?.publish(cards)
        }
    }

    private func currentCards() -> [Card] {
        let songs = Array(store.dailyRecommendedSongs.lazy.filter { $0.isMissing != true }.prefix(Self.songLimit))
        return songs.map { Card(song: $0, artwork: store.imageURL(for: $0)) }
    }

    private func publish(_ cards: [Card]) async {
        let artworks = Set(cards.compactMap(\.artwork))
        var covers: [AuthenticatedURL: String] = [:]
        await withTaskGroup(of: (AuthenticatedURL, String?).self) { group in
            for artwork in artworks { group.addTask { (artwork, await self.cover(artwork)) } }
            for await (artwork, name) in group { covers[artwork] = name }
        }
        guard !Task.isCancelled else { return }
        let snapshot = TopShelfSnapshot(songs: cards.map { card in
            let cover = card.artwork.flatMap { covers[$0] } ?? placeholder()
            return TopShelfSnapshot.Song(id: card.song.id, title: card.song.name, cover: cover)
        })
        guard snapshot != storage.load() else { return }
        do {
            try storage.save(snapshot)
            TVTopShelfContentProvider.topShelfContentDidChange()
        } catch {
            print("[TopShelf] Failed to save: \(error.localizedDescription)")
        }
    }

    private func clear() {
        storage.clear()
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    // MARK: Covers

    /// The cover's file in the shared folder, made from the app's own copy. Written here on the main actor, where
    /// signing out cancels it, so that none of an account's covers come back after that.
    private func cover(_ artwork: AuthenticatedURL) async -> String? {
        let key = "\(artwork.artworkCacheScope ?? "")\n\(artwork.url.absoluteString)"
        let name = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".jpg"
        if storage.hasCover(name) { return name }
        guard let image = await ArtworkLoader.shared.image(for: artwork) else { return nil }
        let data = await Task.detached(priority: .utility) { Self.squareJPEG(image) }.value
        guard let data, !Task.isCancelled else { return nil }
        return save(data, as: name)
    }

    /// What the app shows for a song without a cover.
    private func placeholder() -> String {
        let name = "placeholder.jpg"
        if storage.hasCover(name) { return name }
        let side = CGFloat(ArtworkPixelSize.cover)
        let cover = ArtworkView(url: nil, cornerRadius: 0).frame(width: side, height: side).background(.white)
        if let data = ImageRenderer(content: cover).uiImage?.jpegData(compressionQuality: 0.9) { _ = save(data, as: name) }
        return name
    }

    private func save(_ data: Data, as name: String) -> String? {
        do {
            try storage.saveCover(data, name: name)
            return name
        } catch {
            print("[TopShelf] Failed to save a cover: \(error.localizedDescription)")
            return nil
        }
    }

    /// The middle of the cover, as the app shows it: the system would stretch or frame one that isn't square.
    private nonisolated static func squareJPEG(_ image: UIImage) -> Data? {
        let side = min(image.size.width, image.size.height)
        guard side > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
            .jpegData(withCompressionQuality: 0.9) { _ in
                image.draw(at: CGPoint(x: (side - image.size.width) / 2, y: (side - image.size.height) / 2))
            }
    }

    // MARK: Settings

    /// Shown in 设置. Signed by whoever installs it, the app may have lost the extension or the folder they share, and
    /// the home screen gives no reason for showing the static image.
    static let problem: String? = {
        let plugIns = Bundle.main.builtInPlugInsURL.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
        if !plugIns.contains(where: { $0.hasSuffix(".appex") }) { return "主屏幕推荐不可用：安装时去掉了扩展" }
        return TopShelfStorage.shared == nil ? "主屏幕推荐不可用：签名没有 App Group 权限" : nil
    }()
}

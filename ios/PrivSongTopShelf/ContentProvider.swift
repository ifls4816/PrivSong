@preconcurrency import TVServices

/// A row of covers on the home screen, each playing its song. With nothing to show the system falls back to the
/// static image.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping @Sendable ((any TVTopShelfContent)?) -> Void) {
        completionHandler(Self.content())
    }

    private static func content() -> TVTopShelfSectionedContent? {
        guard let storage = TopShelfStorage.shared, let snapshot = storage.load(), !snapshot.songs.isEmpty else { return nil }
        let row = TVTopShelfItemCollection(items: snapshot.songs.map { item(for: $0, cover: storage.coverURL($0.cover)) })
        row.title = TopShelfSnapshot.title
        return TVTopShelfSectionedContent(sections: [row])
    }

    private static func item(for song: TopShelfSnapshot.Song, cover: URL) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: song.id)
        item.title = song.title
        item.imageShape = .square
        item.setImageURL(cover, for: .screenScale1x)
        item.setImageURL(cover, for: .screenScale2x)
        if let url = TopShelfLink(songId: song.id).url {
            item.displayAction = TVTopShelfAction(url: url)
            item.playAction = TVTopShelfAction(url: url)
        }
        return item
    }
}

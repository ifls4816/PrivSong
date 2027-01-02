@preconcurrency import TVServices

/// Rows of covers on the home screen, each playing its song. With nothing to show the system falls back to the
/// static image.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping @Sendable ((any TVTopShelfContent)?) -> Void) {
        completionHandler(Self.content())
    }

    private static func content() -> TVTopShelfSectionedContent? {
        guard let storage = TopShelfStorage.shared, let snapshot = storage.load(), !snapshot.sections.isEmpty else { return nil }
        return TVTopShelfSectionedContent(sections: snapshot.sections.map { section in
            let collection = TVTopShelfItemCollection(items: section.songs.map { song in
                item(for: song, in: section.kind, cover: storage.coverURL(song.cover))
            })
            collection.title = section.kind.title
            return collection
        })
    }

    private static func item(for song: TopShelfSnapshot.Song, in section: TopShelfSection, cover: URL) -> TVTopShelfSectionedItem {
        // A song may be in more than one row.
        let item = TVTopShelfSectionedItem(identifier: "\(section.rawValue).\(song.id)")
        item.title = song.title
        item.imageShape = .square
        item.setImageURL(cover, for: .screenScale1x)
        item.setImageURL(cover, for: .screenScale2x)
        if let url = TopShelfLink(section: section, songId: song.id).url {
            item.displayAction = TVTopShelfAction(url: url)
            item.playAction = TVTopShelfAction(url: url)
        }
        return item
    }
}

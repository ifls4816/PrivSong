import Foundation
import XCTest
@testable import PrivSong

/// What the Apple TV app leaves for its Top Shelf extension, and the addresses the home screen opens it with.
final class TopShelfTests: XCTestCase {
    private func makeStorage() -> TopShelfStorage {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TopShelfTests-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return TopShelfStorage(directory: directory)
    }

    private func snapshot(_ covers: String...) -> TopShelfSnapshot {
        TopShelfSnapshot(sections: [TopShelfSnapshot.Section(
            kind: .recent, songs: covers.map { TopShelfSnapshot.Song(id: "song-\($0)", title: "霓虹", cover: $0) }
        )])
    }

    func testLinksKeepTheSongAndItsRow() throws {
        for id in ["237482993fb1e46d81e9903f8b6db744", "a b&c=d/霓虹+?#%"] {
            let link = TopShelfLink(section: .daily, songId: id)
            XCTAssertEqual(TopShelfLink(try XCTUnwrap(link.url)), link)
        }
        for address in ["privsong://play", "privsong://play?from=recent", "privsong://play?from=recent&song=",
                        "privsong://play?from=elsewhere&song=1", "privsong://other?from=recent&song=1",
                        "https://play?from=recent&song=1"] {
            XCTAssertNil(TopShelfLink(try XCTUnwrap(URL(string: address))), address)
        }
    }

    func testStorageKeepsTheCoversOfTheLastTwoSnapshots() throws {
        let storage = makeStorage()
        XCTAssertNil(storage.load())
        for name in ["a.jpg", "b.jpg", "c.jpg"] {
            XCTAssertFalse(storage.hasCover(name))
            try storage.saveCover(Data(name.utf8), name: name)
        }
        try storage.save(snapshot("a.jpg", "b.jpg"))
        XCTAssertEqual(storage.load(), snapshot("a.jpg", "b.jpg"))
        XCTAssertFalse(storage.hasCover("c.jpg"), "Nothing shows it")

        try storage.save(snapshot("b.jpg"))
        XCTAssertTrue(storage.hasCover("a.jpg"), "The home screen may still show it")
        try storage.save(snapshot("b.jpg"))
        XCTAssertFalse(storage.hasCover("a.jpg"))
        XCTAssertTrue(storage.hasCover("b.jpg"))

        storage.clear()
        XCTAssertNil(storage.load())
        XCTAssertFalse(storage.hasCover("b.jpg"))
    }

    /// Whoever installs the app signs it, with a group under another name.
    func testTakesTheGroupItWasSignedWith() {
        let own = TopShelfAppGroup.identifier
        XCTAssertEqual(TopShelfAppGroup.candidates(granted: []), [own])
        XCTAssertEqual(
            TopShelfAppGroup.candidates(granted: ["group.another", own + ".TEAM123456", own]),
            [own, own + ".TEAM123456", "group.another"]
        )

        let profile = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Entitlements</key><dict>
        <key>com.apple.security.application-groups</key><array><string>\(own).TEAM123456</string></array>
        </dict></dict></plist>
        """
        let signed: Data = Data([0x30, 0x82, 0xFF, 0x00]) + Data(profile.utf8) + Data([0x00, 0xA0, 0x82])
        XCTAssertEqual(TopShelfAppGroup.groups(inProfile: signed), [own + ".TEAM123456"])
        XCTAssertEqual(TopShelfAppGroup.groups(inProfile: Data("no profile".utf8)), [])
    }
}

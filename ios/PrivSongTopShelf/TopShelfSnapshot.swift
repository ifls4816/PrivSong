import Foundation

/// The rows of the Top Shelf, in the order they show.
enum TopShelfSection: String, Codable, CaseIterable, Sendable {
    case recent, daily, added

    var title: String {
        switch self {
        case .recent: "最近播放"
        case .daily: "每日推荐"
        case .added: "最近添加"
        }
    }
}

/// What the home screen shows above the apps while 私音 has the focus. The app writes it; the Top Shelf extension,
/// a process of its own that knows neither the library nor the login, only reads it.
struct TopShelfSnapshot: Codable, Equatable, Sendable {
    struct Song: Codable, Equatable, Sendable {
        let id: String
        let title: String
        /// A file in `TopShelfStorage`. The system loads covers itself and can't sign in to the server for them.
        let cover: String
    }

    struct Section: Codable, Equatable, Sendable {
        let kind: TopShelfSection
        let songs: [Song]
    }

    let sections: [Section]

    fileprivate var covers: Set<String> { Set(sections.flatMap(\.songs).map(\.cover)) }
}

/// The address a card opens the app with: `privsong://play?from=recent&song=<id>`.
struct TopShelfLink: Equatable, Sendable {
    let section: TopShelfSection
    let songId: String

    init(section: TopShelfSection, songId: String) {
        self.section = section
        self.songId = songId
    }

    init?(_ url: URL) {
        guard url.scheme == "privsong", url.host() == "play",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let section = items.first(where: { $0.name == "from" })?.value.flatMap(TopShelfSection.init(rawValue:)),
              let songId = items.first(where: { $0.name == "song" })?.value, !songId.isEmpty else { return nil }
        self.init(section: section, songId: songId)
    }

    var url: URL? {
        var components = URLComponents()
        components.scheme = "privsong"
        components.host = "play"
        components.queryItems = [
            URLQueryItem(name: "from", value: section.rawValue), URLQueryItem(name: "song", value: songId)
        ]
        return components.url
    }
}

/// The snapshot and its covers, in the folder the app and the extension share.
struct TopShelfStorage: Sendable {
    let directory: URL

    /// Nil when the app was signed without an App Group. The home screen then keeps the static image.
    static let shared = TopShelfAppGroup.container.map {
        // The only part of the shared container tvOS lets an app write to, and it may empty it.
        TopShelfStorage(directory: $0.appending(path: "Library/Caches/PrivSongTopShelf", directoryHint: .isDirectory))
    }

    private var file: URL { directory.appending(path: "snapshot.json") }

    func coverURL(_ name: String) -> URL { directory.appending(path: name) }

    func hasCover(_ name: String) -> Bool { FileManager.default.fileExists(atPath: coverURL(name).path) }

    func saveCover(_ data: Data, name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: coverURL(name), options: .atomic)
    }

    func load() -> TopShelfSnapshot? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(TopShelfSnapshot.self, from: $0) }
    }

    /// Deletes the covers that neither this snapshot nor the one before uses, which the home screen may still show.
    func save(_ snapshot: TopShelfSnapshot) throws {
        let kept = snapshot.covers.union(load()?.covers ?? [])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "jpg" && !kept.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func clear() { try? FileManager.default.removeItem(at: directory) }
}

/// The App Group of the app and the extension. The packages are signed by whoever installs them, and the tools for
/// that can't use a group of another team: AltStore adds its team to the name, others grant one of their own.
enum TopShelfAppGroup {
    static let identifier = "group.local.ifls.PrivSong.tv"

    static var container: URL? {
        // The extension is in PrivSongTV.app/PlugIns. Both go by the app's signature, to arrive at the same group.
        let bundle = Bundle.main.bundleURL
        let app = bundle.pathExtension == "appex" ? bundle.deletingLastPathComponent().deletingLastPathComponent() : bundle
        let recorded = Bundle(url: app)?.infoDictionary?["ALTAppGroups"] as? [String] ?? []
        let profile = (try? Data(contentsOf: app.appending(path: "embedded.mobileprovision"))).map { groups(inProfile: $0) } ?? []
        return candidates(granted: recorded + profile).lazy
            .compactMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }.first
    }

    /// The groups to try, those named after ours first.
    static func candidates(granted: [String]) -> [String] {
        let others = Set(granted).subtracting([identifier]).sorted()
        return [identifier] + others.filter { $0.hasPrefix(identifier) } + others.filter { !$0.hasPrefix(identifier) }
    }

    /// The groups a provisioning profile grants: a property list inside a signed message.
    static func groups(inProfile data: Data) -> [String] {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let profile = try? PropertyListSerialization.propertyList(
                from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil
              ) as? [String: Any],
              let entitlements = profile["Entitlements"] as? [String: Any] else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }
}

import Foundation
import Security

// MARK: - Keychain

/// One generic-password item in the Keychain, readable after the first unlock and kept on this
/// device only. Holds the Emby access token and the NetEase login.
struct KeychainItem: Sendable {
    let service: String
    let account: String

    func read() throws -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data else { throw KeychainError(status: errSecDecode) }
        return data
    }

    func write(_ data: Data) throws {
        let updateStatus = SecItemUpdate(
            baseQuery as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else { throw KeychainError(status: updateStatus) }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
    }

    func delete() throws {
        try Self.delete(matching: baseQuery)
    }

    /// Deletes every item of `service`, whatever its account.
    static func deleteAll(service: String) throws {
        try delete(matching: [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ])
    }

    private static func delete(matching query: [String: Any]) throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

struct KeychainError: LocalizedError, Equatable {
    let status: OSStatus

    var errorDescription: String? {
        "Keychain operation failed with status \(status)."
    }
}

// MARK: - Session

/// The signed-in session, kept between launches: the address, user and server Id in
/// UserDefaults, the access token in the Keychain.
struct SessionVault {
    private static let sessionKey = "EmbySession"
    private static let tokenService = "PrivSong.EmbySession"
    /// `[address account ID: server Id]`, the server Ids seen so far.
    private static let serverIdsKey = "EmbyServerIds"

    let defaults: UserDefaults

    func save(_ session: ServerSession) {
        do {
            try tokenItem(serverURL: session.serverURL, userId: session.userId)
                .write(Data(session.accessToken.utf8))
            let metadata = try JSONEncoder().encode(StoredSession(session: session))
            defaults.set(metadata, forKey: Self.sessionKey)
        } catch {
            defaults.removeObject(forKey: Self.sessionKey)
            print("[AppStore] Failed to persist session securely: \(error.localizedDescription)")
        }
    }

    /// The saved session, or nil when there's none or its token is gone.
    func restore() -> ServerSession? {
        guard let data = defaults.data(forKey: Self.sessionKey) else { return nil }
        let decoder = JSONDecoder()
        // The earliest versions saved the whole session, token included, in UserDefaults.
        if let legacySession = try? decoder.decode(ServerSession.self, from: data) {
            save(legacySession)
            return legacySession
        }
        guard let metadata = try? decoder.decode(StoredSession.self, from: data) else { return nil }
        do {
            guard let tokenData = try tokenItem(serverURL: metadata.serverURL, userId: metadata.userId).read() else {
                defaults.removeObject(forKey: Self.sessionKey)
                return nil
            }
            guard let token = String(data: tokenData, encoding: .utf8) else {
                throw KeychainError(status: errSecDecode)
            }
            guard !token.isEmpty else {
                defaults.removeObject(forKey: Self.sessionKey)
                return nil
            }
            return metadata.session(accessToken: token)
        } catch {
            print("[AppStore] Failed to restore session token: \(error.localizedDescription)")
            return nil
        }
    }

    /// Saves the server Id learned after launch with the saved session, so the next launch keys
    /// the account by it. Leaves a different saved session alone.
    func saveServerId(of session: ServerSession) {
        guard let data = defaults.data(forKey: Self.sessionKey),
              let stored = try? JSONDecoder().decode(StoredSession.self, from: data),
              stored.serverURL == session.serverURL, stored.userId == session.userId,
              let updated = try? JSONEncoder().encode(StoredSession(session: session)) else { return }
        defaults.set(updated, forKey: Self.sessionKey)
    }

    /// The server Id last seen for an address and user, for a sign-in when the server doesn't
    /// answer the Id request: without it, a passing failure would switch to the address-keyed
    /// account and hide the account's data.
    func knownServerId(for addressAccount: AccountStorage) -> String? {
        (defaults.dictionary(forKey: Self.serverIdsKey) as? [String: String])?[addressAccount.id]
    }

    func rememberServerId(_ serverId: String, for addressAccount: AccountStorage) {
        var known = defaults.dictionary(forKey: Self.serverIdsKey) as? [String: String] ?? [:]
        guard known[addressAccount.id] != serverId else { return }
        known[addressAccount.id] = serverId
        defaults.set(known, forKey: Self.serverIdsKey)
    }

    func clear() {
        defaults.removeObject(forKey: Self.sessionKey)
        do {
            try KeychainItem.deleteAll(service: Self.tokenService)
        } catch {
            print("[AppStore] Failed to clear session token: \(error.localizedDescription)")
        }
    }

    /// Tokens stay filed under the address they were issued for.
    private func tokenItem(serverURL: URL, userId: String) -> KeychainItem {
        KeychainItem(service: Self.tokenService, account: "\(serverURL.absoluteString)#\(userId)")
    }
}

/// `ServerSession` as saved in UserDefaults: everything but the token.
private struct StoredSession: Codable {
    let serverURL: URL
    let userId: String
    let username: String
    /// Missing in sessions saved before accounts were keyed by server Id.
    let serverId: String?
    /// Missing in sessions saved before there was a choice: those are Emby's.
    let kind: ServerKind?

    init(session: ServerSession) {
        serverURL = session.serverURL
        userId = session.userId
        username = session.username
        serverId = session.serverId
        kind = session.kind
    }

    func session(accessToken: String) -> ServerSession {
        ServerSession(
            serverURL: serverURL,
            userId: userId,
            username: username,
            accessToken: accessToken,
            serverId: serverId,
            kind: kind ?? .emby
        )
    }
}

// MARK: - Per-account settings

/// What this device keeps per account in UserDefaults, under "<name>.<account ID>" keys.
struct AccountPreferences {
    enum Key: String, CaseIterable {
        case favoriteSongIds = "FavoriteSongIds"
        case recentSongIds = "RecentSongIds"
        case recentSearches = "RecentSearches"
        case unfinishedPlaylistWrites = "UnfinishedPlaylistWrites"
        case playlistOrder = "PlaylistOrder"
        /// What the server turned out not to offer.
        case missingFeatures = "MissingFeatures"
    }

    let defaults: UserDefaults
    let account: AccountStorage

    func strings(_ key: Key) -> [String] {
        defaults.stringArray(forKey: name(key)) ?? []
    }

    func set(_ values: [String], for key: Key) {
        defaults.set(values, forKey: name(key))
    }

    func hasValue(_ key: Key) -> Bool {
        defaults.object(forKey: name(key)) != nil
    }

    /// Forgets everything kept for the account (on sign-out).
    func removeAll() {
        for key in Key.allCases {
            defaults.removeObject(forKey: name(key))
        }
    }

    /// Moves `previous`'s values here, keeping any this account has itself: for when the
    /// account's key changes.
    func adopt(from previous: AccountStorage) {
        guard previous != account else { return }
        let old = AccountPreferences(defaults: defaults, account: previous)
        for key in Key.allCases where !hasValue(key) {
            if let value = defaults.object(forKey: old.name(key)) {
                defaults.set(value, forKey: name(key))
            }
        }
        old.removeAll()
    }

    /// Moves values saved before settings were per account, under the bare name, to this account.
    func adoptUnscopedValues(_ keys: [Key]) {
        for key in keys {
            if !hasValue(key), let values = defaults.stringArray(forKey: key.rawValue) {
                set(values, for: key)
            }
            defaults.removeObject(forKey: key.rawValue)
        }
    }

    func name(_ key: Key) -> String {
        "\(key.rawValue).\(account.id)"
    }
}

// MARK: - Server identity

/// Asks an Emby server for its own Id. `/System/Info/Public` answers without a sign-in, and the
/// Id is the same whichever address (IP, domain, port) the server is reached at.
enum EmbyServerIdentity {
    /// The server's Id, or nil when it doesn't answer in time or sends none.
    static func fetchServerId(
        at serverURL: URL,
        session: URLSession,
        timeout: TimeInterval = 5
    ) async -> String? {
        var request = URLRequest(
            url: serverURL.appending(path: "System/Info/Public"),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode) else { return nil }
            let id = try JSONDecoder().decode(PublicInfo.self, from: data).id?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return id.isEmpty ? nil : id
        } catch {
            return nil
        }
    }

    private struct PublicInfo: Decodable {
        let id: String?

        enum CodingKeys: String, CodingKey {
            case id = "Id"
        }
    }
}

import CommonCrypto
import CryptoKit
import Foundation
import Security

// NetEase Cloud Music has no public API. The requests here follow the community SDK
// NeteaseCloudMusicApi 4.34.1 (util/crypto.js and util/request.js) and the calls a desktop demo
// verified against a real account: which endpoints, which encryption, which parameters.

// MARK: - Sources and tracks

/// Where a NetEase track came from. NetEase grants playback per entry point ("scene"), so the
/// stream request has to name the one the track was listed in.
enum NeteaseSource: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case daily
    case radar
    case likes

    var id: String { rawValue }

    /// The `trialMode` scene the official clients send when playing from this entry point.
    var trialMode: Int {
        switch self {
        case .daily: return 35
        case .radar: return 37
        case .likes: return 43
        }
    }

    var title: String {
        switch self {
        case .daily: return "每日推荐"
        case .radar: return "私人雷达"
        case .likes: return "我喜欢的"
        }
    }
}

/// The NetEase part of a track. Stored on `AudioItem` so NetEase songs travel through the
/// same queue, rows and persistence as library songs.
struct NeteaseTrack: Codable, Hashable, Sendable {
    let songId: String
    let source: NeteaseSource
    let coverURL: URL?
    let isVIP: Bool
    /// Bitrate of the stream songs are requested at (`NeteaseStreamLevel.preferred`), in bits per
    /// second. Missing in queues saved before it was added.
    var bitrate: Int?

    func artworkURL(size: Int) -> AuthenticatedURL? {
        guard let coverURL,
              var components = URLComponents(url: coverURL, resolvingAgainstBaseURL: false) else { return nil }
        var query = components.queryItems ?? []
        query.removeAll { $0.name == "param" }
        query.append(URLQueryItem(name: "param", value: "\(size)y\(size)"))
        components.queryItems = query
        return components.url.map { AuthenticatedURL(url: $0, artworkCacheScope: "netease") }
    }
}

extension AudioItem {
    static let neteaseIDPrefix = "netease:"

    /// A NetEase song as a queue item. The `netease:` prefix keeps its ID apart from Emby IDs.
    init(netease song: NeteaseSongDTO, source: NeteaseSource) {
        let album = song.albumInfo
        id = Self.neteaseIDPrefix + String(song.id)
        name = song.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyNetease ?? "未知歌曲"
        self.album = album?.name?.nonEmptyNetease
        albumId = nil
        albumPrimaryImageTag = nil
        artists = song.artistNames
        albumArtist = song.artistNames.first
        parentId = nil
        primaryImageItemId = nil
        type = "Audio"
        mediaType = "Audio"
        container = nil
        bitrate = nil
        mediaSources = nil
        isFolder = false
        runTimeTicks = song.durationMs > 0 ? song.durationMs * 10_000 : nil
        indexNumber = nil
        parentIndexNumber = nil
        sortName = nil
        productionYear = nil
        imageTags = nil
        dateCreated = nil
        userData = nil
        netease = NeteaseTrack(
            songId: String(song.id),
            source: source,
            coverURL: album?.picUrl.flatMap(URL.init(string:)),
            isVIP: song.isVIP,
            bitrate: song.streamBitrate
        )
    }
}

private extension String {
    var nonEmptyNetease: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Stream quality

/// The MP3 qualities songs are requested at. There is no 256 kbps level: asking for 256 kbps gets 192.
enum NeteaseStreamLevel: String, Sendable {
    /// 标准
    case standard
    /// 极高
    case exhigh

    /// The quality songs are requested at: 极高, the best NetEase streams without VIP. A song kept
    /// only at a lower bitrate comes back at that bitrate.
    static let preferred = NeteaseStreamLevel.exhigh

    var maxBitrate: Int {
        switch self {
        case .standard: return 128_000
        case .exhigh: return 320_000
        }
    }
}

// MARK: - Playback result

/// What NetEase allows for one stream request, classified the way the demo does.
struct NeteasePlayback: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A full-length stream, including one NetEase grants only for this entry point (e.g. daily
        /// VIP tracks).
        case full
        /// A preview clip.
        case trial
        /// No playable stream.
        case unavailable
    }

    let kind: Kind
    let url: URL?
    /// Length of the returned stream, which is the clip length for previews.
    let duration: TimeInterval?

    static let unavailable = NeteasePlayback(kind: .unavailable, url: nil, duration: nil)

    static func classify(_ item: NeteaseSongURL?, songDurationMs: Int64) -> NeteasePlayback {
        guard let item,
              (item.code ?? 200) == 200,
              let rawURL = item.url,
              let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(),
              url.port == nil && isNeteaseMediaHost(host) || isTestServer(url) else {
            return .unavailable
        }

        let streamMs = item.time ?? 0
        // A stream more than 5 s shorter than the song is a clip even without `freeTrialInfo`.
        let isShortened = streamMs > 0 && songDurationMs > 0 && songDurationMs - streamMs > 5_000
        let kind: Kind = item.freeTrialInfo != nil || isShortened ? .trial : .full
        return NeteasePlayback(kind: kind, url: url, duration: streamMs > 0 ? TimeInterval(streamMs) / 1000 : nil)
    }

    private static func isTestServer(_ url: URL) -> Bool {
        guard let test = NeteaseClient.testOrigin.flatMap(URL.init(string:)) else { return false }
        return url.host == test.host && url.port == test.port
    }

    static func isNeteaseMediaHost(_ host: String) -> Bool {
        ["126.net", "127.net", "music.163.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

// MARK: - Errors

enum NeteaseError: LocalizedError, Equatable {
    case encryption
    /// NetEase said the login is no longer valid (code 301 or 401). The only error that signs out.
    case notSignedIn
    /// The account request came back without an account. Risk control and passing glitches
    /// answer like that too, so the login is kept.
    case accountUnavailable
    case missingLikes
    case invalidResponse
    case server(code: Int, message: String?)

    var errorDescription: String? {
        switch self {
        case .encryption:
            return "无法生成云音乐请求。"
        case .notSignedIn:
            return "云音乐登录已失效，请重新扫码登录。"
        case .missingLikes:
            return "未找到「我喜欢的」歌单，请重试或重新扫码登录。"
        case .accountUnavailable:
            return "暂时无法读取云音乐账号信息，请稍后重试。"
        case .invalidResponse:
            return "云音乐返回了无法识别的数据。"
        case .server(let code, let message):
            if let message, !message.isEmpty {
                return "云音乐返回错误 \(code)：\(message)"
            }
            return "云音乐返回错误 \(code)。"
        }
    }
}

// MARK: - Crypto

/// Request encryption used by NetEase's web (`weapi`) and desktop (`eapi`) clients.
enum NeteaseCrypto {
    private static let iv = Data("0102030405060708".utf8)
    private static let presetKey = Data("0CoJUm6Qyw8W8jud".utf8)
    private static let eapiKey = Data("e82ckenh8dichen8".utf8)
    private static let base62 = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    /// The weapi RSA public key (1024-bit, e = 65537) as PKCS#1 DER, the form SecKey imports.
    private static let publicKeyPKCS1 = "MIGJAoGBAOC1CfYlnfhkLbw1ZikBR33yJnfsFStf9orOYVu3tyUVKzqxeodq6opap20uQXYp7E7jQfVhNfzPaVKAEE4DEuy9qSVXyThwEUr2ydBcT38MNoW3pGvuJVkyV1zOELQk2BPP5IddPoIEe5fd71J0HVRrjiidxpNbPs4EYtsKIrjnAgMBAAE="

    struct WeapiPayload: Equatable, Sendable {
        let params: String
        let encSecKey: String
    }

    static func randomSecretKey() -> String {
        String((0..<16).map { _ in base62.randomElement() ?? "a" })
    }

    /// `params` is the JSON text AES-CBC encrypted twice (preset key, then a random key);
    /// `encSecKey` is that random key, reversed, under raw RSA.
    static func weapi(_ text: String, secretKey: String = randomSecretKey()) throws -> WeapiPayload {
        let inner = try aes(Data(text.utf8), key: presetKey, iv: iv).base64EncodedString()
        let params = try aes(Data(inner.utf8), key: Data(secretKey.utf8), iv: iv).base64EncodedString()
        let encSecKey = try rsaRawHex(Data(secretKey.utf8.reversed()))
        return WeapiPayload(params: params, encSecKey: encSecKey)
    }

    /// `path` is the `/api/...` path; the result is upper-case hex.
    static func eapi(path: String, text: String) throws -> String {
        let digest = md5Hex("nobody\(path)use\(text)md5forencrypt")
        let message = "\(path)-36cd479b6b5-\(text)-36cd479b6b5-\(digest)"
        return try aes(Data(message.utf8), key: eapiKey, iv: nil).neteaseHex(uppercase: true)
    }

    static func md5Hex(_ text: String) -> String {
        Data(Insecure.MD5.hash(data: Data(text.utf8))).neteaseHex(uppercase: false)
    }

    /// AES-128 with PKCS#7 padding: CBC when `iv` is given, ECB otherwise.
    static func aes(_ data: Data, key: Data, iv: Data?) throws -> Data {
        guard key.count == kCCKeySizeAES128 else { throw NeteaseError.encryption }
        let capacity = data.count + kCCBlockSizeAES128
        var output = Data(count: capacity)
        var outputLength = 0
        var options = CCOptions(kCCOptionPKCS7Padding)
        if iv == nil {
            options |= CCOptions(kCCOptionECBMode)
        }
        let ivData = iv ?? Data(count: kCCBlockSizeAES128)
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outputBytes in
            data.withUnsafeBytes { dataBytes in
                key.withUnsafeBytes { keyBytes in
                    ivData.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            options,
                            keyBytes.baseAddress, key.count,
                            iv == nil ? nil : ivBytes.baseAddress,
                            dataBytes.baseAddress, data.count,
                            outputBytes.baseAddress, capacity,
                            &outputLength
                        )
                    }
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess) else { throw NeteaseError.encryption }
        return output.prefix(outputLength)
    }

    /// Textbook RSA (no padding), hex encoded and left-padded to the key size.
    static func rsaRawHex(_ message: Data) throws -> String {
        guard let keyData = Data(base64Encoded: publicKeyPKCS1) else { throw NeteaseError.encryption }
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits as String: 1024
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(keyData as CFData, attributes as CFDictionary, &error) else {
            throw NeteaseError.encryption
        }
        let blockSize = SecKeyGetBlockSize(key)
        guard message.count <= blockSize else { throw NeteaseError.encryption }
        // Raw RSA takes a whole block; leading zeros leave the message's integer value unchanged.
        let block = Data(count: blockSize - message.count) + message
        guard let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, block as CFData, &error) as Data? else {
            throw NeteaseError.encryption
        }
        let hex = encrypted.neteaseHex(uppercase: false)
        return String(repeating: "0", count: max(0, blockSize * 2 - hex.count)) + hex
    }
}

extension Data {
    func neteaseHex(uppercase: Bool) -> String {
        let format = uppercase ? "%02X" : "%02x"
        return map { String(format: format, $0) }.joined()
    }
}

// MARK: - Request values

/// JSON request parameters. Sendable, unlike `[String: Any]`.
enum NeteaseJSON: Encodable, Sendable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral {
    case string(String)
    case int(Int64)
    case bool(Bool)
    case object([String: NeteaseJSON])

    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int64) { self = .int(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// Login cookies (`MUSIC_U`, `__csrf`, ...) as name/value pairs. Kept in the Keychain.
struct NeteaseCredentials: Codable, Equatable, Sendable {
    var cookies: [String: String]

    var musicU: String? {
        guard let value = cookies["MUSIC_U"], !value.isEmpty else { return nil }
        return value
    }

    var csrfToken: String {
        cookies["__csrf"] ?? ""
    }
}

/// Per-install identity cookies the official clients send. Generated once and kept.
struct NeteaseDevice: Codable, Equatable, Sendable {
    let deviceId: String
    let nuid: String
    let nnid: String
    let wnmcid: String
    let nmtid: String

    static func generate(now: Date = Date()) -> NeteaseDevice {
        let milliseconds = String(Int64(now.timeIntervalSince1970 * 1000))
        let nuid = randomHex(byteCount: 32, uppercase: false)
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        let prefix = String((0..<6).map { _ in letters.randomElement() ?? "a" })
        return NeteaseDevice(
            deviceId: randomHex(byteCount: 26, uppercase: true),
            nuid: nuid,
            nnid: "\(nuid),\(milliseconds)",
            wnmcid: "\(prefix).\(milliseconds).01.0",
            nmtid: "00O" + randomHex(byteCount: 19, uppercase: false)
        )
    }

    private static func randomHex(byteCount: Int, uppercase: Bool) -> String {
        Data((0..<byteCount).map { _ in UInt8.random(in: .min ... .max) }).neteaseHex(uppercase: uppercase)
    }
}

// MARK: - Responses

/// Decodes an array, dropping elements that fail instead of failing the whole array.
struct NeteaseLossyArray<Element: Decodable>: Decodable {
    let elements: [Element]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var elements: [Element] = []
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                elements.append(element)
            } else {
                _ = try? container.decode(NeteaseSkippedValue.self)
            }
        }
        self.elements = elements
    }
}

extension NeteaseLossyArray: Sendable where Element: Sendable {}

private struct NeteaseSkippedValue: Decodable {
    init(from decoder: Decoder) throws {}
}

private extension KeyedDecodingContainer {
    func neteaseValue<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    /// NetEase sends some numbers as strings.
    func neteaseInt64(_ key: Key) -> Int64? {
        if let value = neteaseValue(Int64.self, key) { return value }
        if let value = neteaseValue(Double.self, key), value.isFinite { return Int64(value) }
        if let value = neteaseValue(String.self, key) { return Int64(value) }
        return nil
    }

    func neteaseInt(_ key: Key) -> Int? {
        neteaseInt64(key).map { Int(clamping: $0) }
    }

    func neteaseSongs(_ key: Key) -> [NeteaseSongDTO]? {
        neteaseValue(NeteaseLossyArray<NeteaseSongDTO>.self, key)?.elements
    }
}

struct NeteaseSongDTO: Decodable, Sendable {
    struct Artist: Decodable, Sendable {
        let name: String?
    }

    struct Album: Decodable, Sendable {
        let name: String?
        let picUrl: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = container.neteaseValue(String.self, .name)
            picUrl = container.neteaseValue(String.self, .picUrl)
        }

        private enum CodingKeys: String, CodingKey {
            case name, picUrl
        }
    }

    /// One of the qualities NetEase keeps for a song (`l` 标准, `m` 较高, `h` 极高).
    struct QualityTier: Decodable, Sendable {
        let br: Int?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            br = container.neteaseInt(.br)
        }

        private enum CodingKeys: String, CodingKey {
            case br
        }
    }

    struct Privilege: Decodable, Sendable {
        let fee: Int?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            fee = container.neteaseInt(.fee)
        }

        private enum CodingKeys: String, CodingKey {
            case fee
        }
    }

    let id: Int64
    let name: String?
    let ar: [Artist]?
    let artists: [Artist]?
    let al: Album?
    let album: Album?
    let dt: Int64?
    let duration: Int64?
    let fee: Int?
    let privilege: Privilege?
    let l: QualityTier?
    let m: QualityTier?
    let h: QualityTier?

    private enum CodingKeys: String, CodingKey {
        case id, name, ar, artists, al, album, dt, duration, fee, privilege, l, m, h
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = container.neteaseInt64(.id), id > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "Missing song ID")
        }
        self.id = id
        name = container.neteaseValue(String.self, .name)
        ar = container.neteaseValue(NeteaseLossyArray<Artist>.self, .ar)?.elements
        artists = container.neteaseValue(NeteaseLossyArray<Artist>.self, .artists)?.elements
        al = container.neteaseValue(Album.self, .al)
        album = container.neteaseValue(Album.self, .album)
        dt = container.neteaseInt64(.dt)
        duration = container.neteaseInt64(.duration)
        fee = container.neteaseInt(.fee)
        privilege = container.neteaseValue(Privilege.self, .privilege)
        l = container.neteaseValue(QualityTier.self, .l)
        m = container.neteaseValue(QualityTier.self, .m)
        h = container.neteaseValue(QualityTier.self, .h)
    }

    var artistNames: [String] {
        (ar ?? artists ?? []).compactMap { $0.name?.nonEmptyNetease }
    }

    var albumInfo: Album? {
        al ?? album
    }

    var durationMs: Int64 {
        dt ?? duration ?? 0
    }

    var isVIP: Bool {
        (fee ?? privilege?.fee) == 1
    }

    /// Bitrate of the stream requested at `NeteaseStreamLevel.preferred`: the best quality the
    /// song is kept at, up to that level's bitrate.
    var streamBitrate: Int? {
        let cap = NeteaseStreamLevel.preferred.maxBitrate
        return [l, m, h].compactMap { $0?.br }.filter { $0 > 0 }.map { min($0, cap) }.max()
    }
}

struct NeteaseSongURL: Decodable, Sendable {
    struct FreeTrialInfo: Decodable, Sendable {}

    let id: Int64
    let url: String?
    let code: Int?
    let time: Int64?
    let freeTrialInfo: FreeTrialInfo?

    private enum CodingKeys: String, CodingKey {
        case id, url, code, time, freeTrialInfo
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.neteaseInt64(.id) ?? 0
        url = container.neteaseValue(String.self, .url)
        code = container.neteaseInt(.code)
        time = container.neteaseInt64(.time)
        // Any object here, even an empty one, marks a preview clip.
        freeTrialInfo = container.neteaseValue(FreeTrialInfo.self, .freeTrialInfo)
    }
}

/// The fields every response shares.
private struct NeteaseEnvelope: Decodable {
    let code: Int?
    let message: String?

    private enum CodingKeys: String, CodingKey {
        case code, message, msg
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = container.neteaseInt(.code)
        message = container.neteaseValue(String.self, .message) ?? container.neteaseValue(String.self, .msg)
    }
}

private struct NeteaseDailyResponse: Decodable {
    struct Payload: Decodable {
        let dailySongs: [NeteaseSongDTO]?

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            dailySongs = container.neteaseSongs(.dailySongs)
        }

        private enum CodingKeys: String, CodingKey {
            case dailySongs
        }
    }

    let data: Payload?
    let recommend: [NeteaseSongDTO]?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        data = container.neteaseValue(Payload.self, .data)
        recommend = container.neteaseSongs(.recommend)
    }

    private enum CodingKeys: String, CodingKey {
        case data, recommend
    }
}

private struct NeteaseSongArrayResponse: Decodable {
    let songs: [NeteaseSongDTO]?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        songs = container.neteaseSongs(.data) ?? container.neteaseSongs(.songs)
    }

    private enum CodingKeys: String, CodingKey {
        case data, songs
    }
}

struct NeteasePlaylistDetail: Decodable, Sendable {
    let tracks: [NeteaseSongDTO]?
    let trackIds: [Int64]?

    private enum CodingKeys: String, CodingKey {
        case playlist
    }

    private enum PlaylistKeys: String, CodingKey {
        case tracks, trackIds
    }

    private struct TrackID: Decodable {
        let id: Int64

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard let id = container.neteaseInt64(.id) else {
                throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "Missing track ID")
            }
            self.id = id
        }

        private enum CodingKeys: String, CodingKey {
            case id
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let playlist = try? container.nestedContainer(keyedBy: PlaylistKeys.self, forKey: .playlist) {
            tracks = playlist.neteaseSongs(.tracks)
            trackIds = playlist.neteaseValue(NeteaseLossyArray<TrackID>.self, .trackIds)?.elements.map(\.id)
        } else {
            tracks = nil
            trackIds = nil
        }
    }
}

struct NeteaseProfile: Codable, Equatable, Sendable {
    let userId: Int64
    let nickname: String
    let avatarURL: URL?
}

private struct NeteaseAccountResponse: Decodable {
    let userId: Int64?
    let nickname: String?
    let avatarUrl: String?

    private enum CodingKeys: String, CodingKey {
        case profile, account
    }

    private enum ProfileKeys: String, CodingKey {
        case userId, nickname, avatarUrl
    }

    private enum AccountKeys: String, CodingKey {
        case id
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let profile = try? container.nestedContainer(keyedBy: ProfileKeys.self, forKey: .profile)
        let account = try? container.nestedContainer(keyedBy: AccountKeys.self, forKey: .account)
        userId = profile?.neteaseInt64(.userId) ?? account?.neteaseInt64(.id)
        nickname = profile?.neteaseValue(String.self, .nickname)
        avatarUrl = profile?.neteaseValue(String.self, .avatarUrl)
    }
}

struct NeteaseUserPlaylist: Decodable, Sendable {
    let id: Int64
    let specialType: Int?
    let ownerId: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, specialType, userId, creator
    }

    private enum CreatorKeys: String, CodingKey {
        case userId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = container.neteaseInt64(.id) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "Missing playlist ID")
        }
        self.id = id
        specialType = container.neteaseInt(.specialType)
        let creator = try? container.nestedContainer(keyedBy: CreatorKeys.self, forKey: .creator)
        ownerId = container.neteaseInt64(.userId) ?? creator?.neteaseInt64(.userId)
    }
}

private struct NeteaseUserPlaylistResponse: Decodable {
    let playlists: [NeteaseUserPlaylist]?

    private enum CodingKeys: String, CodingKey {
        case playlist
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        playlists = container.neteaseValue(NeteaseLossyArray<NeteaseUserPlaylist>.self, .playlist)?.elements
    }
}

private struct NeteaseLikeListResponse: Decodable {
    let ids: [String]?

    private enum CodingKeys: String, CodingKey {
        case ids
    }

    private struct LossyID: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Int64.self) {
                value = String(number)
            } else {
                value = try container.decode(String.self)
            }
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ids = container.neteaseValue(NeteaseLossyArray<LossyID>.self, .ids)?.elements.map(\.value)
    }
}

private struct NeteaseSongURLResponse: Decodable {
    let data: [NeteaseSongURL]?

    private enum CodingKeys: String, CodingKey {
        case data
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        data = container.neteaseValue(NeteaseLossyArray<NeteaseSongURL>.self, .data)?.elements
    }
}

private struct NeteaseQRKeyResponse: Decodable {
    let unikey: String?
}

struct NeteaseQRCheck: Sendable {
    let code: Int
    let nickname: String?
    let cookies: [String: String]
}

private struct NeteaseQRCheckResponse: Decodable {
    let nickname: String?

    private enum CodingKeys: String, CodingKey {
        case nickname
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nickname = container.neteaseValue(String.self, .nickname)
    }
}

private struct NeteaseLyricResponse: Decodable {
    let lyric: String?

    private enum CodingKeys: String, CodingKey {
        case lrc
    }

    private enum LyricKeys: String, CodingKey {
        case lyric
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let lrc = try? container.nestedContainer(keyedBy: LyricKeys.self, forKey: .lrc)
        lyric = lrc?.neteaseValue(String.self, .lyric)
    }
}

private struct NeteaseEmptyResponse: Decodable {}

// MARK: - Client

struct NeteaseClient: Sendable {
    struct Context: Sendable {
        var credentials: NeteaseCredentials
        var device: NeteaseDevice
    }

    enum Crypto: Sendable {
        case weapi
        case eapi
    }

    struct Reply<Body: Sendable>: Sendable {
        let body: Body
        let cookies: [String: String]
    }

    static let webOrigin = testOrigin ?? "https://music.163.com"
    static let eapiOrigin = testOrigin ?? "https://interfacepc.music.163.com"
    /// The mock server's NetEase, for the tests that drive the whole app.
    static let testOrigin: String? = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["PRIVSONG_TEST_NETEASE"]
        #else
        return nil
        #endif
    }()
    /// The official "私人雷达" playlist; NetEase fills it per account.
    static let radarPlaylistId: Int64 = 3_136_952_023
    private static let weapiUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 Edg/124.0.0.0"
    private static let eapiUserAgent = "NeteaseMusic 9.0.90/5038 (iPhone; iOS 16.2; zh_CN)"
    private static let clientOS = "pc"
    private static let clientAppVersion = "3.1.17.204416"
    private static let clientOSVersion = "Microsoft-Windows-10-Professional-build-19045-64bit"
    private static let clientChannel = "netease"
    /// Login checks report progress through these codes rather than failing.
    private static let progressCodes: Set<Int> = [800, 801, 802, 803]

    private let session: URLSession

    init(session: URLSession = NeteaseClient.makeSession()) {
        self.session = session
    }

    /// Cookies are set by hand on every request, so the session must neither add nor store any.
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        return URLSession(configuration: configuration)
    }

    // MARK: Endpoints

    func loginQRKey(context: Context) async throws -> String {
        let reply = try await send("/api/login/qrcode/unikey", ["type": 3], crypto: .eapi, context: context, as: NeteaseQRKeyResponse.self)
        guard let key = reply.body.unikey, !key.isEmpty else { throw NeteaseError.invalidResponse }
        return key
    }

    func checkLoginQR(key: String, context: Context) async throws -> NeteaseQRCheck {
        let reply = try await sendRaw(
            "/api/login/qrcode/client/login",
            ["key": .string(key), "type": 3],
            crypto: .eapi,
            context: context
        )
        let body = try? JSONDecoder().decode(NeteaseQRCheckResponse.self, from: reply.body.data)
        return NeteaseQRCheck(code: reply.body.code ?? 0, nickname: body?.nickname, cookies: reply.cookies)
    }

    /// The signed-in account. A reply without one throws `accountUnavailable`, not `notSignedIn`:
    /// only NetEase's explicit "not logged in" codes (see `sendRaw`) end the login.
    func account(context: Context) async throws -> NeteaseProfile {
        let reply = try await send("/api/nuser/account/get", [:], crypto: .weapi, context: context, as: NeteaseAccountResponse.self)
        guard let userId = reply.body.userId, userId > 0 else { throw NeteaseError.accountUnavailable }
        return NeteaseProfile(
            userId: userId,
            nickname: reply.body.nickname ?? "云音乐用户",
            avatarURL: reply.body.avatarUrl.flatMap(URL.init(string:))
        )
    }

    func dailySongs(context: Context) async throws -> [NeteaseSongDTO] {
        let reply = try await send("/api/v3/discovery/recommend/songs", ["ispush": false], crypto: .eapi, context: context, as: NeteaseDailyResponse.self)
        guard let songs = reply.body.data?.dailySongs ?? reply.body.recommend else { throw NeteaseError.invalidResponse }
        return songs
    }

    /// The playlist with its first `trackCount` tracks in full (NetEase caps how many it sends) and
    /// every track's ID.
    func playlistDetail(id: Int64, trackCount: Int = 100, trialMode: Int? = nil, context: Context) async throws -> NeteasePlaylistDetail {
        var params: [String: NeteaseJSON] = ["id": .int(id), "n": .int(Int64(trackCount)), "s": 0, "newStyle": true]
        if let trialMode {
            params["trialMode"] = .int(Int64(trialMode))
        }
        let reply = try await send("/api/v6/playlist/detail", params, crypto: .weapi, context: context, as: NeteasePlaylistDetail.self)
        guard reply.body.tracks != nil else { throw NeteaseError.invalidResponse }
        return reply.body
    }

    func userPlaylists(userId: Int64, context: Context) async throws -> [NeteaseUserPlaylist] {
        let reply = try await send(
            "/api/user/playlist",
            ["uid": .int(userId), "limit": 50, "offset": 0, "includeVideo": true],
            crypto: .weapi,
            context: context,
            as: NeteaseUserPlaylistResponse.self
        )
        guard let playlists = reply.body.playlists else { throw NeteaseError.invalidResponse }
        return playlists
    }

    func likedSongIds(userId: Int64, context: Context) async throws -> Set<String> {
        let reply = try await send("/api/song/like/get", ["uid": .int(userId)], crypto: .weapi, context: context, as: NeteaseLikeListResponse.self)
        guard let ids = reply.body.ids else { throw NeteaseError.invalidResponse }
        return Set(ids)
    }

    func setLiked(_ liked: Bool, songId: String, userId: Int64, context: Context) async throws {
        _ = try await send(
            "/api/song/like",
            ["userId": .int(userId), "trackId": .string(songId), "like": .bool(liked)],
            crypto: .weapi,
            context: context,
            as: NeteaseEmptyResponse.self
        )
    }

    func songDetails(ids: [Int64], context: Context) async throws -> [NeteaseSongDTO] {
        guard !ids.isEmpty else { return [] }
        let list = "[" + ids.map { "{\"id\":\($0)}" }.joined(separator: ",") + "]"
        let reply = try await send("/api/v3/song/detail", ["c": .string(list)], crypto: .weapi, context: context, as: NeteaseSongArrayResponse.self)
        guard let songs = reply.body.songs else { throw NeteaseError.invalidResponse }
        return songs
    }

    /// The MP3 stream at `level`. NetEase answers with a lower quality when the song or the
    /// account doesn't have that one.
    func songURL(
        songId: String,
        trialMode: Int,
        level: NeteaseStreamLevel = .preferred,
        context: Context
    ) async throws -> NeteaseSongURL? {
        let reply = try await send(
            "/api/song/enhance/player/url/v1",
            [
                "ids": .string("[\(songId)]"),
                "level": .string(level.rawValue),
                "encodeType": "mp3",
                "trialMode": .int(Int64(trialMode))
            ],
            crypto: .weapi,
            context: context,
            as: NeteaseSongURLResponse.self
        )
        guard let items = reply.body.data else { throw NeteaseError.invalidResponse }
        return items.first { String($0.id) == songId }
    }

    func lyrics(songId: String, context: Context) async throws -> String? {
        let reply = try await send(
            "/api/song/lyric",
            ["id": .string(songId), "tv": -1, "lv": -1, "rv": -1, "kv": -1, "_nmclfl": 1],
            crypto: .eapi,
            context: context,
            as: NeteaseLyricResponse.self
        )
        return reply.body.lyric
    }

    // MARK: Transport

    private struct RawBody: Sendable {
        let data: Data
        let code: Int?
    }

    private func send<Body: Decodable & Sendable>(
        _ path: String,
        _ params: [String: NeteaseJSON],
        crypto: Crypto,
        context: Context,
        as type: Body.Type
    ) async throws -> Reply<Body> {
        let reply = try await sendRaw(path, params, crypto: crypto, context: context)
        guard reply.body.code == nil || reply.body.code == 200 || Self.progressCodes.contains(reply.body.code ?? 0) else {
            let envelope = try? JSONDecoder().decode(NeteaseEnvelope.self, from: reply.body.data)
            throw NeteaseError.server(code: reply.body.code ?? 0, message: envelope?.message)
        }
        do {
            return Reply(body: try JSONDecoder().decode(Body.self, from: reply.body.data), cookies: reply.cookies)
        } catch {
            throw NeteaseError.invalidResponse
        }
    }

    static func loginExpired(status: Int, code: Int?) -> Bool {
        status == 401 || code == 301 || code == 401
    }

    private func sendRaw(
        _ path: String,
        _ params: [String: NeteaseJSON],
        crypto: Crypto,
        context: Context
    ) async throws -> Reply<RawBody> {
        let request = try Self.makeRequest(path: path, params: params, crypto: crypto, context: context)
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw NeteaseError.invalidResponse }
        let envelope = try? JSONDecoder().decode(NeteaseEnvelope.self, from: data)
        let code = envelope?.code
        if Self.loginExpired(status: response.statusCode, code: code) {
            throw NeteaseError.notSignedIn
        }
        guard (200..<300).contains(response.statusCode) || code != nil else {
            throw NeteaseError.server(code: response.statusCode, message: nil)
        }
        guard envelope != nil else { throw NeteaseError.invalidResponse }
        return Reply(body: RawBody(data: data, code: code), cookies: Self.cookies(from: response))
    }

    static func makeRequest(
        path: String,
        params: [String: NeteaseJSON],
        crypto: Crypto,
        context: Context,
        now: Date = Date()
    ) throws -> URLRequest {
        guard path.hasPrefix("/api/") else { throw NeteaseError.encryption }
        let endpoint = String(path.dropFirst("/api/".count))
        var data = params
        data["e_r"] = false
        let url: URL?
        let body: String
        var headers = ["Content-Type": "application/x-www-form-urlencoded"]

        switch crypto {
        case .weapi:
            data["csrf_token"] = .string(context.credentials.csrfToken)
            let payload = try NeteaseCrypto.weapi(try jsonText(data))
            url = URL(string: "\(webOrigin)/weapi/\(endpoint)")
            body = "params=\(formEncode(payload.params))&encSecKey=\(formEncode(payload.encSecKey))"
            headers["Referer"] = webOrigin
            headers["User-Agent"] = weapiUserAgent
            headers["Cookie"] = cookieHeader(weapiCookies(context))
        case .eapi:
            let header = eapiHeader(context, now: now)
            data["header"] = .object(header.mapValues(NeteaseJSON.string))
            let encrypted = try NeteaseCrypto.eapi(path: path, text: try jsonText(data))
            url = URL(string: "\(eapiOrigin)/eapi/\(endpoint)")
            body = "params=\(encrypted)"
            headers["User-Agent"] = eapiUserAgent
            headers["Cookie"] = cookieHeader(header)
        }

        guard let url else { throw NeteaseError.encryption }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        return request
    }

    static func jsonText(_ value: [String: NeteaseJSON]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let text = String(data: try encoder.encode(value), encoding: .utf8) else { throw NeteaseError.encryption }
        return text
    }

    /// The cookies the SDK adds to weapi requests on top of the login cookies.
    static func weapiCookies(_ context: Context) -> [String: String] {
        let device = context.device
        var cookies = context.credentials.cookies
        cookies["__remember_me"] = "true"
        cookies["ntes_kaola_ad"] = "1"
        cookies["_ntes_nuid"] = cookies["_ntes_nuid"] ?? device.nuid
        cookies["_ntes_nnid"] = cookies["_ntes_nnid"] ?? device.nnid
        cookies["WNMCID"] = cookies["WNMCID"] ?? device.wnmcid
        cookies["WEVNSM"] = cookies["WEVNSM"] ?? "1.0.0"
        cookies["osver"] = cookies["osver"] ?? clientOSVersion
        cookies["deviceId"] = cookies["deviceId"] ?? device.deviceId
        cookies["os"] = cookies["os"] ?? clientOS
        cookies["channel"] = cookies["channel"] ?? clientChannel
        cookies["appver"] = cookies["appver"] ?? clientAppVersion
        cookies["NMTID"] = cookies["NMTID"] ?? device.nmtid
        return cookies
    }

    /// eapi sends a fixed set of client fields, both as cookies and inside the encrypted body.
    static func eapiHeader(_ context: Context, now: Date) -> [String: String] {
        let cookies = weapiCookies(context)
        let milliseconds = Int64(now.timeIntervalSince1970 * 1000)
        var header: [String: String] = [
            "osver": cookies["osver"] ?? clientOSVersion,
            "deviceId": cookies["deviceId"] ?? context.device.deviceId,
            "os": cookies["os"] ?? clientOS,
            "appver": cookies["appver"] ?? clientAppVersion,
            "versioncode": "140",
            "mobilename": "",
            "buildver": String(milliseconds / 1000),
            "resolution": "1920x1080",
            "__csrf": context.credentials.csrfToken,
            "channel": cookies["channel"] ?? clientChannel,
            "requestId": "\(milliseconds)_\(String(format: "%04ld", Int.random(in: 0...999)))"
        ]
        if let musicU = context.credentials.musicU {
            header["MUSIC_U"] = musicU
        }
        if let nmtid = cookies["NMTID"] {
            header["NMTID"] = nmtid
        }
        return header
    }

    static func cookieHeader(_ cookies: [String: String]) -> String {
        cookies
            .sorted { $0.key < $1.key }
            .map { "\(uriComponentEncode($0.key))=\(uriComponentEncode($0.value))" }
            .joined(separator: "; ")
    }

    /// JavaScript's `encodeURIComponent`.
    static func uriComponentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: uriComponentAllowed) ?? value
    }

    /// `application/x-www-form-urlencoded`, as `URLSearchParams` writes it.
    static func formEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: formAllowed)?.replacingOccurrences(of: "%20", with: "+") ?? value
    }

    private static let uriComponentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
    )

    private static let formAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.*"
    )

    static func cookies(from response: HTTPURLResponse) -> [String: String] {
        guard let url = response.url else { return [:] }
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                fields[key] = value
            }
        }
        var cookies: [String: String] = [:]
        for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
            cookies[cookie.name] = cookie.value
        }
        return cookies
    }
}

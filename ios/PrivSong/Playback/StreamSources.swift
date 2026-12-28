import AVFoundation
import Foundation

/// How a track's stream sources are told apart and failed over. The sources come from
/// `MusicSource.playbackURLCandidates`, best first: the server's local address before its public
/// one, and at each the transcode (when the quality asks for one), then the original file, then its
/// download. Here: which server a URL talks to, whether a failure means that server couldn't be
/// reached at all, and which source a failure moves on to.
enum StreamSources {
    /// How a stream is served, for Emby's session reports.
    static func playbackReportMethod(for resource: AuthenticatedURL?) -> PlaybackReportMethod {
        resource?.isTranscode == true ? .transcode : .directStream
    }

    /// Scheme, host and port: which server a URL talks to.
    static func serverKey(_ url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(url.host()?.lowercased() ?? ""):\(port)"
    }

    /// A stream URL without its query, which changes with every attempt's play session id.
    static func candidateKey(_ resource: AuthenticatedURL) -> String {
        serverKey(resource.url) + resource.url.path()
    }

    /// Whether `resource` points at the server's local address (`localServerURL`) rather than the
    /// one signed in with.
    static func isLocal(_ resource: AuthenticatedURL, localServerURL: URL?, signedInServerURL: URL?) -> Bool {
        guard let localServerURL, let signedInServerURL else { return false }
        let server = serverKey(resource.url)
        return server == serverKey(localServerURL) && server != serverKey(signedInServerURL)
    }

    /// Where failover goes after the source at `failedIndex` of `candidates` failed: the next one,
    /// or with `skippingLocal` (the server stopped answering at its local address) the next one
    /// that isn't there, since its other URLs there would each time out in turn. `candidates.count`
    /// when no source is left.
    static func fallbackIndex(
        after failedIndex: Int,
        in candidates: [AuthenticatedURL],
        skippingLocal: Bool,
        localServerURL: URL?,
        signedInServerURL: URL?
    ) -> Int {
        var nextIndex = failedIndex + 1
        if skippingLocal {
            while nextIndex < candidates.count,
                  isLocal(candidates[nextIndex], localServerURL: localServerURL, signedInServerURL: signedInServerURL) {
                nextIndex += 1
            }
        }
        return nextIndex
    }

    /// Whether `error`, or an error it wraps, says the server couldn't be reached at all, as
    /// opposed to refusing this one URL.
    static func isConnectionFailure(_ error: Error?) -> Bool {
        let urlCodes: Set<URLError.Code> = [.cannotConnectToHost, .cannotFindHost, .timedOut, .networkConnectionLost]
        let posixCodes: Set<Int> = [
            Int(ECONNREFUSED), Int(ETIMEDOUT), Int(EHOSTUNREACH), Int(EHOSTDOWN), Int(ENETUNREACH)
        ]
        var current = error.map { $0 as NSError }
        for _ in 0..<5 {
            guard let nsError = current else { return false }
            if nsError.domain == NSURLErrorDomain, urlCodes.contains(URLError.Code(rawValue: nsError.code)) {
                return true
            }
            if nsError.domain == NSPOSIXErrorDomain, posixCodes.contains(nsError.code) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}

/// Stream URLs that already failed for the current song, so a reconnect carries on with the next
/// source instead of starting over at the one that failed.
struct FailedStreamSources {
    private var songId: String?
    private var keys: Set<String> = []

    /// `candidates` without the ones that already failed for `songId`, in their order; all of them
    /// again once every one has failed.
    func remaining(of candidates: [AuthenticatedURL], for songId: String) -> [AuthenticatedURL] {
        let failed = failedKeys(for: songId)
        let remaining = candidates.filter { !failed.contains(StreamSources.candidateKey($0)) }
        return remaining.isEmpty ? candidates : remaining
    }

    /// Whether `resource` already failed for `songId`.
    func contains(_ resource: AuthenticatedURL, for songId: String) -> Bool {
        failedKeys(for: songId).contains(StreamSources.candidateKey(resource))
    }

    /// Remembers that `resource` failed for `songId`. Another song's failures are forgotten.
    mutating func insert(_ resource: AuthenticatedURL, for songId: String) {
        var failed = failedKeys(for: songId)
        failed.insert(StreamSources.candidateKey(resource))
        self.songId = songId
        keys = failed
    }

    private func failedKeys(for songId: String) -> Set<String> {
        self.songId == songId ? keys : []
    }
}

extension AuthenticatedURL {
    var avAssetOptions: [String: Any]? {
        guard !httpHeaders.isEmpty else { return nil }
        // A cookie goes to its own host only, segments and all; as a plain header it would follow
        // a redirect to a cloud drive.
        var headers = httpHeaders
        guard let cookie = headers.removeValue(forKey: "Cookie"), let host = url.host() else {
            return ["AVURLAssetHTTPHeaderFieldsKey": headers]
        }
        let parts = cookie.split(separator: "=", maxSplits: 1).map(String.init)
        let cookies = parts.count == 2
            ? [HTTPCookie(properties: [.name: parts[0], .value: parts[1], .domain: host, .path: "/"])].compactMap { $0 }
            : []
        return [AVURLAssetHTTPCookiesKey: cookies, "AVURLAssetHTTPHeaderFieldsKey": headers]
    }

    /// Options for the asset that is actually played. Precise timing makes seeks in
    /// variable-bitrate files (FLAC, VBR MP3) land where the reported time says. Without it
    /// AVFoundation estimates the byte offset from the average bitrate, so after a seek the
    /// audio drifted away from the clock that drives the progress bar and lyrics.
    var playbackAssetOptions: [String: Any] {
        var options = avAssetOptions ?? [:]
        options[AVURLAssetPreferPreciseDurationAndTimingKey] = true
        return options
    }
}

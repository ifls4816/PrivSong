import Foundation

/// One playback report, captured when it was made.
struct PlaybackReport: Sendable {
    enum Kind: Sendable {
        case started
        /// The song really began to sound. Emby works that out from the others; fnOS wants this one.
        case heard
        case progress
        case stopped
    }

    let kind: Kind
    let item: AudioItem
    let session: ServerSession
    let playSessionId: String
    let playMethod: PlaybackReportMethod
    let position: TimeInterval
    let isPaused: Bool
}

/// Sends playback reports one at a time, in the order they were made. As separate tasks
/// they could arrive out of order (a progress report after the stop), and cancelling one in
/// flight lost it. Queued reports are never dropped, except that a progress report still
/// waiting is replaced by a newer one of the same play session.
@MainActor
final class PlaybackReportQueue {
    /// Delivers one report to the server. The server's own reports, unless a test hands in its own.
    typealias Deliver = @Sendable (PlaybackReport) async throws -> Void

    private let deliver: Deliver
    private var pending: [PlaybackReport] = []
    private var isSending = false
    /// A report the server turned down for its session's token (expired or revoked). Those used
    /// to be dropped without a word.
    var onUnauthorized: ((ServerSession) -> Void)?

    init(deliver: Deliver? = nil) {
        self.deliver = deliver ?? { report in
            try await MusicClient().send(report)
        }
    }

    func enqueue(_ report: PlaybackReport) {
        if report.kind == .progress,
           let last = pending.last,
           last.kind == .progress,
           last.playSessionId == report.playSessionId {
            pending[pending.count - 1] = report
        } else {
            pending.append(report)
        }
        guard !isSending else { return }
        isSending = true
        Task {
            while !self.pending.isEmpty {
                let report = self.pending.removeFirst()
                await self.send(report)
            }
            self.isSending = false
        }
    }

    private func send(_ report: PlaybackReport) async {
        do {
            try await deliver(report)
        } catch ServerError.unauthorized {
            print("[Player] The server turned down the playback report \(report.kind): the session's token isn't accepted")
            onUnauthorized?(report.session)
        } catch {
            print("[Player] Failed to report playback \(report.kind): \(error.localizedDescription)")
        }
    }
}

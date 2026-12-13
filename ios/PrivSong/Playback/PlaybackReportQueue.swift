import Foundation

/// One Emby playback report, captured when it was made.
struct PlaybackReport: Sendable {
    enum Kind: Sendable {
        case started
        case progress
        case stopped
    }

    let kind: Kind
    let item: EmbyAudioItem
    let session: EmbySession
    let playSessionId: String
    let playMethod: EmbyPlaybackReportMethod
    let position: TimeInterval
    let isPaused: Bool
}

/// Sends Emby playback reports one at a time, in the order they were made. As separate tasks
/// they could arrive out of order (a progress report after the stop), and cancelling one in
/// flight lost it. Queued reports are never dropped, except that a progress report still
/// waiting is replaced by a newer one of the same play session.
@MainActor
final class PlaybackReportQueue {
    /// Delivers one report to the server. Emby's session reports, unless a test hands in its own.
    typealias Deliver = @Sendable (PlaybackReport) async throws -> Void

    private let deliver: Deliver
    private var pending: [PlaybackReport] = []
    private var isSending = false
    /// A report the server turned down for its session's token (expired or revoked). Those used
    /// to be dropped without a word.
    var onUnauthorized: ((EmbySession) -> Void)?

    init(deliver: Deliver? = nil) {
        self.deliver = deliver ?? { report in
            try await PlaybackReportQueue.sendToEmby(report)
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
        } catch EmbyError.unauthorized {
            print("[Player] Emby turned down the playback report \(report.kind): the session's token isn't accepted")
            onUnauthorized?(report.session)
        } catch {
            print("[Player] Failed to report Emby playback \(report.kind): \(error.localizedDescription)")
        }
    }

    private nonisolated static func sendToEmby(_ report: PlaybackReport) async throws {
        let client = EmbyClient()
        switch report.kind {
        case .started:
            try await client.reportPlaybackStarted(
                item: report.item,
                session: report.session,
                playSessionId: report.playSessionId,
                playMethod: report.playMethod,
                position: report.position,
                isPaused: report.isPaused
            )
        case .progress:
            try await client.reportPlaybackProgress(
                item: report.item,
                session: report.session,
                playSessionId: report.playSessionId,
                playMethod: report.playMethod,
                position: report.position,
                isPaused: report.isPaused
            )
        case .stopped:
            try await client.reportPlaybackStopped(
                item: report.item,
                session: report.session,
                playSessionId: report.playSessionId,
                playMethod: report.playMethod,
                position: report.position
            )
        }
    }
}

import Foundation

/// Serializes queue snapshot writes and deletes off the main thread while keeping them in order.
private let queuePersistenceQueue = DispatchQueue(label: "PrivSong.queue-persistence", qos: .utility)

/// Saves the play queue through the account's `PlaybackQueueSnapshotStore`. A burst of saves
/// becomes one write, encoded and written on `queuePersistenceQueue` in the order the saves were
/// made, and the queue file is written again only when the order of songs changed. The queue
/// is read back at launch through the same queue, behind any write still waiting there.
@MainActor
final class PlaybackQueueSaver {
    /// The signed-in account's files; nil while signed out, when nothing is saved.
    private(set) var store: PlaybackQueueSnapshotStore?
    private var persistTask: Task<Void, Never>?
    private var pendingQueueWrite: (@Sendable () -> Bool)?
    private var pendingStateWrite: (@Sendable () -> Void)?
    /// The queue revision last handed to a write of the queue file.
    private var scheduledQueueRevision: UUID?
    /// The queue file was last written before the library had loaded, every song whole. It's
    /// written again, library songs by ID, once the library is there.
    private var queueSavedWithoutLibrary = false
    /// Changes with the account, so a write that failed for the previous one doesn't touch this
    /// one's bookkeeping.
    private var generation = UUID()

    /// A write of the queue file is waiting to go out.
    var hasPendingQueueWrite: Bool {
        pendingQueueWrite != nil
    }

    /// Saves for another account from here on (or for none): nothing has been written for it yet.
    func switchStore(to store: PlaybackQueueSnapshotStore?) {
        generation = UUID()
        scheduledQueueRevision = nil
        queueSavedWithoutLibrary = false
        self.store = store
    }

    /// Schedules a save of the queue's state (current song, position, modes) and, when the order
    /// of songs changed since the last one (`revision`), of the queue itself. Both are encoded and
    /// written on `queuePersistenceQueue`, in order; this only captures the values. Library songs
    /// are saved by ID once `libraryFilter` can tell them; a queue saved before, every song whole,
    /// is saved again once it can.
    func schedule(
        revision: UUID,
        state: PlaybackQueueSnapshotStore.State,
        queue: [EmbyAudioItem],
        queueBeforeShuffle: [EmbyAudioItem]?,
        libraryFilter: QueueLibraryFilter?
    ) {
        guard let store else { return }
        if revision != scheduledQueueRevision || (queueSavedWithoutLibrary && libraryFilter != nil) {
            scheduledQueueRevision = revision
            queueSavedWithoutLibrary = libraryFilter == nil
            pendingQueueWrite = {
                store.saveQueue(
                    queue: queue,
                    queueBeforeShuffle: queueBeforeShuffle,
                    checkpoint: state,
                    isLibraryItem: libraryFilter
                )
            }
        }

        pendingStateWrite = {
            store.saveState(state)
        }

        // Coalesce bursts (play() and start() both sync the queue) into a single write.
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Writes any pending queue snapshot now, e.g. when the app moves to the background.
    func flush() {
        persistTask?.cancel()
        persistTask = nil
        let writeQueue = pendingQueueWrite
        let writeState = pendingStateWrite
        let revision = scheduledQueueRevision
        let generation = self.generation
        pendingQueueWrite = nil
        pendingStateWrite = nil
        guard writeQueue != nil || writeState != nil else { return }
        queuePersistenceQueue.async { [weak self] in
            if let writeQueue, !writeQueue() {
                Task { @MainActor [weak self] in
                    guard let self, self.generation == generation,
                          self.scheduledQueueRevision == revision else { return }
                    self.scheduledQueueRevision = nil
                }
            } else {
                writeState?()
            }
        }
    }

    /// Drops whatever is waiting to be written and deletes the saved queue.
    func clear() {
        persistTask?.cancel()
        persistTask = nil
        pendingQueueWrite = nil
        pendingStateWrite = nil
        scheduledQueueRevision = nil
        guard let store else { return }
        queuePersistenceQueue.async {
            store.clear()
        }
    }

    /// The restored queue is the one saved: nothing to write until it changes, unless it was read
    /// from an older format, which the next save writes again in the current one.
    func adoptRestoredRevision(of snapshot: PlaybackQueueSnapshot) {
        queueSavedWithoutLibrary = false
        guard let revision = snapshot.queueRevision else { return }
        scheduledQueueRevision = snapshot.version >= PlaybackQueueSnapshotStore.currentVersion ? revision : nil
    }

    /// The small state file, read behind any write still waiting. `account` first moves the files
    /// it kept before accounts had folders of their own.
    static func loadState(
        from store: PlaybackQueueSnapshotStore,
        migrating account: EmbyAccountStorage?
    ) async -> PlaybackQueueSnapshotStore.State? {
        await withCheckedContinuation { continuation in
            queuePersistenceQueue.async {
                account?.migrateLegacyFiles(PlaybackQueueSnapshotStore.fileNames)
                continuation.resume(returning: store.loadState())
            }
        }
    }

    /// The whole saved queue, read behind any write still waiting.
    static func load(from store: PlaybackQueueSnapshotStore) async -> PlaybackQueueSnapshot? {
        await withCheckedContinuation { continuation in
            queuePersistenceQueue.async {
                continuation.resume(returning: store.load())
            }
        }
    }
}

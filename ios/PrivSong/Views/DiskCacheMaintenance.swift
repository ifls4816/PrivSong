import Foundation

/// Keeps the artwork cache on disk within its size limit, least recently used files first, and
/// clears out what older builds left behind.
enum DiskCacheMaintenance {
    private struct CachedFile {
        let url: URL
        let size: Int64
        let lastUsed: Date
    }

    static var cachesBaseURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    /// Removes the least recently used files until the directory fits within `maxBytes`.
    static func trim(_ directory: URL, toBytes maxBytes: Int64) {
        let files = files(in: directory)
        var total = files.reduce(0) { $0 + $1.size }
        guard total > maxBytes else { return }

        for file in files.sorted(by: { $0.lastUsed < $1.lastUsed }) where total > maxBytes {
            if (try? FileManager.default.removeItem(at: file.url)) != nil {
                total -= file.size
            }
        }
    }

    static func markUsed(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    /// Deletes storage left behind by older builds (pre-rename folders, artwork kept in
    /// Application Support, song files from the retired audio cache) and by audio downloads
    /// interrupted when the app was killed. Runs at launch; once a folder is gone it costs nothing.
    static func removeOrphanedFiles() {
        let fileManager = FileManager.default
        let applicationSupportURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let legacyDirectories = [
            cachesBaseURL.appendingPathComponent("MusicEmby", isDirectory: true),
            cachesBaseURL.appendingPathComponent("PrivSong/CurrentPlaybackAudio", isDirectory: true),
            applicationSupportURL?.appendingPathComponent("MusicEmby", isDirectory: true),
            applicationSupportURL?.appendingPathComponent("PrivSong/ArtworkCache", isDirectory: true)
        ]
        for directory in legacyDirectories.compactMap({ $0 }) {
            try? fileManager.removeItem(at: directory)
        }

        let temporaryFiles = (try? fileManager.contentsOfDirectory(
            at: fileManager.temporaryDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        for url in temporaryFiles where url.lastPathComponent.hasPrefix("CFNetworkDownload_") {
            try? fileManager.removeItem(at: url)
        }
    }

    static func size(in directory: URL) -> Int64 {
        files(in: directory).reduce(0) { $0 + $1.size }
    }

    private static func files(in directory: URL) -> [CachedFile] {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .totalFileAllocatedSizeKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys)
        ) else {
            return []
        }

        var files: [CachedFile] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else {
                continue
            }
            files.append(CachedFile(
                url: url,
                size: Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0),
                lastUsed: values.contentModificationDate ?? .distantPast
            ))
        }
        return files
    }
}

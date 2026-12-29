import AVFoundation
import Foundation

struct LyricLine: Identifiable, Hashable, Sendable {
    let id: Int
    let time: TimeInterval?
    let text: String
}

/// Where a song's lyrics come from: NetEase serves them as LRC text of their own, and a library
/// song's come from its server when it keeps any, else from its file's tags.
enum LyricsSource {
    case netease(NeteaseStore, AudioItem)
    case library(any MusicSource, AudioItem, ServerSession)

    /// The song's lyrics: empty when it has none, nil when they couldn't be read (as opposed to
    /// finding none), so the lyrics panel reads them again the next time it opens.
    @MainActor
    func read() async -> [LyricLine]? {
        switch self {
        case .netease(let store, let song):
            // NetEase streams carry no lyrics tags; NetEase serves the LRC text separately. Its
            // lookup answers nil both on failure and for a song without lyrics, so nil is asked
            // again on the next open.
            return await store.lyrics(for: song).map { LRCParser.parse($0) }
        case .library(let client, let song, let session):
            do {
                if let served = try await client.fetchLyrics(for: song, session: session) { return served }
            } catch where song.isCue == true {
                return nil
            } catch {
                // The file may still have them.
            }
            // The file of a whole disc has none for one of its songs.
            guard song.isCue != true else { return [] }
            guard let resource = client.originalAudioStreamURL(for: song, session: session) else { return [] }
            return await Self.readEmbeddedLyrics(from: resource)
        }
    }

    /// The lyrics in the file's tags: empty when it has none, nil when it couldn't be read.
    private static func readEmbeddedLyrics(from resource: AuthenticatedURL) async -> [LyricLine]? {
        let asset = AVURLAsset(url: resource.url, options: resource.avAssetOptions)
        do {
            var metadata: [AVMetadataItem] = []
            metadata += try await asset.load(.commonMetadata)
            for format in try await asset.load(.availableMetadataFormats) {
                metadata += try await asset.loadMetadata(for: format)
            }

            for item in metadata {
                let identifier = item.identifier?.rawValue.lowercased() ?? ""
                let commonKey = item.commonKey?.rawValue.lowercased() ?? ""
                let key = item.key.map { String(describing: $0).lowercased() } ?? ""
                guard identifier.contains("lyric") ||
                    identifier.contains("uslt") ||
                    commonKey.contains("description") ||
                    key.contains("lyric") ||
                    key.contains("uslt") else {
                    continue
                }

                if let value = try? await item.load(.stringValue),
                   !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return LRCParser.parse(value)
                }
            }
        } catch {
            print("[Player] Failed to read embedded lyrics: \(error.localizedDescription)")
            return nil
        }

        return []
    }
}

/// Reads LRC lyrics: `[mm:ss.xx]` timestamps (a line sung more than once carries several), an
/// `[offset:±ms]` tag, and plain lines when nothing is timed.
enum LRCParser {
    /// The LRC `[offset:…]` value in seconds, or 0 when absent.
    static func lyricOffset(in rawLyrics: String) -> TimeInterval {
        guard let regex = try? NSRegularExpression(
            pattern: #"\[offset:\s*([+-]?\d+)\s*\]"#,
            options: [.caseInsensitive]
        ) else {
            return 0
        }
        let range = NSRange(rawLyrics.startIndex..., in: rawLyrics)
        guard let match = regex.firstMatch(in: rawLyrics, range: range),
              let valueRange = Range(match.range(at: 1), in: rawLyrics),
              let milliseconds = Double(rawLyrics[valueRange]) else {
            return 0
        }
        return milliseconds / 1000
    }

    static func parse(_ rawLyrics: String) -> [LyricLine] {
        let pattern = #"\[(\d{1,2}):(\d{2})(?:[\.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return rawLyrics.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .enumerated()
                .map { LyricLine(id: $0.offset, time: nil, text: $0.element) }
        }

        var timedLines: [(time: TimeInterval, text: String)] = []
        var plainLines: [String] = []
        // LRC `[offset:±ms]` shifts every timestamp; positive values make lyrics appear earlier.
        let offset = lyricOffset(in: rawLyrics)

        for line in rawLyrics.components(separatedBy: .newlines) {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }

            let nsLine = trimmedLine as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = regex.matches(in: trimmedLine, range: fullRange)
            let text = regex.stringByReplacingMatches(
                in: trimmedLine,
                range: fullRange,
                withTemplate: ""
            ).trimmingCharacters(in: .whitespacesAndNewlines)

            guard !text.isEmpty else { continue }

            if matches.isEmpty {
                plainLines.append(text)
                continue
            }

            for match in matches {
                guard let time = lyricTime(from: nsLine, match: match) else { continue }
                timedLines.append((max(time - offset, 0), text))
            }
        }

        if !timedLines.isEmpty {
            return timedLines
                .sorted { $0.time < $1.time }
                .enumerated()
                .map { LyricLine(id: $0.offset, time: $0.element.time, text: $0.element.text) }
        }

        return plainLines
            .enumerated()
            .map { LyricLine(id: $0.offset, time: nil, text: $0.element) }
    }

    private static func lyricTime(from line: NSString, match: NSTextCheckingResult) -> TimeInterval? {
        guard match.numberOfRanges >= 3 else { return nil }

        let minutesRange = match.range(at: 1)
        let secondsRange = match.range(at: 2)
        guard minutesRange.location != NSNotFound,
              secondsRange.location != NSNotFound,
              let minutes = Double(line.substring(with: minutesRange)),
              let seconds = Double(line.substring(with: secondsRange)) else {
            return nil
        }

        var fraction = 0.0
        if match.numberOfRanges > 3 {
            let fractionRange = match.range(at: 3)
            if fractionRange.location != NSNotFound {
                let rawFraction = line.substring(with: fractionRange)
                let divisor = pow(10.0, Double(rawFraction.count))
                fraction = (Double(rawFraction) ?? 0) / divisor
            }
        }

        return minutes * 60 + seconds + fraction
    }
}

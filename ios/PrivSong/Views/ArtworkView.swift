import ImageIO
import SwiftUI
import UIKit

@MainActor
struct ArtworkView: View {
    let url: AuthenticatedURL?
    var cornerRadius: CGFloat = 8
    var showsPlaceholder = true
    @State private var image: UIImage?
    @State private var displayedURL: AuthenticatedURL?

    init(url: AuthenticatedURL?, cornerRadius: CGFloat = 8, showsPlaceholder: Bool = true) {
        self.url = url
        self.cornerRadius = cornerRadius
        self.showsPlaceholder = showsPlaceholder

        let exactImage = url.flatMap { ArtworkLoader.shared.cachedImage(for: $0) }
        let cachedImage = exactImage ?? url.flatMap { ArtworkLoader.shared.cachedImage(for: $0, allowsFallback: true) }
        _image = State(initialValue: cachedImage)
        _displayedURL = State(initialValue: exactImage == nil ? nil : url)
    }

    var body: some View {
        // Color.clear takes the proposed size; the overlay fills it and the clip trims the
        // overflow. Same result as measuring with a GeometryReader, without one per artwork.
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if showsPlaceholder {
                    placeholder
                }
            }
            .transaction { transaction in
                transaction.disablesAnimations = true
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
            .task(id: url) {
                await loadImage(from: url)
            }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: ThemeRed.artworkPlaceholder,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            // In proportion to the cover, so a row's thumbnail and a page's header both get a
            // note that fits. Measured only while the placeholder shows.
            GeometryReader { proxy in
                let edge = min(proxy.size.width, proxy.size.height)
                Image(systemName: "music.note")
                    .font(.system(size: max(edge * 0.32, 8), weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
    }

    @MainActor
    private func loadImage(from resource: AuthenticatedURL?) async {
        guard let resource else {
            image = nil
            displayedURL = nil
            return
        }

        if displayedURL == resource, image != nil {
            return
        }

        if let cached = ArtworkLoader.shared.cachedImage(for: resource) {
            withoutAnimation {
                image = cached
                displayedURL = resource
            }
            return
        }

        if displayedURL != resource {
            withoutAnimation {
                image = ArtworkLoader.shared.cachedImage(for: resource, allowsFallback: true)
                displayedURL = nil
            }
        }

        guard let loaded = await ArtworkLoader.shared.image(for: resource), !Task.isCancelled else { return }
        withoutAnimation {
            image = loaded
            displayedURL = resource
        }
    }

    private func withoutAnimation(_ update: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, update)
    }
}

enum ArtworkDecoder {
    /// Longest side, in pixels, of artwork whose URL asks for no size (the NetEase avatar). Every
    /// image goes through the thumbnail path below, which decodes off the main thread; without
    /// it `UIImage(data:)` decoded lazily on the main thread at first draw, and cached full size.
    private static let defaultMaxPixelSize = 1200

    static func image(from data: Data, url: URL) async -> UIImage? {
        await Task.detached(priority: .utility) {
            autoreleasepool {
                if let imageSource = CGImageSourceCreateWithData(data as CFData, nil) {
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize(from: url)
                    ]
                    if let cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) {
                        return UIImage(cgImage: cgImage)
                    }
                }
                return UIImage(data: data)
            }
        }.value
    }

    /// The size the URL asks the server for: Emby's `maxWidth`/`maxHeight`, fnOS's `size`, or NetEase's
    /// `param=<width>y<height>`.
    private static func maxPixelSize(from url: URL) -> Int {
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let sizeValues = queryItems.flatMap { item -> [Int] in
            guard let value = item.value else { return [] }
            switch item.name.lowercased() {
            case "maxwidth", "maxheight", "size":
                return Int(value).map { [$0] } ?? []
            case "param":
                return value.split(separator: "y").compactMap { Int($0) }
            default:
                return []
            }
        }
        return sizeValues.filter { $0 > 0 }.max() ?? defaultMaxPixelSize
    }
}

private struct ArtworkCacheKey: Hashable, Sendable {
    let url: URL
    let scope: String?

    init(_ resource: AuthenticatedURL) {
        url = resource.url
        scope = resource.artworkCacheScope
    }

    var memoryKey: NSString {
        "\(scope ?? "")\n\(url.absoluteString)" as NSString
    }
}

@MainActor
final class ArtworkLoader {
    static let shared = ArtworkLoader()

    /// One download shared by every caller asking for the same artwork. `waiters` counts the
    /// callers still awaiting it, so the download is cancelled only once all of them are.
    private struct PendingLoad {
        let task: Task<UIImage?, Never>
        var waiters = 1
    }

    private let images = NSCache<NSString, UIImage>()
    private let fallbackKeys = NSCache<NSString, NSString>()
    private let normalizedKeys = NSCache<NSString, NSString>()
    private var inFlight: [ArtworkCacheKey: PendingLoad] = [:]
    private var bytesSinceTrim = 0
    private let session: URLSession

    private init() {
        images.countLimit = 300
        images.totalCostLimit = 80 * 1024 * 1024
        fallbackKeys.countLimit = 300
        normalizedKeys.countLimit = 2_000

        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    func cachedImage(for resource: AuthenticatedURL, allowsFallback: Bool = false) -> UIImage? {
        let key = ArtworkCacheKey(resource)
        if let image = images.object(forKey: key.memoryKey) { return image }
        guard allowsFallback, let fallback = fallbackKeys.object(forKey: normalizedKey(for: key)) else { return nil }
        return images.object(forKey: fallback)
    }

    func image(for resource: AuthenticatedURL) async -> UIImage? {
        if let cached = cachedImage(for: resource) { return cached }
        // A caller already cancelled (its row scrolled away) starts no download.
        guard !Task.isCancelled else { return nil }
        let key = ArtworkCacheKey(resource)

        let task: Task<UIImage?, Never>
        if var pending = inFlight[key] {
            pending.waiters += 1
            inFlight[key] = pending
            task = pending.task
        } else {
            task = Task { [self] in
                let image = await fetchImage(for: resource, key: key)
                // Whoever cancelled this load also removed it from `inFlight`, where a fresh load
                // may now sit. Only a load that wasn't cancelled still owns its entry.
                guard !Task.isCancelled else { return nil as UIImage? }
                inFlight[key] = nil
                if let image {
                    let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
                    images.setObject(image, forKey: key.memoryKey, cost: cost)
                    fallbackKeys.setObject(key.memoryKey, forKey: normalizedKey(for: key))
                }
                return image
            }
            inFlight[key] = PendingLoad(task: task)
        }

        // Awaiting `task.value` ignores the caller's cancellation. Pass it on, or dragging the
        // section index or flinging a long list queues hundreds of downloads for rows already
        // gone ahead of the ones the user stops on. onCancel runs on any thread, hence the hop.
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [self] in releaseWaiter(of: task, for: key) }
        }
    }

    /// The last waiter to be cancelled cancels the download and drops it, so the next request
    /// for the same artwork starts a fresh one.
    private func releaseWaiter(of task: Task<UIImage?, Never>, for key: ArtworkCacheKey) {
        // The load may have finished, or been cleared and replaced, before this hop ran.
        guard var pending = inFlight[key], pending.task == task else { return }
        pending.waiters -= 1
        if pending.waiters > 0 {
            inFlight[key] = pending
        } else {
            inFlight[key] = nil
            task.cancel()
        }
    }

    func clear(scope: String) {
        for key in Array(inFlight.keys) where key.scope == scope {
            inFlight.removeValue(forKey: key)?.task.cancel()
        }
        images.removeAllObjects()
        fallbackKeys.removeAllObjects()
        normalizedKeys.removeAllObjects()
        ArtworkDiskCache.clear(scope: scope)
    }

    private func fetchImage(for resource: AuthenticatedURL, key: ArtworkCacheKey) async -> UIImage? {

        if let diskData = await ArtworkDiskCache.data(for: key) {
            // Cancelled during the read: the decode would be thrown away.
            guard !Task.isCancelled else { return nil }
            if let image = await ArtworkDecoder.image(from: diskData, url: key.url) {
                return image
            }
            if !Task.isCancelled { ArtworkDiskCache.remove(key) }
        }

        guard !Task.isCancelled else { return nil }
        do {
            let (data, response) = try await session.data(for: resource.request, delegate: SameServerCookies.shared)
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
                  !Task.isCancelled,
                  let image = await ArtworkDecoder.image(from: data, url: key.url),
                  !Task.isCancelled else { return nil }
            bytesSinceTrim += data.count
            let shouldTrim = bytesSinceTrim >= 16 * 1024 * 1024
            if shouldTrim { bytesSinceTrim = 0 }
            ArtworkDiskCache.insert(data, for: key, trimsAfterWrite: shouldTrim)
            return image
        } catch {
            return nil
        }
    }

    private func normalizedKey(for key: ArtworkCacheKey) -> NSString {
        let exact = key.memoryKey
        if let cached = normalizedKeys.object(forKey: exact) { return cached }
        guard var components = URLComponents(url: key.url, resolvingAgainstBaseURL: false) else {
            return exact
        }
        // `param` is NetEase's size, as in `param=160y160`.
        let sizeKeys = Set(["maxheight", "maxwidth", "quality", "param", "size"])
        components.queryItems = components.queryItems?.filter { !sizeKeys.contains($0.name.lowercased()) }
        let normalized = "\(key.scope ?? "")\n\(components.string ?? key.url.absoluteString)" as NSString
        normalizedKeys.setObject(normalized, forKey: exact)
        return normalized
    }
}

enum ArtworkDiskCache {
    private static let limitBytes: Int64 = 200 * 1024 * 1024
    private static let queue = DispatchQueue(label: "PrivSong.artwork-cache", qos: .utility)

    fileprivate static func data(for key: ArtworkCacheKey) async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async {
                let url = fileURL(for: key)
                let hasImageTag = URLComponents(url: key.url, resolvingAgainstBaseURL: false)?
                    .queryItems?.contains(where: { $0.name == "Tag" }) == true
                if !hasImageTag, let createdAt = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
                   Date().timeIntervalSince(createdAt) > 7 * 24 * 60 * 60 {
                    try? FileManager.default.removeItem(at: url)
                }
                let data = try? Data(contentsOf: url)
                if data != nil { DiskCacheMaintenance.markUsed(url) }
                continuation.resume(returning: data)
            }
        }
    }

    fileprivate static func insert(_ data: Data, for key: ArtworkCacheKey, trimsAfterWrite: Bool) {
        queue.async {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetStatus(source) == .statusComplete else { return }
            let url = fileURL(for: key)
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: [.atomic])
            } catch {
                print("[ArtworkDiskCache] Failed to save artwork: \(error.localizedDescription)")
            }
            if trimsAfterWrite { DiskCacheMaintenance.trim(directoryURL, toBytes: limitBytes) }
        }
    }

    fileprivate static func remove(_ key: ArtworkCacheKey) {
        queue.async { try? FileManager.default.removeItem(at: fileURL(for: key)) }
    }

    static func diskUsage(clear: Bool) async throws -> Int64 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let root = directoryURL
                do {
                    if clear && FileManager.default.fileExists(atPath: root.path) {
                        try FileManager.default.removeItem(at: root)
                    }
                    continuation.resume(returning: DiskCacheMaintenance.size(in: root))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    static func clear(scope: String) {
        queue.async {
            try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(scope, isDirectory: true))
        }
    }

    static func trimToLimit() {
        queue.async { DiskCacheMaintenance.trim(directoryURL, toBytes: limitBytes) }
    }

    private static func fileURL(for key: ArtworkCacheKey) -> URL {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return directoryURL.appendingPathComponent(key.scope ?? "Unscoped", isDirectory: true)
            .appendingPathComponent(String(hash, radix: 16)).appendingPathExtension("image")
    }

    private static var directoryURL: URL {
        DiskCacheMaintenance.cachesBaseURL
            .appendingPathComponent("PrivSong", isDirectory: true)
            .appendingPathComponent("ArtworkCache", isDirectory: true)
    }
}

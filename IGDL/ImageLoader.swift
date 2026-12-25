import ImageIO
import SwiftUI
import UIKit

/// Image loading with the headers Instagram's CDN expects, an
/// in-memory cache + URLCache, downsampling for grids, and a
/// fallback chain (full-size -> original -> placeholder) so a
/// stripped profile-pic URL can never blank the avatar.
final class ImageLoader {
    static let shared = ImageLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    private init() {
        cache.countLimit = 400
        cache.totalCostLimit = 200 * 1024 * 1024
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 50 * 1024 * 1024,
                                   diskCapacity: 200 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: config)
    }

    static var cdnHeaders: [String: String] {
        ["User-Agent": igUserAgent,
         "Referer": "https://www.instagram.com/"]
    }

    func cached(_ url: String, maxPixel: Int) -> UIImage? {
        cache.object(forKey: "\(url)|\(maxPixel)" as NSString)
    }

    /// First URL that loads wins; nil only when every candidate fails.
    func load(_ candidates: [String], maxPixel: Int = 0) async -> UIImage? {
        for url in candidates where !url.isEmpty {
            if let image = await loadOne(url, maxPixel: maxPixel) {
                return image
            }
        }
        return nil
    }

    private func loadOne(_ urlString: String, maxPixel: Int) async -> UIImage? {
        let key = "\(urlString)|\(maxPixel)"
        if let hit = cache.object(forKey: key as NSString) { return hit }

        // Lookup and insert under one lock: one request per key.
        // Detached: callers run on the main actor, and an
        // inherited-actor Task would decode on the main thread,
        // stalling taps while grids fill in.
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inFlight[key] { return existing }
            let created = Task<UIImage?, Never>.detached(
                    priority: .userInitiated) { [session] in
                guard let url = URL(string: urlString) else { return nil }
                var request = URLRequest(url: url)
                for (k, v) in Self.cdnHeaders {
                    request.setValue(v, forHTTPHeaderField: k)
                }
                guard let (data, response) = try? await session.data(for: request),
                      ((response as? HTTPURLResponse)?.statusCode ?? 0) < 400,
                      !data.isEmpty
                else { return nil }
                return Self.decode(data, maxPixel: maxPixel)
            }
            inFlight[key] = created
            return created
        }

        let image = await task.value
        lock.withLock { _ = inFlight.removeValue(forKey: key) }
        if let image {
            cache.setObject(image, forKey: key as NSString,
                            cost: Int(image.size.width * image.size.height * 4))
        }
        return image
    }

    private static func decode(_ data: Data, maxPixel: Int) -> UIImage? {
        guard maxPixel > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return UIImage(data: data) }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary)
        else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
    }

    func prefetch(_ urls: [String], maxPixel: Int) {
        // Capped: a whole grid at once would compete with the
        // visible thumbs and any playing video.
        let pending = urls.filter { !$0.isEmpty }
        Task(priority: .utility) {
            var index = 0
            await withTaskGroup(of: Void.self) { group in
                func enqueue() {
                    guard index < pending.count else { return }
                    let url = pending[index]
                    index += 1
                    group.addTask(priority: .utility) {
                        _ = await self.loadOne(url, maxPixel: maxPixel)
                    }
                }
                for _ in 0..<4 { enqueue() }
                for await _ in group { enqueue() }
            }
        }
    }
}

/// Remote image with instant cached/poster display, async load,
/// fallback chain. Used for avatars, grid thumbs and posters.
struct RemoteImage: View {
    var candidates: [String]
    var maxPixel: Int = 600
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?

    init(_ url: String, maxPixel: Int = 600, contentMode: ContentMode = .fill) {
        self.candidates = url.isEmpty ? [] : [url]
        self.maxPixel = maxPixel
        self.contentMode = contentMode
        // Cached image paints on the first frame, no placeholder
        // flash and no task round-trip.
        _image = State(initialValue: url.isEmpty ? nil
                       : ImageLoader.shared.cached(url, maxPixel: maxPixel))
    }

    init(candidates: [String], maxPixel: Int = 600,
         contentMode: ContentMode = .fill) {
        self.candidates = candidates
        self.maxPixel = maxPixel
        self.contentMode = contentMode
        _image = State(initialValue: candidates.lazy
            .compactMap { ImageLoader.shared.cached($0, maxPixel: maxPixel) }
            .first)
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                ZStack {
                    Theme.fill
                    Image(systemName: "photo")
                        .foregroundColor(Theme.sub.opacity(0.5))
                }
            }
        }
        .task(id: candidates.joined(separator: "|")) {
            // A changed URL represents a different media identity. Never
            // leave the previous cell's bitmap visible while it loads.
            for url in candidates {
                if let hit = ImageLoader.shared.cached(url, maxPixel: maxPixel) {
                    image = hit
                    return
                }
            }
            image = nil
            let loaded = await ImageLoader.shared.load(
                candidates, maxPixel: maxPixel)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

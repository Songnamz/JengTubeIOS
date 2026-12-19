import ImageIO
import SwiftUI
import UIKit

/// Pictures from the internet, kept in memory and on disk. Unlike `AsyncImage` (which keeps nothing on
/// iOS 15 and decodes the full picture while scrolling), a picture seen once shows again at once, and
/// it is decoded at the size it's drawn, off the main thread.
final class ImageStore {
    static let shared = ImageStore()

    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession
    private var running: [String: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    private init() {
        memory.totalCostLimit = 80 * 1024 * 1024
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 300 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: config)
    }

    /// Pixels for a side of `points` on this screen.
    @MainActor static func pixels(_ points: CGFloat) -> Int { Int(points * min(UIScreen.main.scale, 3)) }

    /// Video pictures in lists are drawn at most this wide.
    static let thumbnailPoints: CGFloat = 420

    private func key(_ url: URL, _ pixels: Int) -> String { "\(pixels)|\(url.absoluteString)" }

    /// Already decoded, for the first frame.
    func cached(_ url: URL, pixels: Int) -> UIImage? { memory.object(forKey: key(url, pixels) as NSString) }

    /// `pixels`: the longest side it's needed at. One download for everyone waiting on the same picture.
    func load(_ url: URL, pixels: Int) async -> UIImage? {
        let k = key(url, pixels)
        if let hit = memory.object(forKey: k as NSString) { return hit }
        let task = download(url, pixels: pixels, key: k)
        let image = await task.value
        finished(k)
        if let image {
            memory.setObject(image, forKey: k as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        }
        return image
    }

    /// The download of this picture, started now or already on its way.
    private func download(_ url: URL, pixels: Int, key k: String) -> Task<UIImage?, Never> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = running[k] { return existing }
        let session = self.session
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            guard let (data, _) = try? await session.data(from: url) else { return nil }
            return ImageStore.decode(data, pixels: pixels)
        }
        running[k] = task
        return task
    }

    private func finished(_ k: String) {
        lock.lock()
        running[k] = nil
        lock.unlock()
    }

    /// Downloads in the background, for pictures about to be shown.
    func prefetch(_ urls: [URL], pixels: Int) {
        for url in urls where cached(url, pixels: pixels) == nil {
            Task.detached(priority: .background) { _ = await self.load(url, pixels: pixels) }
        }
    }

    private static func decode(_ data: Data, pixels: Int) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        let thumb = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(16, pixels),
        ] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumb) else { return UIImage(data: data) }
        return UIImage(cgImage: cg)
    }
}

/// Draws a picture from `url` with `content`, or `placeholder` until it's there.
struct RemoteImage<Content: View, Placeholder: View>: View {
    let url: URL?
    /// The longest side, in points, it's drawn at.
    var points: CGFloat = 400
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var image: UIImage?
    @State private var shownURL: URL?

    private var pixels: Int { ImageStore.pixels(points) }

    var body: some View {
        Group {
            if let image = current {
                content(Image(uiImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            if shownURL == url, image != nil { return }
            if let hit = ImageStore.shared.cached(url, pixels: pixels) {
                image = hit
                shownURL = url
                return
            }
            image = nil
            let loaded = await ImageStore.shared.load(url, pixels: pixels)
            guard !Task.isCancelled else { return }
            image = loaded
            shownURL = url
        }
    }

    /// The picture for this address only: a reused row never shows the last one's picture.
    private var current: UIImage? {
        if let url, shownURL == url, let image { return image }
        if let url { return ImageStore.shared.cached(url, pixels: pixels) }
        return nil
    }
}

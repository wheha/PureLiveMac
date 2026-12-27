import AppKit
import ImageIO
import SwiftUI

/// Lightweight off-main-thread downsampling image cache using NSCache + ImageIO.
/// Dramatically reduces memory usage and scrolling CPU/GPU cost vs stock AsyncImage.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let cache = NSCache<NSString, NSImage>()
    private let session: URLSession
    private let decodeQueue = DispatchQueue(label: "app.purelive.image.decode", qos: .utility, attributes: .concurrent)

    private init() {
        cache.countLimit = 140
        cache.totalCostLimit = 48 * 1024 * 1024 // 48 MB

        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(memoryCapacity: 12 * 1024 * 1024, diskCapacity: 64 * 1024 * 1024)
        config.timeoutIntervalForRequest = 12
        config.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: config)
    }

    func cachedImage(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func load(urlString: String, maxPixelSize: Int) async -> NSImage? {
        guard !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        let cacheKey = "\(urlString)|\(maxPixelSize)"
        if let hit = cache.object(forKey: cacheKey as NSString) {
            return hit
        }

        do {
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            let image = await downsample(data: data, maxPixelSize: maxPixelSize)
            if let image {
                let estimatedCost = Int(image.size.width * image.size.height * 4)
                cache.setObject(image, forKey: cacheKey as NSString, cost: max(estimatedCost, 1))
            }
            return image
        } catch {
            return nil
        }
    }

    private func downsample(data: Data, maxPixelSize: Int) async -> NSImage? {
        await withCheckedContinuation { continuation in
            decodeQueue.async {
                let sourceOptions: [CFString: Any] = [
                    kCGImageSourceShouldCache: false,
                ]
                guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }
                let thumbOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                ]
                guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                    continuation.resume(returning: nil)
                    return
                }
                let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                continuation.resume(returning: image)
            }
        }
    }
}

struct CachedAsyncImage<Placeholder: View>: View {
    let urlString: String
    var maxPixelSize: Int = 480
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder()
            }
        }
        .task(id: "\(urlString)|\(maxPixelSize)") {
            let key = "\(urlString)|\(maxPixelSize)"
            if let cached = ImageCache.shared.cachedImage(for: key) {
                image = cached
                return
            }
            image = nil
            let loaded = await ImageCache.shared.load(urlString: urlString, maxPixelSize: maxPixelSize)
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}

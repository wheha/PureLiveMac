import AppKit
import ImageIO
import SwiftUI

/// Lightweight off-main-thread downsampling image cache using NSCache + ImageIO.
/// Stores Sendable CGImages internally so Swift 6 concurrency checks pass with zero warnings.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let cache = NSCache<NSString, CGImage>()
    private let session: URLSession
    private let decodeQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "app.purelive.image.decode"
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .utility
        return queue
    }()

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

    func cachedCGImage(for key: String) -> CGImage? {
        cache.object(forKey: key as NSString)
    }

    func loadCGImage(urlString: String, maxPixelSize: Int) async -> CGImage? {
        guard !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        let cacheKey = "\(urlString)|\(maxPixelSize)"
        if let hit = cache.object(forKey: cacheKey as NSString) {
            return hit
        }

        do {
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled else { return nil }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            let cgImage = await downsample(data: data, maxPixelSize: maxPixelSize)
            if let cgImage {
                let estimatedCost = cgImage.bytesPerRow * cgImage.height
                cache.setObject(cgImage, forKey: cacheKey as NSString, cost: max(estimatedCost, 1))
            }
            return cgImage
        } catch {
            return nil
        }
    }

    private func downsample(data: Data, maxPixelSize: Int) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        final class DecodeOperation: Operation, @unchecked Sendable {
            private let data: Data
            private let maxPixelSize: Int
            private let lock = NSLock()
            private var continuation: CheckedContinuation<CGImage?, Never>?

            init(data: Data, maxPixelSize: Int, continuation: CheckedContinuation<CGImage?, Never>) {
                self.data = data
                self.maxPixelSize = maxPixelSize
                self.continuation = continuation
            }

            func resolve(_ image: CGImage?) {
                lock.lock()
                let pending = continuation
                continuation = nil
                lock.unlock()
                pending?.resume(returning: image)
            }

            override func cancel() {
                super.cancel()
                resolve(nil)
            }

            override func main() {
                if isCancelled {
                    resolve(nil)
                    return
                }
                let sourceOptions: [CFString: Any] = [
                    kCGImageSourceShouldCache: false,
                ]
                guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
                    resolve(nil)
                    return
                }
                if isCancelled {
                    resolve(nil)
                    return
                }
                let thumbOptions: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                ]
                let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
                resolve(cgImage)
            }
        }

        final class OperationBox: @unchecked Sendable {
            private let lock = NSLock()
            private var operation: DecodeOperation?
            private var cancelled = false

            func set(_ op: DecodeOperation) {
                lock.lock()
                operation = op
                let shouldCancel = cancelled
                lock.unlock()
                if shouldCancel {
                    op.cancel()
                }
            }

            func cancel() {
                lock.lock()
                cancelled = true
                let op = operation
                lock.unlock()
                op?.cancel()
            }
        }

        let box = OperationBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let op = DecodeOperation(data: data, maxPixelSize: maxPixelSize, continuation: continuation)
                box.set(op)
                decodeQueue.addOperation(op)
            }
        } onCancel: {
            box.cancel()
        }
    }
}

struct CachedAsyncImage<Placeholder: View>: View {
    let urlString: String
    let maxPixelSize: Int
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var cgImage: CGImage?

    init(
        urlString: String,
        maxPixelSize: Int = 480,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.urlString = urlString
        self.maxPixelSize = maxPixelSize
        self.placeholder = placeholder
        let key = "\(urlString)|\(maxPixelSize)"
        _cgImage = State(initialValue: ImageCache.shared.cachedCGImage(for: key))
    }

    var body: some View {
        Group {
            if let cgImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder()
            }
        }
        .task(id: "\(urlString)|\(maxPixelSize)") {
            let key = "\(urlString)|\(maxPixelSize)"
            if let cached = ImageCache.shared.cachedCGImage(for: key) {
                if cgImage !== cached {
                    cgImage = cached
                }
                return
            }
            if cgImage != nil {
                cgImage = nil
            }
            let loaded = await ImageCache.shared.loadCGImage(urlString: urlString, maxPixelSize: maxPixelSize)
            if !Task.isCancelled {
                cgImage = loaded
            }
        }
    }
}

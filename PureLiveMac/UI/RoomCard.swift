import AppKit
import ImageIO
import SwiftUI

struct RoomCard: View {
    let room: LiveRoom
    let favorite: Bool
    let onOpen: () -> Void
    let onFavorite: () -> Void

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onOpen) {
                ZStack(alignment: .bottom) {
                    cover
                    HStack {
                        if room.isLive {
                            Text("LIVE")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(WhiteTheme.live)
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        } else {
                            Text("未开播")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.55))
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        }
                        Spacer()
                        if !watchingLabel.isEmpty {
                            Text(watchingLabel)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.72))
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        }
                    }
                    .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            HStack(alignment: .top, spacing: 10) {
                avatar
                VStack(alignment: .leading, spacing: 2) {
                    Text(room.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(WhiteTheme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 36, alignment: .topLeading)
                    Text(room.nick)
                        .font(.system(size: 12))
                        .foregroundStyle(WhiteTheme.secondary)
                        .lineLimit(1)
                    Text(metaLine)
                        .font(.system(size: 12))
                        .foregroundStyle(WhiteTheme.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if hovering || favorite {
                    Button(action: onFavorite) {
                        Image(systemName: favorite ? "heart.fill" : "heart")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(favorite ? WhiteTheme.live : WhiteTheme.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(favorite ? "取消关注" : "关注")
                }
            }
        }
        .onHover { hovering = $0 }
    }

    private var cover: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                CachedRemoteImage(url: URL(string: room.cover), maxPixel: 480)
            }
            .clipped()
            .opacity(room.isLive ? 1 : 0.72)
    }

    private var avatar: some View {
        CachedRemoteImage(url: URL(string: room.avatar), maxPixel: 64)
            .frame(width: 32, height: 32)
            .clipShape(Circle())
    }

    private var watchingLabel: String {
        WatchingFormat.text(room.watching)
    }

    private var metaLine: String {
        let watching = WatchingFormat.text(room.watching)
        if room.isLive, !watching.isEmpty {
            return "\(watching)人正在观看"
        }
        if !room.area.isEmpty { return room.area }
        return room.platform.title
    }
}

private struct CachedRemoteImage: View {
    let url: URL?
    var maxPixel: Int
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
            } else {
                WhiteTheme.chip
            }
        }
        .onAppear {
            if image == nil {
                image = RemoteImageCache.shared.cached(url, maxPixel: maxPixel)
            }
        }
        .task(id: "\(url?.absoluteString ?? "")-\(maxPixel)") {
            if let cached = RemoteImageCache.shared.cached(url, maxPixel: maxPixel) {
                image = cached
                return
            }
            image = await RemoteImageCache.shared.image(for: url, maxPixel: maxPixel)
        }
    }
}

@MainActor
private final class RemoteImageCache {
    static let shared = RemoteImageCache()
    private var memory: [String: NSImage] = [:]
    private var inflight: [String: Task<NSImage?, Never>] = [:]

    func cached(_ url: URL?, maxPixel: Int) -> NSImage? {
        guard let url else { return nil }
        return memory[Self.key(url, maxPixel: maxPixel)]
    }

    func image(for url: URL?, maxPixel: Int) async -> NSImage? {
        guard let url else { return nil }
        let key = Self.key(url, maxPixel: maxPixel)
        if let cached = memory[key] { return cached }
        if let task = inflight[key] { return await task.value }
        let task = Task<NSImage?, Never> {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                return await Task.detached(priority: .utility) {
                    Self.thumbnail(from: data, maxPixel: maxPixel)
                }.value
            } catch {
                return nil
            }
        }
        inflight[key] = task
        let image = await task.value
        inflight[key] = nil
        if let image {
            memory[key] = image
            if memory.count > 220, let first = memory.keys.first {
                memory.removeValue(forKey: first)
            }
        }
        return image
    }

    private static func key(_ url: URL, maxPixel: Int) -> String {
        "\(url.absoluteString)#\(maxPixel)"
    }

    nonisolated private static func thumbnail(from data: Data, maxPixel: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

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
                CachedRemoteImage(url: URL(string: room.cover))
            }
            .clipped()
            .opacity(room.isLive ? 1 : 0.72)
    }

    private var avatar: some View {
        CachedRemoteImage(url: URL(string: room.avatar))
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
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                WhiteTheme.chip
            }
        }
        .task(id: url?.absoluteString) {
            image = await RemoteImageCache.shared.image(for: url)
        }
    }
}

private actor RemoteImageCache {
    static let shared = RemoteImageCache()
    private var memory: [String: NSImage] = [:]
    private var inflight: [String: Task<NSImage?, Never>] = [:]

    func image(for url: URL?) async -> NSImage? {
        guard let url else { return nil }
        let key = url.absoluteString
        if let cached = memory[key] { return cached }
        if let task = inflight[key] { return await task.value }
        let task = Task<NSImage?, Never> {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                return NSImage(data: data)
            } catch {
                return nil
            }
        }
        inflight[key] = task
        let image = await task.value
        inflight[key] = nil
        if let image {
            memory[key] = image
            if memory.count > 180 {
                memory.removeValue(forKey: memory.keys.first ?? key)
            }
        }
        return image
    }
}

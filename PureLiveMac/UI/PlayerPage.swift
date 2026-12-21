import SwiftUI

struct PlayerPage: View {
    let room: LiveRoom
    var isActive: Bool = true
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var accounts: AccountStore
    @StateObject private var session = PlaybackSession()
    @State private var detail: LiveRoom?
    @State private var qualities: [LiveQuality] = []
    @State private var selectedQuality: LiveQuality?
    @State private var loading = true
    @State private var errorText: String?
    @State private var offline = false
    @State private var sleeping = false

    var onDetail: ((LiveRoom) -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if offline {
                    offlinePage
                } else {
                    PlayerSurface(session: session)
                    if sleeping || !isActive {
                        sleepPage
                    } else if loading {
                        ProgressView("正在进入直播间")
                            .tint(.white)
                            .foregroundStyle(.white)
                    } else if let message = errorText ?? session.errorText {
                        failurePage(message)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            metaBar
        }
        .background(ChromeTheme.content)
        .task(id: isActive) {
            if isActive {
                await start()
            } else {
                sleepPlayback()
            }
        }
        .onChange(of: accounts.accounts[room.platform]?.cookie ?? "") { _, _ in
            guard isActive else { return }
            Task { await start() }
        }
        .onDisappear { session.stop() }
    }

    private var current: LiveRoom { detail ?? room }

    private var metaBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(current.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ChromeTheme.text)
                        .lineLimit(2)
                    Text(metaLine)
                        .font(.system(size: 12))
                        .foregroundStyle(ChromeTheme.muted)
                }
                Spacer()
                Button(library.isFavorite(current) ? "已关注" : "关注") {
                    library.toggleFavorite(current)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ChromeTheme.accent)
            }

            if !offline {
                HStack(spacing: 12) {
                    if !qualities.isEmpty {
                        Picker("画质", selection: qualityBinding) {
                            ForEach(qualities) { quality in
                                Text(quality.name).tag(Optional(quality))
                            }
                        }
                        .frame(width: 160)
                    }
                    if session.lines.count > 1 {
                        Picker("线路", selection: lineBinding) {
                            ForEach(Array(session.lines.enumerated()), id: \.offset) { index, line in
                                Text(line.format == .hls ? "线路 \(index + 1) · HLS" : "线路 \(index + 1) · FLV")
                                    .tag(index)
                            }
                        }
                        .frame(width: 180)
                    }
                    Spacer()
                    Text(playbackStatusText)
                        .font(.system(size: 11))
                        .foregroundStyle(ChromeTheme.faint)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(ChromeTheme.content)
    }

    private var metaLine: String {
        var parts = [current.nick, current.platform.title]
        if current.isLive {
            parts.append("直播中")
        } else if current.status == .offline {
            parts.append("未开播")
        }
        parts.append(accounts.isLoggedIn(current.platform) ? "已登录" : "未登录")
        if !current.watching.isEmpty {
            parts.append(current.watching)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var playbackStatusText: String {
        if sleeping || !isActive { return "已休眠 · 停止解码" }
        if session.qualityName.isEmpty { return session.decoderText }
        return "\(session.qualityName) · \(session.decoderText)"
    }

    private var offlinePage: some View {
        VStack(spacing: 10) {
            Text("这个房间当前没有开播")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
            Text(current.nick)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private var sleepPage: some View {
        VStack(spacing: 8) {
            Text("已休眠")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
            Text("切回这个标签后继续播放")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.72))
    }

    private func sleepPlayback() {
        sleeping = true
        loading = false
        session.sleep()
    }

    private func failurePage(_ message: String) -> some View {
        VStack(spacing: 10) {
            Text(message)
                .foregroundStyle(.white)
            Button("重试") { Task { await start() } }
        }
    }

    private var qualityBinding: Binding<LiveQuality?> {
        Binding(
            get: { selectedQuality },
            set: { quality in
                selectedQuality = quality
                if let quality { Task { await play(quality) } }
            }
        )
    }

    private var lineBinding: Binding<Int> {
        Binding(
            get: { session.lineIndex },
            set: { session.selectLine($0) }
        )
    }

    private func start() async {
        sleeping = false
        loading = true
        errorText = nil
        offline = false
        do {
            let site = SiteRegistry.site(for: room.platform)
            let fresh = try await site.detail(for: room)
            detail = fresh
            library.remember(fresh)
            onDetail?(fresh)
            guard isActive else {
                sleepPlayback()
                return
            }
            guard fresh.isLive else {
                offline = true
                loading = false
                return
            }
            let list = try await site.qualities(for: fresh)
            guard isActive else {
                sleepPlayback()
                return
            }
            qualities = list.sorted { $0.sort > $1.sort }
            guard let best = SiteRegistry.highestQuality(in: qualities) else {
                throw SiteError.message("没有可用画质")
            }
            selectedQuality = best
            await play(best)
        } catch {
            errorText = error.localizedDescription
            loading = false
        }
    }

    private func play(_ quality: LiveQuality) async {
        guard isActive else { return }
        loading = true
        errorText = nil
        do {
            let site = SiteRegistry.site(for: room.platform)
            let resolution = try await site.resolve(room: detail ?? room, quality: quality)
            guard isActive else {
                sleepPlayback()
                return
            }
            session.play(resolution: resolution)
            if let granted = qualities.first(where: { $0.name == resolution.appliedQualityName }) {
                selectedQuality = granted
            }
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }
}

import AppKit
import SwiftUI

struct PlayerPage: View {
    let room: LiveRoom
    var isActive: Bool = true
    var onBack: () -> Void
    var onDetail: ((LiveRoom) -> Void)? = nil
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var accounts: AccountStore
    @StateObject private var session = PlaybackSession()
    @State private var detail: LiveRoom?
    @State private var qualities: [LiveQuality] = []
    @State private var selectedQuality: LiveQuality?
    @State private var loading = true
    @State private var errorText: String?
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var lastResolution: PlayResolution?
    @State private var lastQuality: LiveQuality?

    var body: some View {
        ZStack(alignment: .bottom) {
            if isActive {
                PlayerSurface(
                    session: session,
                    usesAVPlayer: session.usesAVPlayer,
                    usesFLVFallback: session.usesFLVFallback,
                    usesLibmpv: session.usesLibmpv
                )
            } else {
                Color.black
            }
            if isActive && loading {
                ProgressView("正在获取最高画质")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if isActive, let errorText = errorText ?? session.errorText {
                VStack(spacing: 10) {
                    Text(errorText)
                        .foregroundStyle(.white)
                    Button("重试") { Task { await start() } }
                    Button("返回选台", action: leave)
                }
            }
            if isActive && showControls {
                controlBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .background(WhiteTheme.canvas)
        .onHover { inside in
            if inside && isActive { revealControls() }
        }
        .task(id: isActive) {
            if isActive {
                await start()
            } else {
                sleepPlayback()
            }
        }
        .onChange(of: accounts.accounts[room.platform]?.cookie ?? "") { _, _ in
            if isActive {
                Task { await start() }
            }
        }
        .onDisappear {
            hideTask?.cancel()
            session.stop()
        }
    }

    private var controlBar: some View {
        HStack(spacing: 14) {
            Button {
                session.togglePause()
            } label: {
                Image(systemName: session.paused ? "play.fill" : "pause.fill")
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            Button {
                session.toggleMute()
            } label: {
                Image(systemName: session.muted || session.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            Slider(
                value: Binding(
                    get: { Double(session.muted ? 0 : session.volume) },
                    set: { session.setVolume(Float($0)) }
                ),
                in: 0...1
            )
            .frame(width: 90)
            .tint(.white)

            Text("LIVE")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(WhiteTheme.live)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

            Text(watchingText)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.9))

            Spacer()

            if !qualities.isEmpty {
                Menu {
                    ForEach(qualities) { quality in
                        Button(quality.name) {
                            selectedQuality = quality
                            Task { await play(quality) }
                        }
                    }
                    if session.lines.count > 1 {
                        Divider()
                        ForEach(Array(session.lines.enumerated()), id: \.offset) { index, line in
                            Button(line.format == .hls ? "线路 \(index + 1) · HLS" : "线路 \(index + 1) · FLV") {
                                session.selectLine(index)
                            }
                        }
                    }
                } label: {
                    Text(session.qualityName.isEmpty ? "画质" : session.qualityName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.white.opacity(0.7), lineWidth: 1)
                        )
                }
                .menuStyle(.borderlessButton)
            }

            Button {
                library.toggleFavorite(detail ?? room)
            } label: {
                Image(systemName: library.isFavorite(detail ?? room) ? "heart.fill" : "heart")
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            Button {
                NSApp.keyWindow?.toggleFullScreen(nil)
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
        )
    }

    private var watchingText: String {
        let raw = detail?.watching ?? room.watching
        let formatted = WatchingFormat.text(raw)
        return formatted.isEmpty ? "" : "\(formatted)人正在观看"
    }

    private func revealControls() {
        showControls = true
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            if ScreenshotDemo.enabled { return }
            showControls = false
        }
    }

    private func leave() {
        session.stop()
        onBack()
    }

    private func sleepPlayback() {
        hideTask?.cancel()
        loading = false
        session.sleep()
    }

    private func start() async {
        errorText = nil
        if let lastResolution, let lastQuality {
            selectedQuality = lastQuality
            session.play(resolution: lastResolution)
            loading = false
            revealControls()
        } else {
            loading = true
        }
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
            guard fresh.isLive else { throw SiteError.message("这个房间当前没有开播") }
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
        }
        loading = false
        if isActive { revealControls() }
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
            // Reopening a room starts the cached 原画 line immediately. Refreshing
            // the same quality must not stop and flush that picture, or the
            // viewer sees a black stall while the second open catches up.
            let alreadyShowingSameQuality = lastQuality?.id == quality.id
                && lastResolution?.appliedQualityName == resolution.appliedQualityName
                && session.qualityName == resolution.appliedQualityName
                && session.errorText == nil
            if alreadyShowingSameQuality {
                lastResolution = resolution
                lastQuality = quality
            } else {
                session.play(resolution: resolution)
                lastResolution = resolution
                lastQuality = quality
            }
            if let granted = qualities.first(where: { $0.name == resolution.appliedQualityName }) {
                selectedQuality = granted
            }
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }
}

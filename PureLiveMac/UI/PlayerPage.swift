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
    @State private var videoFullscreen = false
    @State private var hoveringControls = false
    @State private var volumeExpanded = false
    @State private var pointerInside = false
    @State private var keyMonitor: Any?
    @State private var refreshing = false

    var body: some View {
        windowedStage
            .background(
                VideoFullscreenCover(
                    isPresented: videoFullscreen && isActive,
                    content: fullscreenStage,
                    onDismiss: { exitVideoFullscreen() }
                )
            )
            .task(id: isActive) {
                if isActive {
                    installKeyMonitor()
                    await start()
                } else {
                    removeKeyMonitor()
                    exitVideoFullscreen()
                    sleepPlayback()
                }
            }
            .onChange(of: accounts.accounts[room.platform]?.cookie ?? "") { _, _ in
                Task { await start() }
            }
            .onChange(of: session.paused) { _, paused in
                if paused { revealControls(autoHide: false) }
                else { scheduleHide() }
            }
            .onDisappear {
                hideTask?.cancel()
                removeKeyMonitor()
                exitVideoFullscreen()
                session.stop()
            }
    }

    private var windowedStage: some View {
        playerCanvas(ownsDisplay: !videoFullscreen, fullscreen: false)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .background(WhiteTheme.canvas)
    }

    private var fullscreenStage: some View {
        playerCanvas(ownsDisplay: true, fullscreen: true)
            .environmentObject(library)
            .environmentObject(accounts)
            .preferredColorScheme(.dark)
    }

    private func playerCanvas(ownsDisplay: Bool, fullscreen: Bool) -> some View {
        ZStack(alignment: .bottom) {
            PlayerSurface(
                session: session,
                ownsDisplay: ownsDisplay && isActive,
                onPointerActivity: {
                    pointerInside = true
                    revealControls()
                },
                onPointerExit: {
                    pointerInside = false
                    hoveringControls = false
                    scheduleHide()
                },
                onClick: {
                    guard isActive, errorText == nil, session.errorText == nil else { return }
                    session.togglePause()
                    revealControls(autoHide: !session.paused)
                },
                onDoubleClick: {
                    guard isActive else { return }
                    toggleVideoFullscreen()
                }
            )
            if !isActive {
                Color.black
            } else if loading {
                ProgressView("正在获取最高画质")
                    .tint(.white)
                    .foregroundStyle(.white)
            } else if let errorText = errorText ?? session.errorText {
                VStack(spacing: 10) {
                    Text(errorText)
                        .foregroundStyle(.white)
                    Button("重试") { Task { await start() } }
                    Button("返回选台", action: leave)
                }
            }

            if isActive && session.paused && errorText == nil && session.errorText == nil && !loading {
                Button {
                    session.togglePause()
                    revealControls()
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 72, height: 72)
                        .background(Color.black.opacity(0.55))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放")
            }

            if isActive && showControls {
                controlOverlay(fullscreen: fullscreen)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .animation(.easeInOut(duration: 0.18), value: showControls)
        .onHover { inside in
            pointerInside = inside
            if inside && isActive { revealControls() }
            if !inside {
                hoveringControls = false
                scheduleHide()
            }
        }
    }

    private func controlOverlay(fullscreen: Bool) -> some View {
        VStack(spacing: 0) {
            topChrome(fullscreen: fullscreen)
            Spacer()
            controlBar(fullscreen: fullscreen)
        }
        .onHover { inside in
            hoveringControls = inside
            if inside {
                revealControls(autoHide: false)
            } else {
                scheduleHide()
            }
        }
    }

    private func topChrome(fullscreen: Bool) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(detail?.title ?? room.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(detail?.nick ?? room.nick)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
            }
            Spacer()
            if fullscreen {
                Button("退出全屏") { exitVideoFullscreen() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.16))
                    .clipShape(Capsule())
                    .accessibilityIdentifier("player.exitFullscreen")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 28)
        .background(
            LinearGradient(colors: [.black.opacity(0.62), .clear], startPoint: .top, endPoint: .bottom)
        )
    }

    private func controlBar(fullscreen: Bool) -> some View {
        HStack(spacing: 14) {
            Button {
                session.togglePause()
                revealControls(autoHide: !session.paused)
            } label: {
                Image(systemName: session.paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help(session.paused ? "播放" : "暂停")
            .accessibilityLabel(session.paused ? "播放" : "暂停")
            .accessibilityIdentifier("player.pause")

            HStack(spacing: 8) {
                Button {
                    session.toggleMute()
                    revealControls(autoHide: false)
                } label: {
                    Image(systemName: session.muted || session.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help(session.muted ? "取消静音" : "静音")
                .accessibilityIdentifier("player.mute")

                if volumeExpanded || hoveringControls {
                    Slider(
                        value: Binding(
                            get: { Double(session.muted ? 0 : session.volume) },
                            set: {
                                session.setVolume(Float($0))
                                revealControls(autoHide: false)
                            }
                        ),
                        in: 0...1
                    )
                    .frame(width: 90)
                    .tint(.white)
                    .accessibilityIdentifier("player.volume")
                }
            }
            .onHover { inside in
                volumeExpanded = inside
                if inside { revealControls(autoHide: false) }
            }

            liveBadge

            Text(watchingText)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.9))

            Button {
                Task { await refreshPlayback() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .rotationEffect(.degrees(refreshing ? 360 : 0))
                    .animation(refreshing ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default, value: refreshing)
            }
            .buttonStyle(.plain)
            .disabled(refreshing)
            .help("刷新到直播最新画面")
            .accessibilityLabel("刷新")
            .accessibilityIdentifier("player.refresh")

            Spacer()

            if !qualities.isEmpty {
                Menu {
                    ForEach(qualities) { quality in
                        Button(quality.name) {
                            selectedQuality = quality
                            Task { await play(quality) }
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
                .accessibilityIdentifier("player.quality")
            }

            Button {
                library.toggleFavorite(detail ?? room)
            } label: {
                Image(systemName: library.isFavorite(detail ?? room) ? "heart.fill" : "heart")
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            Button {
                toggleVideoFullscreen()
            } label: {
                Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help(fullscreen ? "退出全屏" : "全屏")
            .accessibilityLabel(fullscreen ? "退出全屏" : "全屏")
            .accessibilityIdentifier("player.fullscreen")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
        )
    }

    private var liveBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.white)
                .frame(width: 6, height: 6)
            Text(session.paused ? "已暂停" : "LIVE")
                .font(.system(size: 11, weight: .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(session.paused ? Color.white.opacity(0.22) : WhiteTheme.live)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .accessibilityIdentifier("player.live")
    }

    private var watchingText: String {
        let raw = detail?.watching ?? room.watching
        let formatted = WatchingFormat.text(raw)
        return formatted.isEmpty ? "" : "\(formatted)人正在观看"
    }

    private func revealControls(autoHide: Bool = true) {
        showControls = true
        NSCursor.unhide()
        hideTask?.cancel()
        guard autoHide else { return }
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            if ScreenshotDemo.enabled { return }
            if session.paused { return }
            if hoveringControls { return }
            showControls = false
            if videoFullscreen && pointerInside {
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
    }

    private func toggleVideoFullscreen() {
        if videoFullscreen {
            exitVideoFullscreen()
        } else {
            enterVideoFullscreen()
        }
    }

    private func enterVideoFullscreen() {
        videoFullscreen = true
        revealControls()
    }

    private func exitVideoFullscreen() {
        guard videoFullscreen else { return }
        videoFullscreen = false
        NSCursor.unhide()
        revealControls()
    }

    private func leave() {
        session.stop()
        onBack()
    }

    private func sleepPlayback() {
        hideTask?.cancel()
        loading = false
        lastResolution = nil
        lastQuality = nil
        session.sleep()
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard isActive else { return event }
            if event.keyCode == 53, videoFullscreen {
                exitVideoFullscreen()
                return nil
            }
            if event.modifierFlags.contains(.command) { return event }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case " ":
                session.togglePause()
                revealControls(autoHide: !session.paused)
                return nil
            case "f":
                toggleVideoFullscreen()
                return nil
            case "m":
                session.toggleMute()
                revealControls()
                return nil
            case "r":
                Task { await refreshPlayback() }
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func start() async {
        loading = true
        errorText = nil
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

    private func refreshPlayback() async {
        guard isActive, !refreshing else { return }
        refreshing = true
        revealControls(autoHide: false)
        errorText = nil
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
            let resolution = try await site.resolve(room: fresh, quality: best)
            guard isActive else {
                sleepPlayback()
                return
            }
            // Reopen at the live edge. Keep the current picture until the new
            // keyframe arrives, and stay on the highest granted quality.
            session.play(resolution: resolution, reopen: true)
            lastResolution = resolution
            lastQuality = best
            if let granted = qualities.first(where: { $0.name == resolution.appliedQualityName }) {
                selectedQuality = granted
            }
        } catch {
            errorText = error.localizedDescription
        }
        refreshing = false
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
            // Refreshing the same 原画 must not stop and flush a picture that is
            // already playing, or the viewer sees a black stall.
            let alreadyShowingSameQuality = lastQuality?.id == quality.id
                && lastResolution?.appliedQualityName == resolution.appliedQualityName
                && session.qualityName == resolution.appliedQualityName
                && session.errorText == nil
                && session.statusText != "已休眠"
                && session.decoderText != "停止解码"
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

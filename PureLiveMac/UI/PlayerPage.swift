import AppKit
import SwiftUI

@MainActor
final class ControlsAutoHideController {
    private let delay: TimeInterval
    private let pollInterval: TimeInterval
    private let clock: () -> TimeInterval
    private let mouseLocation: () -> CGPoint
    private var lastActivityTime: TimeInterval = 0
    private var lastMouseLocation: CGPoint?
    private var isHoveringControls = false
    private var scheduledWorkItem: DispatchWorkItem?
    private var generation: UInt64 = 0
    private var onHide: (() -> Void)?

    private(set) var scheduleCount = 0

    init(
        delay: TimeInterval = 3.2,
        pollInterval: TimeInterval = 1.6,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        mouseLocation: @escaping () -> CGPoint = { NSEvent.mouseLocation }
    ) {
        self.delay = delay
        self.pollInterval = pollInterval
        self.clock = clock
        self.mouseLocation = mouseLocation
    }

    var hoveringControls: Bool { isHoveringControls }

    func setHoveringControls(_ hovering: Bool, onHide: @escaping () -> Void) {
        guard isHoveringControls != hovering else { return }
        isHoveringControls = hovering
        if hovering {
            cancelTimer()
        } else {
            bump(onHide: onHide)
        }
    }

    func bump(onHide: @escaping () -> Void) {
        self.onHide = onHide
        lastActivityTime = clock()
        lastMouseLocation = mouseLocation()
        guard !isHoveringControls else {
            cancelTimer()
            return
        }
        guard scheduledWorkItem == nil else { return }
        armTimer(after: min(pollInterval, delay))
    }

    func cancel() {
        cancelTimer()
        isHoveringControls = false
        lastMouseLocation = nil
        onHide = nil
    }

    private func cancelTimer() {
        generation &+= 1
        scheduledWorkItem?.cancel()
        scheduledWorkItem = nil
    }

    private func armTimer(after interval: TimeInterval) {
        cancelTimer()
        scheduleCount += 1
        let token = generation
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.handleTimerFired(token: token)
            }
        }
        scheduledWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, interval), execute: item)
    }

    internal func handleTimerFired(token: UInt64? = nil) {
        if let token, token != generation { return }
        scheduledWorkItem = nil
        guard !isHoveringControls else { return }
        let now = clock()
        let currentMouse = mouseLocation()
        if let prev = lastMouseLocation, hypot(currentMouse.x - prev.x, currentMouse.y - prev.y) >= 3.0 {
            lastMouseLocation = currentMouse
            lastActivityTime = now
            armTimer(after: min(pollInterval, delay))
            return
        }
        lastMouseLocation = currentMouse
        let elapsed = now - lastActivityTime
        if elapsed >= delay - 0.05 {
            onHide?()
            return
        }
        armTimer(after: min(pollInterval, max(0.05, delay - elapsed)))
    }
}

struct PlayerPage: View {
    let room: LiveRoom
    var isActive: Bool = true
    var isFullScreen: Bool = false
    var onToggleFullScreen: (() -> Void)? = nil
    var onBack: () -> Void
    var onDetail: ((LiveRoom) -> Void)? = nil
    var onPiPChanged: ((Bool) -> Void)? = nil

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var accounts: AccountStore
    @EnvironmentObject private var preferences: AppPreferences
    @StateObject private var session = PlaybackSession()

    @State private var detail: LiveRoom?
    @State private var qualities: [LiveQuality] = []
    @State private var selectedQuality: LiveQuality?
    @State private var loading = true
    @State private var errorText: String?
    @State private var showControls = true
    @State private var showStatsHUD = false
    @State private var controlsAutoHide = ControlsAutoHideController()
    @State private var lastResolution: PlayResolution?
    @State private var lastQuality: LiveQuality?

    private var activeRoom: LiveRoom { detail ?? room }

    var body: some View {
        ZStack {
            Color.black

            PlayerSurface(
                session: session,
                isInteractive: isActive,
                controlsVisible: showControls,
                onPointerActivity: {
                    if isActive { revealControls() }
                },
                onDoubleClick: {
                    if isActive { toggleFullScreen() }
                }
            )
            .opacity(isActive || session.pipManager.isPiPActive ? 1 : 0)

            if isActive && session.pipManager.isPiPActive {
                VStack(spacing: 12) {
                    Image(systemName: "pip.fill")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(.white.opacity(0.65))
                    Text("正在画中画中播放")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Button("返回主窗口") {
                        session.pipManager.stopPiP()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.84))
                .environment(\.colorScheme, .dark)
            }

            if isActive && loading {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("正在获取最高画质")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(AppleTheme.playerHUDFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(AppleTheme.playerHUDBorder, lineWidth: 0.5)
                )
                .environment(\.colorScheme, .dark)
                .tint(.white)
            } else if isActive, let error = errorText ?? session.errorText {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(.yellow.opacity(0.9))
                    Text(error)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button("重试") {
                            Task { await start() }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("返回选台", action: leave)
                            .buttonStyle(.bordered)
                    }
                }
                .padding(22)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppleTheme.playerHUDFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(AppleTheme.playerHUDBorder, lineWidth: 0.5)
                )
                .environment(\.colorScheme, .dark)
            }

            if isActive {
                VStack(spacing: 0) {
                    if showControls || loading {
                        topOverlayBar
                            .transition(.opacity)
                    }
                    HStack(alignment: .top) {
                        if showStatsHUD {
                            PlaybackStatsHUD(snapshot: session.stats)
                                .padding(.leading, 20)
                                .padding(.top, 10)
                                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
                        }
                        Spacer()
                    }
                    Spacer(minLength: 0)
                    if showControls || errorText != nil || session.errorText != nil {
                        bottomControlDock
                            .padding(.horizontal, 20)
                            .padding(.bottom, 20)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .environment(\.colorScheme, .dark)
                .animation(.easeInOut(duration: 0.18), value: showControls)
                .animation(.snappy(duration: 0.2), value: showStatsHUD)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .background(
            PlayerKeyMonitor(isActive: isActive) { action in
                handleShortcut(action)
            }
        )
        .onAppear {
            showStatsHUD = preferences.showStatsHUD
            session.setStatsEnabled(isActive && showStatsHUD)
            session.setLatencyProfile(preferences.latencyProfile)
            session.setAspectFill(preferences.preferredAspectFill)
        }
        .onChange(of: preferences.latencyProfile) { _, newProfile in
            session.setLatencyProfile(newProfile)
        }
        .onChange(of: preferences.showStatsHUD) { _, newValue in
            showStatsHUD = newValue
            session.setStatsEnabled(isActive && newValue)
        }
        .onChange(of: showStatsHUD) { _, newValue in
            session.setStatsEnabled(isActive && newValue)
        }
        .onChange(of: session.pipManager.isPiPActive) { _, pipActive in
            onPiPChanged?(pipActive)
            if !pipActive && !isActive {
                sleepPlayback()
            }
        }
        .task(id: isActive) {
            if isActive {
                showStatsHUD = preferences.showStatsHUD
                session.setStatsEnabled(showStatsHUD)
                if session.statusText == "尚未播放" || session.statusText == "已休眠" || lastResolution == nil {
                    await start()
                } else {
                    revealControls()
                }
            } else {
                controlsAutoHide.cancel()
                session.setStatsEnabled(false)
                if !session.pipManager.isPiPActive {
                    sleepPlayback()
                }
            }
        }
        .onChange(of: accounts.accounts[room.platform]?.cookie ?? "") { _, _ in
            guard isActive else { return }
            Task { await start() }
        }
        .onDisappear {
            controlsAutoHide.cancel()
            session.setStatsEnabled(false)
            if !session.pipManager.isPiPActive {
                session.pipManager.reset()
                session.stop()
            }
        }
    }

    // MARK: - Minimal Top Overlay

    private var topOverlayBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(activeRoom.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(activeRoom.nick.isEmpty ? activeRoom.platform.title : activeRoom.nick)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)

                    if !watchingText.isEmpty {
                        Text("·")
                            .foregroundStyle(.white.opacity(0.45))
                        Text(watchingText)
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
            }

            Button {
                library.toggleFavorite(activeRoom)
                revealControls()
            } label: {
                Image(systemName: library.isFavorite(activeRoom) ? "heart.fill" : "heart")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(library.isFavorite(activeRoom) ? AppleTheme.liveRed : .white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(library.isFavorite(activeRoom) ? "取消关注" : "关注")

            Spacer(minLength: 16)

            Button {
                showStatsHUD.toggle()
                revealControls()
            } label: {
                Image(systemName: showStatsHUD ? "info.circle.fill" : "info.circle")
                    .font(.system(size: 14.5))
                    .foregroundStyle(.white.opacity(showStatsHUD ? 1.0 : 0.78))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("诊断信息 (I)")
        }
        .padding(.horizontal, 20)
        .padding(.top, isFullScreen ? 22 : 14)
        .padding(.bottom, 26)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.68), Color.black.opacity(0.28), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Compact High-Readability Bottom Control Dock

    private var bottomControlDock: some View {
        HStack(spacing: 12) {
            Button {
                session.togglePause()
                revealControls()
            } label: {
                Image(systemName: session.paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("播放/暂停 (Space)")

            Button {
                session.toggleMute()
                revealControls()
            } label: {
                Image(systemName: volumeIcon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("静音 (M)")

            Slider(
                value: Binding(
                    get: { Double(session.muted ? 0 : session.volume) },
                    set: {
                        session.setVolume(Float($0))
                        revealControls()
                    }
                ),
                in: 0...1
            )
            .controlSize(.small)
            .frame(width: 76)
            .tint(.white)

            Button {
                session.jumpToLiveEdge()
                revealControls()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(session.isCatchingUp ? Color.orange : AppleTheme.liveRed)
                        .frame(width: 6, height: 6)
                    Text(session.isCatchingUp ? "缓冲中" : "LIVE")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.12))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("回到直播前沿")

            Spacer(minLength: 10)

            if !qualities.isEmpty {
                Menu {
                    ForEach(qualities) { quality in
                        Button {
                            selectedQuality = quality
                            Task { await play(quality) }
                        } label: {
                            if quality.name == session.qualityName || quality.id == selectedQuality?.id {
                                Label(quality.name, systemImage: "checkmark")
                            } else {
                                Text(quality.name)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(session.qualityName.isEmpty ? "画质" : session.qualityName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.78))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("切换画质")
            }

            Menu {
                if session.lines.count > 1 {
                    Menu("切换线路") {
                        ForEach(Array(session.lines.enumerated()), id: \.offset) { index, line in
                            Button {
                                session.selectLine(index)
                            } label: {
                                if index == session.lineIndex {
                                    Label(line.displayLabel, systemImage: "checkmark")
                                } else {
                                    Text(line.displayLabel)
                                }
                            }
                        }
                    }
                }

                Menu("延迟模式") {
                    ForEach(LatencyProfile.allCases) { profile in
                        Button {
                            preferences.latencyProfile = profile
                        } label: {
                            if profile == preferences.latencyProfile {
                                Label(profile.title, systemImage: "checkmark")
                            } else {
                                Text(profile.title)
                            }
                        }
                    }
                }

                Divider()

                Button {
                    session.toggleAspectFill()
                } label: {
                    Label(session.aspectFill ? "适应窗口" : "铺满画面", systemImage: session.aspectFill ? "rectangle.inset.filled" : "arrow.up.left.and.arrow.down.right")
                }

                Button {
                    session.reloadCurrentLine()
                } label: {
                    Label("刷新重连", systemImage: "arrow.clockwise")
                }

                Button {
                    showStatsHUD.toggle()
                } label: {
                    Label(showStatsHUD ? "隐藏诊断信息" : "显示诊断信息", systemImage: "info.circle")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多选项")

            Button {
                session.pipManager.togglePiP()
                revealControls()
            } label: {
                Image(systemName: session.pipManager.isPiPActive ? "pip.exit" : "pip.enter")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(session.pipManager.isPiPPossible || session.pipManager.isPiPActive ? .white.opacity(0.94) : .white.opacity(0.38))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!session.pipManager.isPiPPossible && !session.pipManager.isPiPActive)
            .help("画中画 (P)")

            Button {
                toggleFullScreen()
                revealControls()
            } label: {
                Image(systemName: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isFullScreen ? "退出全屏 (F / Esc)" : "全屏 (F)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 640)
        .foregroundStyle(.white)
        .tint(.white)
        .environment(\.colorScheme, .dark)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(AppleTheme.playerHUDFill)
                .shadow(color: .black.opacity(0.32), radius: 8, x: 0, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(AppleTheme.playerHUDBorder, lineWidth: 0.5)
        )
        .background(
            BoundaryHoverView(isEnabled: isActive) { hovering in
                if hovering && !showControls {
                    showControls = true
                }
                controlsAutoHide.setHoveringControls(hovering) {
                    if ScreenshotDemo.enabled { return }
                    if showControls {
                        showControls = false
                    }
                    if isFullScreen && isActive && !controlsAutoHide.hoveringControls {
                        NSCursor.setHiddenUntilMouseMoves(true)
                    }
                }
            }
        )
    }

    private var volumeIcon: String {
        if session.muted || session.volume <= 0.001 {
            return "speaker.slash.fill"
        } else if session.volume < 0.45 {
            return "speaker.wave.1.fill"
        }
        return "speaker.wave.2.fill"
    }

    private var watchingText: String {
        let formatted = WatchingFormat.text(activeRoom.watching)
        return formatted.isEmpty ? "" : "\(formatted) 观看"
    }

    // MARK: - Actions

    private func revealControls() {
        if !showControls {
            showControls = true
        }
        controlsAutoHide.bump {
            if ScreenshotDemo.enabled { return }
            if showControls {
                showControls = false
            }
            if isFullScreen && isActive && !controlsAutoHide.hoveringControls {
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
    }

    private func toggleFullScreen() {
        if let onToggleFullScreen {
            onToggleFullScreen()
        } else {
            NSApp.keyWindow?.toggleFullScreen(nil)
        }
    }

    private func handleShortcut(_ action: PlayerShortcutAction) {
        switch action {
        case .togglePause:
            session.togglePause()
            revealControls()
        case .toggleMute:
            session.toggleMute()
            revealControls()
        case .toggleFullScreen:
            toggleFullScreen()
        case .togglePiP:
            session.pipManager.togglePiP()
        case .reload:
            session.reloadCurrentLine()
            revealControls()
        case .toggleStats:
            showStatsHUD.toggle()
        case .volumeDelta(let delta):
            session.setVolume(session.volume + delta)
            revealControls()
        case .escape:
            if isFullScreen {
                toggleFullScreen()
            } else if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            } else {
                leave()
            }
        }
    }

    private func leave() {
        session.pipManager.stopPiP()
        session.stop()
        onBack()
    }

    private func sleepPlayback() {
        controlsAutoHide.cancel()
        session.setStatsEnabled(false)
        loading = false
        lastResolution = nil
        lastQuality = nil
        session.sleep()
    }

    private func start() async {
        loading = true
        errorText = nil
        do {
            let site = SiteRegistry.site(for: room.platform)
            let rawFresh = try await site.detail(for: room)
            let fresh = room.merged(with: rawFresh)
            detail = fresh
            library.remember(fresh)
            onDetail?(fresh)
            guard isActive else {
                if !session.pipManager.isPiPActive { sleepPlayback() }
                return
            }
            guard fresh.isLive else { throw SiteError.message("这个房间当前没有开播") }
            let list = try await site.qualities(for: fresh)
            guard isActive else {
                if !session.pipManager.isPiPActive { sleepPlayback() }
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
            let targetRoom = detail ?? room
            let resolution = try await site.resolve(room: targetRoom, quality: quality)
            guard isActive else {
                if !session.pipManager.isPiPActive { sleepPlayback() }
                return
            }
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
                let renewClosure: () async throws -> PlayLine? = {
                    let freshRes = try await site.resolve(room: targetRoom, quality: quality)
                    return freshRes.lines.first(where: { $0.format == .flv }) ?? freshRes.lines.first
                }
                session.play(resolution: resolution, renewLine: renewClosure)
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

// MARK: - Optional Diagnostics HUD

private struct PlaybackStatsHUD: View {
    let snapshot: PlaybackMetricsSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            statRow("分辨率", snapshot.resolutionText)
            statRow("解码", snapshot.codecLabel)
            statRow("协议", snapshot.formatLabel)
            statRow("帧率", snapshot.fps > 0 ? String(format: "%.1f fps", snapshot.fps) : "—")
            statRow("码率", snapshot.bitrateKbps > 0 ? String(format: "%.0f kbps", snapshot.bitrateKbps) : "—")
            statRow(
                "缓冲",
                snapshot.targetBufferSeconds > 0
                    ? String(format: "%.2f / %.2f s", snapshot.bufferSeconds, snapshot.targetBufferSeconds)
                    : String(format: "%.2f s", snapshot.bufferSeconds)
            )
            if snapshot.reorderDelayMs > 0 {
                statRow("B帧", "\(snapshot.reorderDelayMs) ms")
            }
            statRow("倍速", String(format: "%.2f×%@", snapshot.playbackRate, snapshot.isCatchingUp ? " 缓冲" : ""))
            statRow("丢帧", "\(snapshot.droppedFrames) / \(snapshot.totalFrames)")
            if let ms = snapshot.firstFrameMs {
                statRow("首帧", "\(ms) ms")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 220, alignment: .leading)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AppleTheme.playerHUDFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AppleTheme.playerHUDBorder, lineWidth: 0.5)
        )
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.62))
                .frame(width: 44, alignment: .leading)
            Text(value)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.95))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Scoped Keyboard Shortcut Monitor

private enum PlayerShortcutAction {
    case togglePause
    case toggleMute
    case toggleFullScreen
    case togglePiP
    case reload
    case toggleStats
    case volumeDelta(Float)
    case escape
}

private struct PlayerKeyMonitor: NSViewRepresentable {
    var isActive: Bool
    var onAction: (PlayerShortcutAction) -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.isActive = isActive
        view.onAction = onAction
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.isActive = isActive
        nsView.onAction = onAction
    }

    final class MonitorView: NSView {
        var isActive = false {
            didSet {
                if oldValue != isActive {
                    syncMonitor()
                }
            }
        }
        var onAction: ((PlayerShortcutAction) -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncMonitor()
        }

        override func removeFromSuperview() {
            removeMonitor()
            super.removeFromSuperview()
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func syncMonitor() {
            if isActive && window != nil {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self, self.isActive else { return event }
                    if self.handle(event) {
                        return nil
                    }
                    return event
                }
            } else {
                removeMonitor()
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView {
                return false
            }
            if let attachedSheet = NSApp.keyWindow?.attachedSheet, attachedSheet.isVisible {
                return false
            }
            let disallowed: NSEvent.ModifierFlags = [.command, .control, .option]
            if !event.modifierFlags.intersection(disallowed).isEmpty {
                return false
            }
            switch event.keyCode {
            case 49: // Space
                onAction?(.togglePause)
                return true
            case 53: // Escape
                onAction?(.escape)
                return true
            case 126: // Up arrow
                onAction?(.volumeDelta(0.1))
                return true
            case 125: // Down arrow
                onAction?(.volumeDelta(-0.1))
                return true
            default:
                break
            }
            guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return false }
            switch chars {
            case "m":
                onAction?(.toggleMute)
                return true
            case "f":
                onAction?(.toggleFullScreen)
                return true
            case "p":
                onAction?(.togglePiP)
                return true
            case "r":
                onAction?(.reload)
                return true
            case "i":
                onAction?(.toggleStats)
                return true
            default:
                return false
            }
        }
    }
}

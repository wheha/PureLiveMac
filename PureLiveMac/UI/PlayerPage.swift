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
    @EnvironmentObject private var commandCenter: AppCommandCenter
    @StateObject private var session = PlaybackSession()

    @State private var playerOwnerID = UUID()
    @State private var mediaRemote = MediaRemoteController()
    @State private var osdIcon: String?
    @State private var osdMessage: String?
    @State private var osdDismissItem: DispatchWorkItem?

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

    private struct PlayerCommandSyncKey: Equatable {
        var isActive: Bool
        var isFullScreen: Bool
        var paused: Bool
        var muted: Bool
        var aspectFill: Bool
        var canPiP: Bool
        var isPiPActive: Bool
        var isFavorite: Bool
        var showStatsHUD: Bool
        var qualityCount: Int
        var lineCount: Int
        var title: String
        var nick: String
    }

    private var commandSyncKey: PlayerCommandSyncKey {
        PlayerCommandSyncKey(
            isActive: isActive,
            isFullScreen: isFullScreen,
            paused: session.paused,
            muted: session.muted,
            aspectFill: session.aspectFill,
            canPiP: session.pipManager.isPiPPossible,
            isPiPActive: session.pipManager.isPiPActive,
            isFavorite: library.isFavorite(activeRoom),
            showStatsHUD: showStatsHUD,
            qualityCount: qualities.count,
            lineCount: session.lines.count,
            title: activeRoom.title,
            nick: activeRoom.nick
        )
    }

    private struct AudienceRefreshKey: Equatable {
        var isActive: Bool
        var roomID: String
        var platform: LivePlatform
        var isLive: Bool
        var hasPlayback: Bool
    }

    private var audienceRefreshKey: AudienceRefreshKey {
        AudienceRefreshKey(
            isActive: isActive,
            roomID: activeRoom.id,
            platform: activeRoom.platform,
            isLive: activeRoom.isLive,
            hasPlayback: lastResolution != nil && !loading && errorText == nil && session.errorText == nil
        )
    }

    var body: some View {
        playerObservedStage
            .task(id: isActive) {
                if isActive {
                    wireCommandCenterIfActive()
                    syncCommandCenterPlayerState()
                    showStatsHUD = preferences.showStatsHUD
                    session.setStatsEnabled(showStatsHUD)
                    if session.statusText == "尚未播放" || session.statusText == "已休眠" || lastResolution == nil {
                        await start()
                    } else {
                        revealControls()
                        syncMediaRemote()
                    }
                } else {
                    commandCenter.releasePlayerOwner(playerOwnerID)
                    controlsAutoHide.cancel()
                    clearOSD()
                    session.setStatsEnabled(false)
                    if !session.pipManager.isPiPActive {
                        sleepPlayback()
                    } else {
                        syncMediaRemote()
                    }
                }
            }
            .task(id: audienceRefreshKey) {
                guard audienceRefreshKey.isActive,
                      audienceRefreshKey.isLive,
                      audienceRefreshKey.hasPlayback,
                      audienceRefreshKey.platform == .bilibili else {
                    return
                }
                let targetRoom = activeRoom
                let targetID = targetRoom.id
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(nanoseconds: 45_000_000_000)
                    } catch {
                        break
                    }
                    guard !Task.isCancelled else { break }
                    let result = await SiteRegistry.bilibili.refreshAudience(for: targetRoom)
                    guard !Task.isCancelled else { break }
                    switch result {
                    case .updated(let snapshot):
                        var updated = detail ?? room
                        guard updated.id == targetID else { return }
                        if updated.watching != snapshot.text || updated.audienceMetric != snapshot.metric {
                            updated.watching = snapshot.text
                            updated.audienceMetric = snapshot.metric
                            detail = updated
                        }
                    case .rateLimited:
                        return
                    case .transientFailure:
                        continue
                    }
                }
            }
            .onAppear {
                showStatsHUD = preferences.showStatsHUD
                session.setStatsEnabled(isActive && showStatsHUD)
                session.setLatencyProfile(preferences.latencyProfile)
                session.setAspectFill(preferences.preferredAspectFill)
                if isActive {
                    wireCommandCenterIfActive()
                    syncCommandCenterPlayerState()
                }
                syncMediaRemote()
            }
            .onDisappear {
                commandCenter.releasePlayerOwner(playerOwnerID)
                controlsAutoHide.cancel()
                clearOSD()
                session.setStatsEnabled(false)
                if !session.pipManager.isPiPActive {
                    mediaRemote.deactivate()
                    session.pipManager.reset()
                    session.stop()
                }
            }
    }

    private var playerObservedStage: some View {
        playerPreferenceStage
            .onChange(of: session.pipManager.isPiPActive) { _, pipActive in
                onPiPChanged?(pipActive)
                if !pipActive && !isActive {
                    sleepPlayback()
                }
            }
            .onChange(of: commandSyncKey) { _, _ in
                if isActive {
                    wireCommandCenterIfActive()
                    syncCommandCenterPlayerState()
                }
                syncMediaRemote()
            }
            .onChange(of: accounts.accounts[room.platform]?.cookie ?? "") { _, _ in
                guard isActive else { return }
                Task { await start() }
            }
    }

    private var playerPreferenceStage: some View {
        playerStage
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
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
    }

    // MARK: - Composed Stage (split for fast SwiftUI type-checking)

    private var playerStage: some View {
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

            pipOverlay
            stateOverlay
            controlsOverlay
            osdOverlay
        }
    }

    @ViewBuilder
    private var pipOverlay: some View {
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
    }

    @ViewBuilder
    private var stateOverlay: some View {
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
    }

    @ViewBuilder
    private var controlsOverlay: some View {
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

    @ViewBuilder
    private var osdOverlay: some View {
        if isActive, let osdMessage {
            VStack {
                PlayerOSDBanner(icon: osdIcon, message: osdMessage)
                    .padding(.top, isFullScreen ? 68 : 58)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.16), value: osdMessage)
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
                        HStack(spacing: 3.5) {
                            Image(systemName: activeRoom.audienceMetric.symbolName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(
                                    activeRoom.audienceMetric == .popularity
                                        ? Color(red: 1.0, green: 0.76, blue: 0.42).opacity(0.95)
                                        : Color.white.opacity(0.84)
                                )
                            Text(watchingText)
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.78))
                        }
                        .help(watchingTooltip)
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
            .help(library.isFavorite(activeRoom) ? "取消关注 (⌘D / S)" : "关注 (⌘D / S)")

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
            .help("诊断信息 (I / ⌘I)")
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
            .help("回到直播前沿 (L)")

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
                .help("切换画质 (Q)")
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
            .help("画中画 (P / ⌃⌘P)")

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
            .help(isFullScreen ? "退出全屏 (F / ⌃⌘F / Esc)" : "全屏 (F / ⌃⌘F)")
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
        WatchingFormat.playerLabel(raw: activeRoom.watching, metric: activeRoom.audienceMetric)
    }

    private var watchingTooltip: String {
        WatchingFormat.tooltip(raw: activeRoom.watching, metric: activeRoom.audienceMetric)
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

    private func wireCommandCenterIfActive() {
        guard isActive else { return }
        commandCenter.claimPlayerOwner(playerOwnerID)
        commandCenter.onPlayerTogglePause = { togglePauseWithOSD() }
        commandCenter.onPlayerToggleMute = { toggleMuteWithOSD() }
        commandCenter.onPlayerVolumeDelta = { adjustVolumeWithOSD($0) }
        commandCenter.onPlayerJumpToLiveEdge = { jumpToLiveEdgeWithOSD() }
        commandCenter.onPlayerCycleQuality = { cycleQuality() }
        commandCenter.onPlayerNextLine = { nextLine() }
        commandCenter.onPlayerToggleAspectFill = { toggleAspectFillWithOSD() }
        commandCenter.onPlayerTogglePiP = { session.pipManager.togglePiP() }
        commandCenter.onPlayerToggleFavorite = { toggleFavoriteWithOSD() }
        commandCenter.onPlayerToggleStats = {
            showStatsHUD.toggle()
            showOSD(showStatsHUD ? "已显示诊断信息" : "已隐藏诊断信息", systemImage: "info.circle")
        }
        commandCenter.onPlayerToggleFullScreen = { toggleFullScreen() }
        commandCenter.onPlayerEscape = { handleEscape() }
        commandCenter.onPlayerReload = { reloadCurrentLineWithOSD() }
        commandCenter.onPlayerOSD = { message, icon in
            showOSD(message, systemImage: icon)
        }
    }

    private func syncCommandCenterPlayerState() {
        guard isActive else { return }
        commandCenter.canPiP = session.pipManager.isPiPPossible
        commandCenter.isPiPActive = session.pipManager.isPiPActive
        commandCenter.isPaused = session.paused
        commandCenter.isMuted = session.muted
        commandCenter.isAspectFill = session.aspectFill
        commandCenter.isCurrentRoomFavorite = library.isFavorite(activeRoom)
        commandCenter.isStatsHUDVisible = showStatsHUD
        commandCenter.hasMultipleQualities = qualities.count > 1
        commandCenter.hasMultipleLines = session.lines.count > 1
    }

    private func syncMediaRemote() {
        let shouldExpose = (isActive || session.pipManager.isPiPActive)
            && lastResolution != nil
            && errorText == nil
            && session.errorText == nil
        guard shouldExpose else {
            mediaRemote.deactivate()
            return
        }
        let artist = activeRoom.nick.isEmpty ? activeRoom.platform.title : activeRoom.nick
        mediaRemote.activate(
            title: activeRoom.title,
            artist: artist,
            isPaused: session.paused,
            onTogglePause: {
                togglePauseWithOSD()
            },
            onSetPaused: { paused in
                session.setPaused(paused)
                if isActive {
                    showOSD(paused ? "已暂停" : "继续播放", systemImage: paused ? "pause.fill" : "play.fill")
                    revealControls()
                }
            }
        )
    }

    private func showOSD(_ message: String, systemImage: String) {
        guard isActive else { return }
        osdDismissItem?.cancel()
        osdIcon = systemImage
        osdMessage = message
        let item = DispatchWorkItem { [message] in
            MainActor.assumeIsolated {
                if osdMessage == message {
                    osdMessage = nil
                    osdIcon = nil
                }
            }
        }
        osdDismissItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: item)
    }

    private func clearOSD() {
        osdDismissItem?.cancel()
        osdDismissItem = nil
        osdMessage = nil
        osdIcon = nil
    }

    private func togglePauseWithOSD() {
        session.togglePause()
        showOSD(session.paused ? "已暂停" : "继续播放", systemImage: session.paused ? "pause.fill" : "play.fill")
        revealControls()
    }

    private func toggleMuteWithOSD() {
        session.toggleMute()
        showOSD(session.muted ? "已静音" : "取消静音", systemImage: volumeIcon)
        revealControls()
    }

    private func adjustVolumeWithOSD(_ delta: Float) {
        session.setVolume(session.volume + delta)
        let percent = Int((session.volume * 100).rounded())
        showOSD("音量 \(percent)%", systemImage: volumeIcon)
        revealControls()
    }

    private func jumpToLiveEdgeWithOSD() {
        session.jumpToLiveEdge()
        showOSD("已回到直播前沿", systemImage: "dot.radiowaves.left.and.right")
        revealControls()
    }

    private func cycleQuality() {
        guard !qualities.isEmpty else { return }
        guard qualities.count > 1 else {
            showOSD("当前仅有一个可用画质", systemImage: "tv")
            revealControls()
            return
        }
        let currentIndex = qualities.firstIndex(where: { $0.id == selectedQuality?.id })
            ?? qualities.firstIndex(where: { $0.name == session.qualityName })
            ?? 0
        let next = qualities[(currentIndex + 1) % qualities.count]
        selectedQuality = next
        showOSD("画质：\(next.name)", systemImage: "sparkles.tv")
        revealControls()
        Task { await play(next) }
    }

    private func nextLine() {
        guard !session.lines.isEmpty else { return }
        guard session.lines.count > 1 else {
            showOSD("当前仅有一条可用线路", systemImage: "network")
            revealControls()
            return
        }
        let next = (session.lineIndex + 1) % session.lines.count
        session.selectLine(next)
        showOSD("线路：\(session.lines[next].displayLabel)", systemImage: "network")
        revealControls()
    }

    private func toggleAspectFillWithOSD() {
        session.toggleAspectFill()
        showOSD(
            session.aspectFill ? "铺满画面" : "适应窗口",
            systemImage: session.aspectFill ? "arrow.up.left.and.arrow.down.right" : "rectangle.inset.filled"
        )
        revealControls()
    }

    private func toggleFavoriteWithOSD() {
        library.toggleFavorite(activeRoom)
        syncCommandCenterPlayerState()
        let isFav = library.isFavorite(activeRoom)
        showOSD(isFav ? "已关注主播" : "已取消关注", systemImage: isFav ? "heart.fill" : "heart")
        revealControls()
    }

    private func reloadCurrentLineWithOSD() {
        session.reloadCurrentLine()
        showOSD("正在重连线路", systemImage: "arrow.clockwise")
        revealControls()
    }

    private func handleEscape() {
        if isFullScreen {
            toggleFullScreen()
        } else if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        } else {
            leave()
        }
    }

    private func leave() {
        mediaRemote.deactivate()
        session.pipManager.stopPiP()
        session.stop()
        onBack()
    }

    private func sleepPlayback() {
        controlsAutoHide.cancel()
        clearOSD()
        mediaRemote.deactivate()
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
            syncCommandCenterPlayerState()
            guard let best = SiteRegistry.highestQuality(in: qualities) else {
                throw SiteError.message("没有可用画质")
            }
            selectedQuality = best
            await play(best)
        } catch {
            errorText = error.localizedDescription
            syncMediaRemote()
        }
        loading = false
        if isActive {
            revealControls()
            syncCommandCenterPlayerState()
            syncMediaRemote()
        }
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
            syncCommandCenterPlayerState()
            syncMediaRemote()
        } catch {
            errorText = error.localizedDescription
            syncMediaRemote()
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

// MARK: - Lightweight Action OSD

private struct PlayerOSDBanner: View {
    let icon: String?
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))
            }
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(AppleTheme.playerHUDFill)
                .shadow(color: .black.opacity(0.28), radius: 6, x: 0, y: 3)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(AppleTheme.playerHUDBorder, lineWidth: 0.5)
        )
        .environment(\.colorScheme, .dark)
    }
}

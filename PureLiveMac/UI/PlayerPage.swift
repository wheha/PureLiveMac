import AppKit
import SwiftUI

struct PlayerPage: View {
    let room: LiveRoom
    var isActive: Bool = true
    var onBack: () -> Void
    var onDetail: ((LiveRoom) -> Void)? = nil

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
    @State private var hideTask: Task<Void, Never>?
    @State private var lastResolution: PlayResolution?
    @State private var lastQuality: LiveQuality?
    @State private var isHoveringControls = false

    private var activeRoom: LiveRoom { detail ?? room }

    var body: some View {
        ZStack {
            Color.black

            PlayerSurface(
                session: session,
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
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(.white.opacity(0.65))
                    Text("正在画中画中播放")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                    Button("返回主窗口") {
                        session.pipManager.stopPiP()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.82))
            }

            if isActive && loading {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(.white)
                    Text("正在获取最高画质")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background {
                    VisualEffectView(material: .hudWindow, blendingMode: .withinWindow)
                        .environment(\.colorScheme, .dark)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                )
            } else if isActive, let error = errorText ?? session.errorText {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 26))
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
                        .controlSize(.regular)
                        Button("返回选台", action: leave)
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                    }
                }
                .padding(22)
                .background {
                    VisualEffectView(material: .hudWindow, blendingMode: .withinWindow)
                        .environment(\.colorScheme, .dark)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                )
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
                                .padding(.leading, 18)
                                .padding(.top, 10)
                                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
                        }
                        Spacer()
                    }
                    Spacer(minLength: 0)
                    if showControls || errorText != nil || session.errorText != nil {
                        bottomControlDock
                            .padding(.horizontal, 18)
                            .padding(.bottom, 18)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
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
                hideTask?.cancel()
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
            hideTask?.cancel()
            session.setStatsEnabled(false)
            session.pipManager.reset()
            session.stop()
        }
    }

    // MARK: - Overlays

    private var topOverlayBar: some View {
        HStack(spacing: 12) {
            CachedAsyncImage(urlString: activeRoom.avatar, maxPixelSize: 96) {
                Circle()
                    .fill(activeRoom.platform.badgeColor.opacity(0.3))
                    .overlay {
                        Text(activeRoom.platform.badgeLetter)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    }
            }
            .frame(width: 34, height: 34)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5))

            VStack(alignment: .leading, spacing: 2) {
                Text(activeRoom.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(activeRoom.nick.isEmpty ? activeRoom.platform.title : activeRoom.nick)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(1)

                    Text(activeRoom.platform.shortTitle)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(activeRoom.platform.badgeColor.opacity(0.9))
                        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))

                    if !watchingText.isEmpty {
                        Text(watchingText)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
            }

            Button {
                library.toggleFavorite(activeRoom)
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

            // Account / login indicator
            Text(accounts.isLoggedIn(room.platform) ? "已登录" : "游客画质")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.12))
                .clipShape(Capsule())

            // Decoder badge
            Text(session.decoderText)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.84))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.12))
                .clipShape(Capsule())

            // Stats HUD toggle
            Button {
                showStatsHUD.toggle()
                revealControls()
            } label: {
                Image(systemName: showStatsHUD ? "info.circle.fill" : "info.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(showStatsHUD ? .white : .white.opacity(0.82))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("实时诊断 (I)")
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 24)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.70), Color.black.opacity(0.32), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var bottomControlDock: some View {
        HStack(spacing: 12) {
            // Play / Pause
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

            // Reload / reconnect
            Button {
                session.reloadCurrentLine()
                revealControls()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("刷新重连 (R)")

            // Mute + volume slider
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
            .frame(width: 84)
            .tint(.white)

            // Clickable live-edge pill
            Button {
                session.jumpToLiveEdge()
                revealControls()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(session.isCatchingUp ? Color.orange : AppleTheme.liveRed)
                        .frame(width: 6.5, height: 6.5)
                    Text(session.isCatchingUp ? "追帧中" : "LIVE")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.12))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("跳至直播前沿")

            Spacer(minLength: 10)

            // Quality menu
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
                    dockPill(text: session.qualityName.isEmpty ? "画质" : session.qualityName, icon: nil)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("切换画质")
            }

            // Line / CDN menu
            if session.lines.count > 1 {
                Menu {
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
                } label: {
                    let currentLabel = session.lines.indices.contains(session.lineIndex)
                        ? session.lines[session.lineIndex].displayLabel
                        : "线路"
                    dockPill(text: currentLabel, icon: "point.3.connected.trianglepath.dotted")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("切换线路")
            }

            // Latency profile quick menu
            Menu {
                ForEach(LatencyProfile.allCases) { profile in
                    Button {
                        preferences.latencyProfile = profile
                    } label: {
                        if profile == preferences.latencyProfile {
                            Label("\(profile.title) · \(profile.summary)", systemImage: "checkmark")
                        } else {
                            Text(profile.title)
                        }
                    }
                }
            } label: {
                dockPill(text: preferences.latencyProfile.shortLabel, icon: "bolt.fill")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("延迟模式")

            Divider()
                .frame(height: 16)
                .overlay(Color.white.opacity(0.18))

            // Aspect fill toggle
            Button {
                session.toggleAspectFill()
                revealControls()
            } label: {
                Image(systemName: session.aspectFill ? "arrow.down.right.and.arrow.up.left.square" : "arrow.up.left.and.arrow.down.right.square")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(session.aspectFill ? "切换为完整显示" : "切换为铺满画面")

            // Picture in Picture toggle
            Button {
                session.pipManager.togglePiP()
                revealControls()
            } label: {
                Image(systemName: session.pipManager.isPiPActive ? "pip.exit" : "pip.enter")
                    .font(.system(size: 14))
                    .foregroundStyle(session.pipManager.isPiPPossible || session.pipManager.isPiPActive ? .white : .white.opacity(0.4))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!session.pipManager.isPiPPossible && !session.pipManager.isPiPActive)
            .help("画中画 (P)")

            // Fullscreen toggle
            Button {
                toggleFullScreen()
                revealControls()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("全屏 (F)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 940)
        .background {
            VisualEffectView(material: .hudWindow, blendingMode: .withinWindow)
                .environment(\.colorScheme, .dark)
                .clipShape(RoundedRectangle(cornerRadius: AppleTheme.controlCornerRadius, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: AppleTheme.controlCornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.42), radius: 18, x: 0, y: 8)
        .onHover { hovering in
            isHoveringControls = hovering
            if hovering {
                hideTask?.cancel()
                showControls = true
            } else {
                revealControls()
            }
        }
    }

    private func dockPill(text: String, icon: String?) -> some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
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
        hideTask?.cancel()
        guard !isHoveringControls else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled, !isHoveringControls else { return }
            if ScreenshotDemo.enabled { return }
            showControls = false
        }
    }

    private func toggleFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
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
            if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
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
        hideTask?.cancel()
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
            let fresh = try await site.detail(for: room)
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
            statRow("缓冲", String(format: "%.2f s", snapshot.bufferSeconds))
            statRow("倍速", String(format: "%.2f×%@", snapshot.playbackRate, snapshot.isCatchingUp ? " 追帧" : ""))
            statRow("丢帧", "\(snapshot.droppedFrames) / \(snapshot.totalFrames)")
            if let ms = snapshot.firstFrameMs {
                statRow("首帧", "\(ms) ms")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 224, alignment: .leading)
        .background {
            VisualEffectView(material: .hudWindow, blendingMode: .withinWindow)
                .environment(\.colorScheme, .dark)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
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
            didSet { syncMonitor() }
        }
        var onAction: ((PlayerShortcutAction) -> Void)?
        nonisolated(unsafe) private var monitor: Any?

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
            // Never steal keystrokes from Search fields, text inputs, or login sheets.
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

import Foundation
import MediaPlayer

@MainActor
final class MediaRemoteController {
    nonisolated(unsafe) private var isActive = false
    nonisolated(unsafe) private var toggleTarget: Any?
    nonisolated(unsafe) private var playTarget: Any?
    nonisolated(unsafe) private var pauseTarget: Any?
    private var onTogglePause: (@MainActor () -> Void)?
    private var onSetPaused: (@MainActor (Bool) -> Void)?

    func activate(
        title: String,
        artist: String,
        isPaused: Bool,
        onTogglePause: @escaping @MainActor () -> Void,
        onSetPaused: @escaping @MainActor (Bool) -> Void
    ) {
        self.onTogglePause = onTogglePause
        self.onSetPaused = onSetPaused
        if !isActive {
            registerCommands()
            isActive = true
        }
        update(title: title, artist: artist, isPaused: isPaused)
    }

    func update(title: String, artist: String, isPaused: Bool) {
        guard isActive else { return }
        let center = MPNowPlayingInfoCenter.default()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: isPaused ? 0.0 : 1.0,
        ]
        if #available(macOS 10.13, *) {
            info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
        }
        center.nowPlayingInfo = info
        center.playbackState = isPaused ? .paused : .playing
    }

    func deactivate() {
        onTogglePause = nil
        onSetPaused = nil
        guard isActive else { return }
        isActive = false
        let commandCenter = MPRemoteCommandCenter.shared()
        if let toggleTarget {
            commandCenter.togglePlayPauseCommand.removeTarget(toggleTarget)
            self.toggleTarget = nil
        }
        if let playTarget {
            commandCenter.playCommand.removeTarget(playTarget)
            self.playTarget = nil
        }
        if let pauseTarget {
            commandCenter.pauseCommand.removeTarget(pauseTarget)
            self.pauseTarget = nil
        }
        commandCenter.togglePlayPauseCommand.isEnabled = false
        commandCenter.playCommand.isEnabled = false
        commandCenter.pauseCommand.isEnabled = false

        let infoCenter = MPNowPlayingInfoCenter.default()
        infoCenter.playbackState = .stopped
        infoCenter.nowPlayingInfo = nil
    }

    private func registerCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.nextTrackCommand.isEnabled = false
        commandCenter.previousTrackCommand.isEnabled = false
        commandCenter.changePlaybackPositionCommand.isEnabled = false
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.playCommand.isEnabled = true
        commandCenter.pauseCommand.isEnabled = true

        toggleTarget = commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onTogglePause?()
            }
            return .success
        }
        playTarget = commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onSetPaused?(false)
            }
            return .success
        }
        pauseTarget = commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onSetPaused?(true)
            }
            return .success
        }
    }

    deinit {
        let toggleToken = toggleTarget
        let playToken = playTarget
        let pauseToken = pauseTarget
        let wasActive = isActive
        if wasActive {
            let commandCenter = MPRemoteCommandCenter.shared()
            if let toggleToken {
                commandCenter.togglePlayPauseCommand.removeTarget(toggleToken)
            }
            if let playToken {
                commandCenter.playCommand.removeTarget(playToken)
            }
            if let pauseToken {
                commandCenter.pauseCommand.removeTarget(pauseToken)
            }
            let infoCenter = MPNowPlayingInfoCenter.default()
            infoCenter.playbackState = .stopped
            infoCenter.nowPlayingInfo = nil
        }
    }
}

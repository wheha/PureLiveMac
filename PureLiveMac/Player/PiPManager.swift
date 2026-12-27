import AVFoundation
import AVKit
import Combine
import CoreMedia
import Foundation

@MainActor
final class PiPManager: NSObject, ObservableObject {
    @Published private(set) var isPiPActive = false
    @Published private(set) var isPiPPossible = false

    private var pipController: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private weak var attachedSampleLayer: AVSampleBufferDisplayLayer?
    private weak var attachedPlayerLayer: AVPlayerLayer?

    private var isPausedProvider: (() -> Bool)?
    private var setPausedHandler: ((Bool) -> Void)?

    func attachFLV(
        layer: AVSampleBufferDisplayLayer,
        isPaused: @escaping () -> Bool,
        setPaused: @escaping (Bool) -> Void
    ) {
        isPausedProvider = isPaused
        setPausedHandler = setPaused
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isPiPPossible = false
            return
        }
        if attachedSampleLayer === layer, pipController != nil {
            return
        }
        tearDownController()
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.requiresLinearPlayback = true
        controller.delegate = self
        attachedSampleLayer = layer
        attachedPlayerLayer = nil
        configure(controller)
    }

    func attachHLS(layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isPiPPossible = false
            return
        }
        if attachedPlayerLayer === layer, pipController != nil {
            return
        }
        tearDownController()
        let contentSource = AVPictureInPictureController.ContentSource(playerLayer: layer)
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.requiresLinearPlayback = true
        controller.delegate = self
        attachedPlayerLayer = layer
        attachedSampleLayer = nil
        configure(controller)
    }

    func togglePiP() {
        guard let pipController else { return }
        if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        } else if pipController.isPictureInPicturePossible {
            pipController.startPictureInPicture()
        }
    }

    func stopPiP() {
        guard let pipController, pipController.isPictureInPictureActive else { return }
        pipController.stopPictureInPicture()
    }

    func invalidatePlaybackState() {
        pipController?.invalidatePlaybackState()
    }

    func reset() {
        tearDownController()
        isPiPActive = false
        isPiPPossible = false
    }

    private func configure(_ controller: AVPictureInPictureController) {
        pipController = controller
        isPiPPossible = controller.isPictureInPicturePossible
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] ctrl, _ in
            let possible = ctrl.isPictureInPicturePossible
            Task { @MainActor in
                self?.isPiPPossible = possible
            }
        }
    }

    private func tearDownController() {
        possibleObservation?.invalidate()
        possibleObservation = nil
        if pipController?.isPictureInPictureActive == true {
            pipController?.stopPictureInPicture()
        }
        pipController?.delegate = nil
        pipController = nil
        attachedSampleLayer = nil
        attachedPlayerLayer = nil
    }
}

extension PiPManager: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.isPiPActive = true
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in
            self.isPiPActive = false
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in
            self.isPiPActive = false
        }
    }
}

extension PiPManager: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        Task { @MainActor in
            self.setPausedHandler?(!playing)
            self.invalidatePlaybackState()
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        MainActor.assumeIsolated {
            self.isPausedProvider?() ?? false
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        // AVSampleBufferDisplayLayer scales natively inside PiP without extra work.
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}

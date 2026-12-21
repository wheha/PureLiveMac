import AVFoundation
import SwiftUI

struct PlayerSurface: NSViewRepresentable {
    let session: PlaybackSession
    var usesAVPlayer: Bool
    var usesFLVFallback: Bool
    var usesLibmpv: Bool

    func makeNSView(context: Context) -> PlayerNSView {
        let view = PlayerNSView()
        view.attach(session)
        return view
    }

    func updateNSView(_ nsView: PlayerNSView, context: Context) {
        nsView.attach(session)
        nsView.refresh()
    }
}

final class PlayerNSView: NSView {
    private weak var session: PlaybackSession?
    private let avLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.isOpaque = true
        avLayer.videoGravity = .resizeAspect
        avLayer.isOpaque = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(_ session: PlaybackSession) {
        self.session = session
        if session.usesFLVFallback, session.flvPlayer.displayLayer.superlayer == nil {
            layer?.addSublayer(session.flvPlayer.displayLayer)
        }
        if session.usesAVPlayer {
            if avLayer.superlayer == nil {
                layer?.addSublayer(avLayer)
            }
            avLayer.player = session.avPlayer
        }
        if session.usesLibmpv, session.mpvPlayer.videoLayer.superlayer == nil {
            layer?.addSublayer(session.mpvPlayer.videoLayer)
        }
    }

    override func layout() {
        super.layout()
        refresh()
    }

    func refresh() {
        guard let session else { return }
        attach(session)
        let bounds = self.bounds
        let useAV = session.usesAVPlayer
        let useFLV = session.usesFLVFallback
        let useMPV = session.usesLibmpv
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if useFLV {
            let displayLayer = session.flvPlayer.displayLayer
            displayLayer.frame = bounds
            displayLayer.contentsScale = scale
            displayLayer.isOpaque = true
            displayLayer.isHidden = false
        } else {
            session.flvPlayer.displayLayer.isHidden = true
        }
        if useAV {
            avLayer.frame = bounds
            avLayer.contentsScale = scale
            avLayer.isHidden = false
        } else {
            avLayer.isHidden = true
        }
        if useMPV {
            let videoLayer = session.mpvPlayer.videoLayer
            videoLayer.frame = bounds
            videoLayer.isHidden = false
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            videoLayer.contentsScale = scale
            if let metalLayer = videoLayer as? CAMetalLayer {
                metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            }
        }
    }
}

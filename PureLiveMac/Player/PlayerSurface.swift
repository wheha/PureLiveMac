import AVFoundation
import SwiftUI

struct PlayerSurface: NSViewRepresentable {
    let session: PlaybackSession
    var usesAVPlayer: Bool
    var usesFLVFallback: Bool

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
        avLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(_ session: PlaybackSession) {
        self.session = session
        if session.mpvPlayer.videoLayer.superlayer == nil {
            layer?.addSublayer(session.mpvPlayer.videoLayer)
        }
        if session.flvPlayer.displayLayer.superlayer == nil {
            layer?.addSublayer(session.flvPlayer.displayLayer)
        }
        if avLayer.superlayer == nil {
            layer?.addSublayer(avLayer)
        }
        avLayer.player = session.avPlayer
    }

    override func layout() {
        super.layout()
        refresh()
    }

    func refresh() {
        let bounds = self.bounds
        if let videoLayer = session?.mpvPlayer.videoLayer {
            videoLayer.frame = bounds
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            videoLayer.contentsScale = scale
            if let metalLayer = videoLayer as? CAMetalLayer {
                metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
            }
        }
        session?.flvPlayer.displayLayer.frame = bounds
        avLayer.frame = bounds
        let useAV = session?.usesAVPlayer == true
        let useFLV = session?.usesFLVFallback == true
        avLayer.isHidden = !useAV
        session?.flvPlayer.displayLayer.isHidden = !useFLV
        session?.mpvPlayer.videoLayer.isHidden = useAV || useFLV
    }
}

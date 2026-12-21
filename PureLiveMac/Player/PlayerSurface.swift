import AVFoundation
import QuartzCore
import SwiftUI

struct PlayerSurface: NSViewRepresentable {
    @ObservedObject var session: PlaybackSession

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
        let videoLayer = session.flvPlayer.videoLayer
        if videoLayer.superlayer == nil {
            layer?.addSublayer(videoLayer)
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
        session?.flvPlayer.displayLayer.frame = bounds
        session?.flvPlayer.videoLayer.frame = bounds
        if let metalLayer = session?.flvPlayer.videoLayer as? CAMetalLayer {
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            metalLayer.contentsScale = scale
        }
        avLayer.frame = bounds
        let useAV = session?.usesAVPlayer == true
        let useMetal = session?.flvPlayer.displayPath == .metal
        avLayer.isHidden = !useAV
        session?.flvPlayer.displayLayer.isHidden = useAV || useMetal
        if useMetal {
            session?.flvPlayer.videoLayer.isHidden = useAV
        }
    }
}

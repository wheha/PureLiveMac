import AVFoundation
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
        layer?.isOpaque = true
        avLayer.videoGravity = .resizeAspect
        avLayer.isOpaque = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(_ session: PlaybackSession) {
        self.session = session
        if !session.usesAVPlayer, session.flvPlayer.displayLayer.superlayer == nil {
            layer?.addSublayer(session.flvPlayer.displayLayer)
        }
        if session.usesAVPlayer {
            if avLayer.superlayer == nil {
                layer?.addSublayer(avLayer)
            }
            avLayer.player = session.avPlayer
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
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if useAV {
            avLayer.frame = bounds
            avLayer.contentsScale = scale
            avLayer.isHidden = false
            session.flvPlayer.displayLayer.isHidden = true
        } else {
            let displayLayer = session.flvPlayer.displayLayer
            displayLayer.frame = bounds
            displayLayer.contentsScale = scale
            displayLayer.isOpaque = true
            displayLayer.isHidden = false
            avLayer.isHidden = true
        }
    }
}

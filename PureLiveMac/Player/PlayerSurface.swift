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
        avLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func attach(_ session: PlaybackSession) {
        self.session = session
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
        avLayer.frame = bounds
        let useAV = session?.usesAVPlayer == true
        avLayer.isHidden = !useAV
        session?.flvPlayer.displayLayer.isHidden = useAV
    }
}

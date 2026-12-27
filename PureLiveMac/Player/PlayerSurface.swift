import AppKit
import AVFoundation
import QuartzCore
import SwiftUI

struct PlayerSurface: NSViewRepresentable {
    @ObservedObject var session: PlaybackSession
    var onPointerActivity: (() -> Void)? = nil
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> PlayerNSView {
        let view = PlayerNSView()
        view.onPointerActivity = onPointerActivity
        view.onDoubleClick = onDoubleClick
        view.attach(session)
        return view
    }

    func updateNSView(_ nsView: PlayerNSView, context: Context) {
        nsView.onPointerActivity = onPointerActivity
        nsView.onDoubleClick = onDoubleClick
        nsView.attach(session)
        nsView.refresh()
    }
}

final class PlayerNSView: NSView {
    private weak var session: PlaybackSession?
    private let avLayer = AVPlayerLayer()
    private var trackingArea: NSTrackingArea?

    var onPointerActivity: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let root = CALayer()
        root.backgroundColor = NSColor.black.cgColor
        root.isOpaque = true
        layer = root

        avLayer.videoGravity = .resizeAspect
        avLayer.backgroundColor = NSColor.black.cgColor
        avLayer.isOpaque = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onPointerActivity?()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onPointerActivity?()
    }

    override func mouseDown(with event: NSEvent) {
        onPointerActivity?()
        if event.clickCount == 2 {
            onDoubleClick?()
        } else {
            super.mouseDown(with: event)
        }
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
            if avLayer.player !== session.avPlayer {
                avLayer.player = session.avPlayer
            }
            session.pipManager.attachHLS(layer: avLayer)
        } else {
            session.pipManager.attachFLV(
                layer: session.flvPlayer.displayLayer,
                isPaused: { [weak session] in session?.paused ?? false },
                setPaused: { [weak session] paused in session?.setPaused(paused) }
            )
        }
    }

    override func layout() {
        super.layout()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    func refresh() {
        guard let session else { return }
        attach(session)
        let bounds = self.bounds
        let useAV = session.usesAVPlayer
        let gravity: AVLayerVideoGravity = session.aspectFill ? .resizeAspectFill : .resizeAspect
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2

        // Disable implicit CoreAnimation interpolation so resizing and fullscreen
        // transitions stay locked to the window edge with zero lag.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if useAV {
            avLayer.frame = bounds
            avLayer.contentsScale = scale
            avLayer.videoGravity = gravity
            avLayer.isHidden = false
            session.flvPlayer.displayLayer.isHidden = true
        } else {
            let displayLayer = session.flvPlayer.displayLayer
            displayLayer.frame = bounds
            displayLayer.contentsScale = scale
            displayLayer.videoGravity = gravity
            displayLayer.isOpaque = true
            displayLayer.isHidden = false
            avLayer.isHidden = true
        }
        CATransaction.commit()
    }
}

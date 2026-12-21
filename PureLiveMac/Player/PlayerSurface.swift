import AVFoundation
import SwiftUI

struct PlayerSurface: NSViewRepresentable {
    @ObservedObject var session: PlaybackSession
    var ownsDisplay = true
    var onPointerActivity: (() -> Void)?
    var onPointerExit: (() -> Void)?
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PlayerNSView {
        let view = PlayerNSView()
        view.attach(session)
        applyCallbacks(to: view, context: context)
        return view
    }

    func updateNSView(_ nsView: PlayerNSView, context: Context) {
        nsView.ownsDisplay = ownsDisplay
        nsView.attach(session)
        applyCallbacks(to: nsView, context: context)
        nsView.refresh()
    }

    private func applyCallbacks(to view: PlayerNSView, context: Context) {
        context.coordinator.onPointerActivity = onPointerActivity
        context.coordinator.onPointerExit = onPointerExit
        context.coordinator.onClick = onClick
        context.coordinator.onDoubleClick = onDoubleClick
        view.onPointerActivity = { [weak coordinator = context.coordinator] in
            coordinator?.onPointerActivity?()
        }
        view.onPointerExit = { [weak coordinator = context.coordinator] in
            coordinator?.onPointerExit?()
        }
        view.onClick = { [weak coordinator = context.coordinator] in
            coordinator?.onClick?()
        }
        view.onDoubleClick = { [weak coordinator = context.coordinator] in
            coordinator?.onDoubleClick?()
        }
    }

    final class Coordinator {
        var onPointerActivity: (() -> Void)?
        var onPointerExit: (() -> Void)?
        var onClick: (() -> Void)?
        var onDoubleClick: (() -> Void)?
    }
}

final class PlayerNSView: NSView {
    private weak var session: PlaybackSession?
    private let avLayer = AVPlayerLayer()
    private var tracking: NSTrackingArea?
    private var clickTask: Task<Void, Never>?
    var ownsDisplay = true
    var onPointerActivity: (() -> Void)?
    var onPointerExit: (() -> Void)?
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?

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

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let options: NSTrackingArea.Options = [
            .mouseEnteredAndExited,
            .mouseMoved,
            .activeInKeyWindow,
            .inVisibleRect,
            .enabledDuringMouseDrag
        ]
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        onPointerActivity?()
    }

    override func mouseMoved(with event: NSEvent) {
        onPointerActivity?()
    }

    override func mouseDragged(with event: NSEvent) {
        onPointerActivity?()
    }

    override func mouseExited(with event: NSEvent) {
        onPointerExit?()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onPointerActivity?()
        if event.clickCount >= 2 {
            clickTask?.cancel()
            clickTask = nil
            onDoubleClick?()
            return
        }
        clickTask?.cancel()
        clickTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard let self, !Task.isCancelled else { return }
            self.onClick?()
        }
    }

    func attach(_ session: PlaybackSession) {
        self.session = session
        guard ownsDisplay else { return }
        if !session.usesAVPlayer, session.flvPlayer.displayLayer.superlayer !== layer {
            session.flvPlayer.displayLayer.removeFromSuperlayer()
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
        let bounds = self.bounds
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if !ownsDisplay {
            avLayer.isHidden = true
            avLayer.player = nil
            return
        }
        attach(session)
        let useAV = session.usesAVPlayer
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

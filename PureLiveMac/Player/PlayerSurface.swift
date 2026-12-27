import AppKit
import AVFoundation
import QuartzCore
import SwiftUI

struct PlayerPointerActivityFilter {
    var minMoveDistance: CGFloat = 2.0
    var activeThrottleInterval: TimeInterval = 0.40

    private var lastLocation: CGPoint?
    private var lastEmitTime: TimeInterval?

    init(minMoveDistance: CGFloat = 2.0, activeThrottleInterval: TimeInterval = 0.40) {
        self.minMoveDistance = minMoveDistance
        self.activeThrottleInterval = activeThrottleInterval
    }

    mutating func shouldEmitMove(at location: CGPoint, controlsVisible: Bool, now: TimeInterval) -> Bool {
        if let lastLocation {
            let dx = location.x - lastLocation.x
            let dy = location.y - lastLocation.y
            if hypot(dx, dy) < minMoveDistance {
                return false
            }
        }
        if !controlsVisible {
            lastLocation = location
            lastEmitTime = now
            return true
        }
        if let lastEmitTime, now - lastEmitTime < activeThrottleInterval {
            return false
        }
        lastLocation = location
        lastEmitTime = now
        return true
    }

    mutating func recordImmediateEmit(now: TimeInterval) {
        lastEmitTime = now
    }

    mutating func reset(at initialLocation: CGPoint? = nil) {
        lastLocation = initialLocation
        lastEmitTime = nil
    }
}

struct PlayerSurface: NSViewRepresentable {
    @ObservedObject var session: PlaybackSession
    var isInteractive: Bool = true
    var controlsVisible: Bool = true
    var onPointerActivity: (() -> Void)? = nil
    var onDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> PlayerNSView {
        let view = PlayerNSView()
        view.isInteractive = isInteractive
        view.isHidden = !isInteractive
        view.controlsVisible = controlsVisible
        view.onPointerActivity = onPointerActivity
        view.onDoubleClick = onDoubleClick
        view.syncSession(session)
        return view
    }

    func updateNSView(_ nsView: PlayerNSView, context: Context) {
        let shouldHide = !isInteractive
        var trackingChanged = false
        if nsView.isInteractive != isInteractive {
            nsView.isInteractive = isInteractive
            trackingChanged = true
        }
        if nsView.isHidden != shouldHide {
            nsView.isHidden = shouldHide
            trackingChanged = true
        }
        if trackingChanged {
            nsView.updateTrackingAreas()
        }
        nsView.controlsVisible = controlsVisible
        nsView.onPointerActivity = onPointerActivity
        nsView.onDoubleClick = onDoubleClick
        nsView.syncSession(session)
    }
}

final class PlayerNSView: NSView {
    private weak var session: PlaybackSession?
    private let avLayer = AVPlayerLayer()
    internal private(set) var enterExitTrackingArea: NSTrackingArea?
    internal private(set) var moveWakeTrackingArea: NSTrackingArea?
    private var isPointerInside = false
    private var pointerFilter = PlayerPointerActivityFilter()
    private var lastAttachedUseAV: Bool?
    private var lastAppliedLayout: (bounds: CGRect, scale: CGFloat, gravity: AVLayerVideoGravity, useAV: Bool)?

    var isInteractive = true
    var controlsVisible = true {
        didSet {
            if oldValue != controlsVisible {
                syncMoveWakeTrackingArea()
            }
        }
    }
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

    /// Prevent hidden/background PlayerNSView instances from swallowing clicks in ZStack.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInteractive, !isHidden else { return nil }
        return super.hitTest(point)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard isInteractive, !isHidden, window != nil else {
            removeAllTrackingAreas()
            isPointerInside = false
            pointerFilter.reset()
            return
        }
        let inside = isMouseCurrentlyInsideBounds()
        isPointerInside = inside
        // Keep enter/exit tracking stable across controlsVisible flips so AppKit
        // never synthesizes a spurious mouseEntered when the HUD auto-hides.
        if enterExitTrackingArea == nil {
            var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
            if inside {
                options.insert(.assumeInside)
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: options,
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            enterExitTrackingArea = area
        }
        syncMoveWakeTrackingArea()
    }

    private func syncMoveWakeTrackingArea() {
        let needsMoveWake = isInteractive && !isHidden && window != nil && !controlsVisible
        if needsMoveWake {
            if moveWakeTrackingArea == nil {
                pointerFilter.reset(at: window?.mouseLocationOutsideOfEventStream)
                let area = NSTrackingArea(
                    rect: .zero,
                    options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                    owner: self,
                    userInfo: nil
                )
                addTrackingArea(area)
                moveWakeTrackingArea = area
            }
        } else if let moveWakeTrackingArea {
            removeTrackingArea(moveWakeTrackingArea)
            self.moveWakeTrackingArea = nil
        }
    }

    private func removeAllTrackingAreas() {
        if let enterExitTrackingArea {
            removeTrackingArea(enterExitTrackingArea)
            self.enterExitTrackingArea = nil
        }
        if let moveWakeTrackingArea {
            removeTrackingArea(moveWakeTrackingArea)
            self.moveWakeTrackingArea = nil
        }
    }

    private func isMouseCurrentlyInsideBounds() -> Bool {
        guard let window else { return false }
        let locationInWindow = window.mouseLocationOutsideOfEventStream
        let locationInView = convert(locationInWindow, from: nil)
        return bounds.contains(locationInView)
    }

    override func mouseMoved(with event: NSEvent) {
        guard isInteractive, !isHidden, !controlsVisible else { return }
        isPointerInside = true
        if pointerFilter.shouldEmitMove(
            at: event.locationInWindow,
            controlsVisible: controlsVisible,
            now: ProcessInfo.processInfo.systemUptime
        ) {
            onPointerActivity?()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard isInteractive, !isHidden else { return }
        let wasInside = isPointerInside
        isPointerInside = true
        guard !wasInside else { return }
        pointerFilter.recordImmediateEmit(now: ProcessInfo.processInfo.systemUptime)
        onPointerActivity?()
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive, !isHidden else { return }
        isPointerInside = true
        pointerFilter.recordImmediateEmit(now: ProcessInfo.processInfo.systemUptime)
        onPointerActivity?()
        if event.clickCount == 2 {
            onDoubleClick?()
        } else {
            super.mouseDown(with: event)
        }
    }

    func syncSession(_ session: PlaybackSession) {
        attach(session)
        refresh()
    }

    func attach(_ session: PlaybackSession) {
        let useAV = session.usesAVPlayer
        let expectedLayerReady = useAV
            ? (avLayer.superlayer != nil && avLayer.player === session.avPlayer)
            : (session.flvPlayer.displayLayer.superlayer != nil)
        if self.session === session && lastAttachedUseAV == useAV && expectedLayerReady {
            return
        }

        self.session = session
        lastAttachedUseAV = useAV
        lastAppliedLayout = nil

        if !useAV, session.flvPlayer.displayLayer.superlayer == nil {
            layer?.addSublayer(session.flvPlayer.displayLayer)
        }
        if useAV {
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

        if let last = lastAppliedLayout,
           last.bounds == bounds,
           last.scale == scale,
           last.gravity == gravity,
           last.useAV == useAV {
            return
        }
        lastAppliedLayout = (bounds, scale, gravity, useAV)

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

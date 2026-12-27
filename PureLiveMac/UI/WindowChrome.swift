import AppKit
import SwiftUI

struct WindowChromeInstaller: NSViewRepresentable {
    var appearanceMode: AppearanceMode
    var isVideoFullScreen: Bool
    var onWindowFullScreenChange: (Bool) -> Void
    var onWindowResolved: ((NSWindow) -> Void)? = nil

    func makeNSView(context: Context) -> ChromeAnchorView {
        let view = ChromeAnchorView()
        view.onWindowFullScreenChange = onWindowFullScreenChange
        view.onWindowResolved = onWindowResolved
        view.onWindow = { window in
            Self.apply(to: window, appearanceMode: appearanceMode, isVideoFullScreen: isVideoFullScreen)
        }
        return view
    }

    func updateNSView(_ nsView: ChromeAnchorView, context: Context) {
        nsView.onWindowFullScreenChange = onWindowFullScreenChange
        nsView.onWindowResolved = onWindowResolved
        nsView.onWindow = { window in
            Self.apply(to: window, appearanceMode: appearanceMode, isVideoFullScreen: isVideoFullScreen)
        }
        nsView.applyIfNeeded(appearanceMode: appearanceMode, isVideoFullScreen: isVideoFullScreen)
    }

    static func apply(to window: NSWindow?, appearanceMode: AppearanceMode, isVideoFullScreen: Bool = false) {
        guard let window else { return }

        let targetAppearanceName: NSAppearance.Name?
        switch appearanceMode {
        case .system:
            targetAppearanceName = nil
        case .light:
            targetAppearanceName = .aqua
        case .dark:
            targetAppearanceName = .darkAqua
        }
        if window.appearance?.name != targetAppearanceName {
            window.appearance = targetAppearanceName.flatMap { NSAppearance(named: $0) }
        }

        if window.isMovableByWindowBackground {
            window.isMovableByWindowBackground = false
        }
        if !window.collectionBehavior.contains(.fullScreenPrimary) {
            window.collectionBehavior.insert(.fullScreenPrimary)
        }

        if isVideoFullScreen {
            if window.toolbar?.isVisible != false {
                window.toolbar?.isVisible = false
            }
            if window.titlebarSeparatorStyle != .none {
                window.titlebarSeparatorStyle = .none
            }
            if window.backgroundColor != .black {
                window.backgroundColor = .black
            }
        } else {
            if window.toolbar?.isVisible != true {
                window.toolbar?.isVisible = true
            }
            if window.toolbarStyle != .unified {
                window.toolbarStyle = .unified
            }
            // Classic Sequoia 1px divider avoids macOS 26 dynamic scroll-pocket overlap.
            if window.titlebarSeparatorStyle != .line {
                window.titlebarSeparatorStyle = .line
            }
            if window.backgroundColor != .windowBackgroundColor {
                window.backgroundColor = .windowBackgroundColor
            }
        }

        if ScreenshotDemo.enabled {
            let targetSize = NSSize(width: 1280, height: 820)
            if window.contentLayoutRect.size != targetSize {
                window.setContentSize(targetSize)
                window.center()
            }
        }
    }
}

final class ChromeAnchorView: NSView {
    var onWindow: ((NSWindow?) -> Void)?
    var onWindowFullScreenChange: ((Bool) -> Void)?
    var onWindowResolved: ((NSWindow) -> Void)?

    private weak var observedWindow: NSWindow?
    private var lastAppliedAppearance: AppearanceMode?
    private var lastAppliedFullScreen: Bool?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let windowChanged = (observedWindow !== window)
        detachObservers()
        if windowChanged {
            lastAppliedAppearance = nil
            lastAppliedFullScreen = nil
        }
        if let window {
            observedWindow = window
            installObservers(for: window)
            if windowChanged {
                onWindowResolved?(window)
            }
        }
        onWindow?(window)
    }

    func applyIfNeeded(appearanceMode: AppearanceMode, isVideoFullScreen: Bool) {
        guard let window else { return }
        if lastAppliedAppearance == appearanceMode && lastAppliedFullScreen == isVideoFullScreen {
            return
        }
        lastAppliedAppearance = appearanceMode
        lastAppliedFullScreen = isVideoFullScreen
        WindowChromeInstaller.apply(to: window, appearanceMode: appearanceMode, isVideoFullScreen: isVideoFullScreen)
    }

    override func removeFromSuperview() {
        detachObservers()
        super.removeFromSuperview()
    }

    deinit {
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
    }

    private func installObservers(for window: NSWindow) {
        let center = NotificationCenter.default
        let willEnter = center.addObserver(
            forName: NSWindow.willEnterFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onWindowFullScreenChange?(true)
            }
        }
        let willExit = center.addObserver(
            forName: NSWindow.willExitFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onWindowFullScreenChange?(false)
            }
        }
        let didExit = center.addObserver(
            forName: NSWindow.didExitFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onWindowFullScreenChange?(false)
            }
        }
        observers = [willEnter, willExit, didExit]
    }

    private func detachObservers() {
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
        observedWindow = nil
    }
}

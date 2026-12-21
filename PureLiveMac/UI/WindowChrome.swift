import AppKit
import SwiftUI

struct WindowChromeInstaller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = ChromeAnchorView()
        view.onWindow = { window in Self.apply(to: window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        Self.apply(to: nsView.window)
    }

    static func apply(to window: NSWindow?) {
        guard let window else { return }
        if window.titleVisibility == .hidden,
           window.titlebarAppearsTransparent,
           window.styleMask.contains(.fullSizeContentView),
           window.backgroundColor == .white,
           window.toolbar == nil {
            if ScreenshotDemo.enabled {
                window.setContentSize(NSSize(width: 1280, height: 800))
                window.center()
            }
            return
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = false
        window.backgroundColor = .white
        window.appearance = NSAppearance(named: .aqua)
        window.titlebarSeparatorStyle = .none
        window.toolbar = nil
        window.isOpaque = true
        if let content = window.contentView {
            content.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        }
        if ScreenshotDemo.enabled {
            window.setContentSize(NSSize(width: 1280, height: 800))
            window.center()
        }
    }
}

private final class ChromeAnchorView: NSView {
    var onWindow: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }
}

struct WindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }
}

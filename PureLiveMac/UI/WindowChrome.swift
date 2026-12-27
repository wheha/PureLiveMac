import AppKit
import SwiftUI

struct WindowChromeInstaller: NSViewRepresentable {
    var appearanceMode: AppearanceMode

    func makeNSView(context: Context) -> NSView {
        let view = ChromeAnchorView()
        view.onWindow = { window in
            Self.apply(to: window, appearanceMode: appearanceMode)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        Self.apply(to: nsView.window, appearanceMode: appearanceMode)
    }

    static func apply(to window: NSWindow?, appearanceMode: AppearanceMode) {
        guard let window else { return }
        switch appearanceMode {
        case .system:
            window.appearance = nil
        case .light:
            window.appearance = NSAppearance(named: .aqua)
        case .dark:
            window.appearance = NSAppearance(named: .darkAqua)
        }
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        window.backgroundColor = .windowBackgroundColor
        window.isMovableByWindowBackground = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        if ScreenshotDemo.enabled {
            window.setContentSize(NSSize(width: 1280, height: 820))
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

import AppKit
import SwiftUI

/// Presents the live picture in a screen-covering window that contains only
/// the video and its overlay. The app window stays windowed behind it.
struct VideoFullscreenCover<Content: View>: NSViewRepresentable {
    var isPresented: Bool
    var content: Content
    var onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.isHidden = true
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onDismiss = onDismiss
        context.coordinator.sync(
            isPresented: isPresented,
            root: AnyView(content),
            sourceWindow: nsView.window
        )
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        var onDismiss: (() -> Void)?
        private var window: VideoFullscreenWindow?
        private var hosting: NSHostingView<AnyView>?
        private var previousPresentation: NSApplication.PresentationOptions = []
        private var closing = false

        func sync(isPresented: Bool, root: AnyView, sourceWindow: NSWindow?) {
            if isPresented {
                presentIfNeeded(root: root, sourceWindow: sourceWindow)
                hosting?.rootView = root
            } else if window != nil {
                tearDown()
            }
        }

        func tearDown() {
            guard let window else { return }
            closing = true
            NSCursor.unhide()
            NSApp.presentationOptions = previousPresentation
            window.delegate = nil
            window.orderOut(nil)
            window.close()
            self.window = nil
            hosting = nil
            closing = false
            NSApp.windows.first(where: { $0.isVisible && !($0 is VideoFullscreenWindow) })?
                .makeKeyAndOrderFront(nil)
        }

        private func presentIfNeeded(root: AnyView, sourceWindow: NSWindow?) {
            if window != nil { return }
            let screen = sourceWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
            let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            let window = VideoFullscreenWindow(
                contentRect: frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.delegate = self
            window.onEscape = { [weak self] in
                self?.onDismiss?()
            }
            let hosting = NSHostingView(rootView: root)
            hosting.frame = window.contentView?.bounds ?? frame
            hosting.autoresizingMask = [.width, .height]
            window.contentView = hosting
            window.setFrame(frame, display: true)
            previousPresentation = NSApp.presentationOptions
            NSApp.presentationOptions = [.autoHideDock, .autoHideMenuBar]
            self.window = window
            self.hosting = hosting
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        func windowDidResignKey(_ notification: Notification) {
            guard !closing, window != nil else { return }
            window?.makeKeyAndOrderFront(nil)
        }
    }
}

private final class VideoFullscreenWindow: NSWindow {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

import AppKit
import SwiftUI

/// Classic macOS 14 Sonoma / macOS 15 Sequoia & iOS 18 design tokens.
/// Uses adaptive dynamic system colors and standard NSVisualEffectView vibrancy
/// (explicitly avoids macOS 26 Tahoe Liquid Glass refraction styling).
enum AppleTheme {
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let elevatedSurface = Color(nsColor: .underPageBackgroundColor)
    static let separator = Color(nsColor: .separatorColor)
    static let hairline = Color.primary.opacity(0.08)

    static let label = Color(nsColor: .labelColor)
    static let secondaryLabel = Color(nsColor: .secondaryLabelColor)
    static let tertiaryLabel = Color(nsColor: .tertiaryLabelColor)

    static let chipFill = Color.primary.opacity(0.06)
    static let chipHover = Color.primary.opacity(0.10)
    static let chipSelectedFill = Color.primary
    static let chipSelectedText = Color(nsColor: .windowBackgroundColor)

    static let liveRed = Color(red: 1.00, green: 0.23, blue: 0.19)
    static let liveRedNSColor = NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1.0)
    static let accentBlue = Color(nsColor: .controlAccentColor)
    static let playerHUDFill = Color(red: 0.09, green: 0.09, blue: 0.11).opacity(0.84)
    static let playerHUDBorder = Color.white.opacity(0.16)
    static let cardCornerRadius: CGFloat = 10
    static let controlCornerRadius: CGFloat = 12
    static let badgeCornerRadius: CGFloat = 5
}

/// Native AppKit vibrancy wrapper for classic macOS Sequoia frosted panels.
struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material { nsView.material = material }
        if nsView.blendingMode != blendingMode { nsView.blendingMode = blendingMode }
        if nsView.state != state { nsView.state = state }
    }
}

extension LivePlatform {
    var badgeColor: Color {
        switch self {
        case .bilibili: return Color(red: 0.984, green: 0.447, blue: 0.624)
        case .huya: return Color(red: 1.000, green: 0.549, blue: 0.000)
        case .douyu: return Color(red: 1.000, green: 0.353, blue: 0.173)
        case .douyin: return Color(red: 0.145, green: 0.165, blue: 0.212)
        }
    }

    var badgeNSColor: NSColor {
        switch self {
        case .bilibili: return NSColor(srgbRed: 0.984, green: 0.447, blue: 0.624, alpha: 1.0)
        case .huya: return NSColor(srgbRed: 1.000, green: 0.549, blue: 0.000, alpha: 1.0)
        case .douyu: return NSColor(srgbRed: 1.000, green: 0.353, blue: 0.173, alpha: 1.0)
        case .douyin: return NSColor(srgbRed: 0.145, green: 0.165, blue: 0.212, alpha: 1.0)
        }
    }

    var badgeLetter: String {
        switch self {
        case .bilibili: return "B"
        case .huya: return "虎"
        case .douyu: return "斗"
        case .douyin: return "抖"
        }
    }

    var shortTitle: String {
        switch self {
        case .bilibili: return "B站"
        case .huya: return "虎牙"
        case .douyu: return "斗鱼"
        case .douyin: return "抖音"
        }
    }

    var sfSymbol: String {
        switch self {
        case .bilibili: return "tv.fill"
        case .huya: return "flame.fill"
        case .douyu: return "fish.fill"
        case .douyin: return "music.note"
        }
    }
}

/// AppKit hover sensor that tracks only enter/exit boundaries (never `.mouseMoved`)
/// so moving the cursor produces zero Mach IPC wakeups inside the rect.
struct BoundaryHoverView: NSViewRepresentable {
    var isEnabled: Bool = true
    var onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> BoundaryHoverNSView {
        let view = BoundaryHoverNSView()
        view.onHoverChange = onHoverChange
        view.isEnabled = isEnabled
        return view
    }

    func updateNSView(_ nsView: BoundaryHoverNSView, context: Context) {
        nsView.onHoverChange = onHoverChange
        if nsView.isEnabled != isEnabled {
            nsView.isEnabled = isEnabled
        }
    }
}

final class BoundaryHoverNSView: NSView {
    var isEnabled: Bool = true {
        didSet {
            if oldValue != isEnabled {
                syncState()
            }
        }
    }
    var onHoverChange: ((Bool) -> Void)?

    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncState()
    }

    override func viewDidHide() {
        super.viewDidHide()
        clearHoverIfNeeded()
        updateTrackingAreas()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateTrackingAreas()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        guard isEnabled, window != nil, !isHiddenOrHasHiddenAncestor else {
            trackingArea = nil
            clearHoverIfNeeded()
            return
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled, !isHiddenOrHasHiddenAncestor, !isHovered else { return }
        isHovered = true
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        onHoverChange?(false)
    }

    private func syncState() {
        if !isEnabled || window == nil {
            clearHoverIfNeeded()
        }
        updateTrackingAreas()
    }

    private func clearHoverIfNeeded() {
        guard isHovered else { return }
        isHovered = false
        onHoverChange?(false)
    }
}

import AppKit
import SwiftUI

struct ChipStripItem: Equatable, Identifiable {
    let id: String
    let title: String
}

enum ChipStripStyle: Equatable {
    case primary
    case secondary

    var barHeight: CGFloat {
        switch self {
        case .primary: return 38
        case .secondary: return 30
        }
    }

    var leadingPadding: CGFloat {
        switch self {
        case .primary: return 20
        case .secondary: return 22
        }
    }

    var trailingPadding: CGFloat {
        switch self {
        case .primary: return 20
        case .secondary: return 22
        }
    }

    var itemSpacing: CGFloat {
        switch self {
        case .primary: return 4
        case .secondary: return 6
        }
    }

    var horizontalTextPadding: CGFloat {
        switch self {
        case .primary: return 11
        case .secondary: return 9
        }
    }

    var verticalTextPadding: CGFloat {
        switch self {
        case .primary: return 5
        case .secondary: return 3.5
        }
    }

    var fontSize: CGFloat {
        switch self {
        case .primary: return 12.5
        case .secondary: return 11.5
        }
    }

    var buttonHeight: CGFloat {
        switch self {
        case .primary: return 26
        case .secondary: return 22
        }
    }
}

struct NativeChipStrip: NSViewRepresentable {
    var items: [ChipStripItem]
    var selectedID: String
    var style: ChipStripStyle
    var isActive: Bool = true
    var onSelect: (String) -> Void

    func makeNSView(context: Context) -> NativeChipStripView {
        let view = NativeChipStripView(style: style)
        view.onSelect = onSelect
        view.update(items: items, selectedID: selectedID, style: style, isActive: isActive)
        return view
    }

    func updateNSView(_ nsView: NativeChipStripView, context: Context) {
        nsView.onSelect = onSelect
        nsView.update(items: items, selectedID: selectedID, style: style, isActive: isActive)
    }
}

/// Plain AppKit horizontal chip bar (intentionally NOT an NSScrollView) so
/// NSSplitViewController never treats it as a titlebar-underflowing scroll view
/// or installs a macOS 26 scroll-pocket overlay that swallows top-edge clicks.
final class NativeChipStripView: NSView {
    var onSelect: ((String) -> Void)?

    private var style: ChipStripStyle
    private var items: [ChipStripItem] = []
    private var selectedID = ""
    private var buttons: [ChipPillButton] = []
    private var scrollOffset: CGFloat = 0
    private var totalContentWidth: CGFloat = 0
    private var isTrackingActive = true

    private let contentView = FlippedContainerView()
    private let leftOverflowContainer = FlippedContainerView()
    private let rightOverflowContainer = FlippedContainerView()
    private let leftArrowButton = NSButton()
    private let rightArrowButton = NSButton()

    private let overflowWidth: CGFloat = 28
    private let arrowStep: CGFloat = 200

    internal var chipButtonsForTesting: [NSButton] { buttons }
    internal var currentScrollOffsetForTesting: CGFloat { scrollOffset }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: style.barHeight)
    }

    init(style: ChipStripStyle = .primary) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true

        contentView.wantsLayer = true
        addSubview(contentView)

        configureOverflowControl(
            container: leftOverflowContainer,
            button: leftArrowButton,
            symbolName: "chevron.left",
            action: #selector(scrollLeftClicked),
            accessibilityTitle: "向左滚动分类"
        )
        configureOverflowControl(
            container: rightOverflowContainer,
            button: rightArrowButton,
            symbolName: "chevron.right",
            action: #selector(scrollRightClicked),
            accessibilityTitle: "向右滚动分类"
        )
        addSubview(leftOverflowContainer)
        addSubview(rightOverflowContainer)
        updateSurfaceColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurfaceColors()
        for button in buttons {
            button.refreshVisualStyle()
        }
    }

    func update(items newItems: [ChipStripItem], selectedID newSelectedID: String, style newStyle: ChipStripStyle, isActive newIsActive: Bool = true) {
        let styleChanged = (style != newStyle)
        let itemsChanged = (items != newItems)
        let selectionChanged = (selectedID != newSelectedID)
        let activeChanged = (isTrackingActive != newIsActive)

        style = newStyle
        selectedID = newSelectedID

        if activeChanged {
            isTrackingActive = newIsActive
            isHidden = !newIsActive
            for button in buttons {
                button.isTrackingActive = newIsActive
            }
        }

        if styleChanged {
            invalidateIntrinsicContentSize()
        }

        if itemsChanged || styleChanged {
            items = newItems
            scrollOffset = 0
            rebuildButtons()
            layoutChips()
            ensureSelectedVisible()
        } else if selectionChanged {
            updateSelectionStates()
            layoutChips()
            ensureSelectedVisible()
        }
    }

    override func layout() {
        super.layout()
        layoutChips()
        ensureSelectedVisible()
    }

    override func scrollWheel(with event: NSEvent) {
        let maxOffset = maxScrollOffset()
        guard maxOffset > 0 else {
            super.scrollWheel(with: event)
            return
        }
        if abs(event.scrollingDeltaX) > 0.1 {
            setScrollOffset(scrollOffset - event.scrollingDeltaX)
        } else if abs(event.scrollingDeltaY) > 0.1 {
            setScrollOffset(scrollOffset - event.scrollingDeltaY)
        } else {
            super.scrollWheel(with: event)
        }
    }

    @objc private func handleChipClick(_ sender: NSButton) {
        guard items.indices.contains(sender.tag) else { return }
        let tappedID = items[sender.tag].id
        selectedID = tappedID
        updateSelectionStates()
        layoutChips()
        ensureSelectedVisible()
        onSelect?(tappedID)
    }

    @objc private func scrollLeftClicked() {
        setScrollOffset(scrollOffset - arrowStep)
    }

    @objc private func scrollRightClicked() {
        setScrollOffset(scrollOffset + arrowStep)
    }

    private func configureOverflowControl(
        container: FlippedContainerView,
        button: NSButton,
        symbolName: String,
        action: Selector,
        accessibilityTitle: String
    ) {
        container.wantsLayer = true
        container.isHidden = true

        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.title = ""
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityTitle)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = action
        button.setAccessibilityLabel(accessibilityTitle)
        button.wantsLayer = true
        container.addSubview(button)
    }

    private func updateSurfaceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let bg = NSColor.windowBackgroundColor.cgColor
            layer?.backgroundColor = bg
            leftOverflowContainer.layer?.backgroundColor = bg
            rightOverflowContainer.layer?.backgroundColor = bg
            leftArrowButton.contentTintColor = .secondaryLabelColor
            rightArrowButton.contentTintColor = .secondaryLabelColor
        }
    }

    private func rebuildButtons() {
        for button in buttons {
            button.removeFromSuperview()
        }
        buttons.removeAll(keepingCapacity: true)

        for (index, item) in items.enumerated() {
            let button = ChipPillButton(style: style)
            button.tag = index
            button.title = item.title
            button.isChipSelected = (item.id == selectedID)
            button.isTrackingActive = isTrackingActive
            button.target = self
            button.action = #selector(handleChipClick(_:))
            contentView.addSubview(button)
            buttons.append(button)
        }
    }

    private func updateSelectionStates() {
        for (index, button) in buttons.enumerated() where items.indices.contains(index) {
            button.isChipSelected = (items[index].id == selectedID)
        }
    }

    private func layoutChips() {
        let height = bounds.height > 0 ? bounds.height : style.barHeight
        let buttonHeight = style.buttonHeight
        let buttonY: CGFloat
        switch style {
        case .primary:
            buttonY = max(0, floor((height - buttonHeight) / 2))
        case .secondary:
            buttonY = max(0, floor((height - buttonHeight) / 2) - 1)
        }

        var cursorX = style.leadingPadding
        for button in buttons {
            let width = button.preferredWidth()
            button.frame = NSRect(x: cursorX, y: buttonY, width: width, height: buttonHeight)
            button.updateCornerRadius()
            cursorX += width + style.itemSpacing
        }
        if !buttons.isEmpty {
            cursorX -= style.itemSpacing
        }
        totalContentWidth = cursorX + style.trailingPadding

        let clamped = clampOffset(scrollOffset)
        scrollOffset = clamped
        contentView.frame = NSRect(x: -clamped, y: 0, width: max(totalContentWidth, bounds.width), height: height)

        updateOverflowButtons(height: height)
    }

    private func updateOverflowButtons(height: CGFloat) {
        let maxOffset = maxScrollOffset()
        let showLeft = bounds.width > 0 && scrollOffset > 1
        let showRight = bounds.width > 0 && scrollOffset < maxOffset - 1

        leftOverflowContainer.isHidden = !showLeft
        leftOverflowContainer.frame = NSRect(x: 0, y: 0, width: overflowWidth, height: height)
        leftArrowButton.frame = NSRect(x: 2, y: 0, width: overflowWidth - 4, height: height)

        rightOverflowContainer.isHidden = !showRight
        rightOverflowContainer.frame = NSRect(x: max(0, bounds.width - overflowWidth), y: 0, width: overflowWidth, height: height)
        rightArrowButton.frame = NSRect(x: 2, y: 0, width: overflowWidth - 4, height: height)
    }

    private func ensureSelectedVisible() {
        guard bounds.width > 0,
              let index = items.firstIndex(where: { $0.id == selectedID }),
              buttons.indices.contains(index) else {
            return
        }
        let maxOffset = maxScrollOffset()
        guard maxOffset > 0 else {
            if scrollOffset != 0 {
                setScrollOffset(0)
            }
            return
        }
        let chipFrame = buttons[index].frame
        let leftSafe = overflowWidth + 6
        let rightSafe = bounds.width - overflowWidth - 6
        let visibleMinX = chipFrame.minX - scrollOffset
        let visibleMaxX = chipFrame.maxX - scrollOffset

        if visibleMinX < leftSafe {
            let target = index == 0 ? 0 : (chipFrame.minX - leftSafe)
            setScrollOffset(target)
        } else if visibleMaxX > rightSafe {
            let target = index == buttons.count - 1 ? maxOffset : (chipFrame.maxX - (bounds.width - overflowWidth - 6))
            setScrollOffset(target)
        }
    }

    private func maxScrollOffset() -> CGFloat {
        guard bounds.width > 0 else { return 0 }
        return max(0, totalContentWidth - bounds.width)
    }

    private func clampOffset(_ offset: CGFloat) -> CGFloat {
        let maxOffset = maxScrollOffset()
        return min(max(0, offset), maxOffset)
    }

    private func setScrollOffset(_ newOffset: CGFloat) {
        let clamped = clampOffset(newOffset)
        guard abs(clamped - scrollOffset) > 0.01 || abs(contentView.frame.origin.x + clamped) > 0.01 else {
            return
        }
        scrollOffset = clamped
        let height = bounds.height > 0 ? bounds.height : style.barHeight
        contentView.frame = NSRect(x: -clamped, y: 0, width: max(totalContentWidth, bounds.width), height: height)
        updateOverflowButtons(height: height)
    }
}

private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}

private final class ChipPillButton: NSButton {
    let style: ChipStripStyle
    var isChipSelected = false {
        didSet {
            if oldValue != isChipSelected {
                refreshVisualStyle()
            }
        }
    }

    var isTrackingActive = true {
        didSet {
            if oldValue != isTrackingActive {
                if !isTrackingActive && isHovered {
                    isHovered = false
                    refreshVisualStyle()
                }
                updateTrackingAreas()
            }
        }
    }

    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var title: String {
        didSet {
            setAccessibilityTitle(title)
            needsDisplay = true
        }
    }

    init(style: ChipStripStyle) {
        self.style = style
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        wantsLayer = true
        layer?.masksToBounds = true
        refreshVisualStyle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        guard isTrackingActive else {
            trackingArea = nil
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
        guard isTrackingActive, !isHiddenOrHasHiddenAncestor, !isHovered else { return }
        isHovered = true
        refreshVisualStyle()
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        refreshVisualStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshVisualStyle()
    }

    override func layout() {
        super.layout()
        updateCornerRadius()
    }

    func updateCornerRadius() {
        layer?.cornerRadius = style == .primary ? bounds.height / 2 : 6
    }

    func preferredWidth() -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: currentFont()]
        let size = (title as NSString).size(withAttributes: attributes)
        return ceil(size.width) + style.horizontalTextPadding * 2
    }

    func refreshVisualStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill: NSColor
            switch style {
            case .primary:
                if isChipSelected {
                    fill = NSColor.controlAccentColor.withAlphaComponent(0.14)
                } else if isHovered {
                    fill = NSColor.labelColor.withAlphaComponent(0.06)
                } else {
                    fill = .clear
                }
            case .secondary:
                if isChipSelected {
                    fill = NSColor.labelColor.withAlphaComponent(0.09)
                } else if isHovered {
                    fill = NSColor.labelColor.withAlphaComponent(0.05)
                } else {
                    fill = .clear
                }
            }
            layer?.backgroundColor = fill.cgColor
            updateCornerRadius()
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let font = currentFont()
        let textColor: NSColor
        switch style {
        case .primary:
            if isChipSelected {
                textColor = .controlAccentColor
            } else if isHovered {
                textColor = .labelColor
            } else {
                textColor = .secondaryLabelColor
            }
        case .secondary:
            if isChipSelected {
                textColor = .labelColor
            } else if isHovered {
                textColor = .labelColor
            } else {
                textColor = .secondaryLabelColor
            }
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
        ]
        let textSize = (title as NSString).size(withAttributes: attributes)
        let origin = NSPoint(
            x: (bounds.width - textSize.width) / 2,
            y: (bounds.height - textSize.height) / 2
        )
        (title as NSString).draw(at: origin, withAttributes: attributes)
    }

    private func currentFont() -> NSFont {
        let weight: NSFont.Weight
        switch style {
        case .primary:
            weight = isChipSelected ? .semibold : .regular
        case .secondary:
            weight = isChipSelected ? .medium : .regular
        }
        return NSFont.systemFont(ofSize: style.fontSize, weight: weight)
    }
}

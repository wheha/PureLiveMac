import AppKit
import QuartzCore
import SwiftUI

/// Native AppKit recycled collection-view grid (matches Photos / TV / Finder).
/// Replaces SwiftUI's non-recycling LazyVGrid so scrolling, room switching, and
/// pointer movement across 30+ live cards avoid full graph diffs and `.mouseMoved` IPC.
struct NativeRoomGrid: NSViewRepresentable {
    var rooms: [LiveRoom]
    var favoriteIDs: Set<String>
    var showPlatformBadge: Bool = false
    var showLiveStatusBadge: Bool = false
    var isCheckingLiveStatus: Bool = false
    var isActive: Bool = true
    var scrollResetKey: String = ""
    var onOpen: (LiveRoom) -> Void
    var onFavorite: (LiveRoom) -> Void

    func makeNSView(context: Context) -> NativeRoomGridView {
        let view = NativeRoomGridView()
        view.onOpen = onOpen
        view.onFavorite = onFavorite
        view.update(
            rooms: rooms,
            favoriteIDs: favoriteIDs,
            showPlatformBadge: showPlatformBadge,
            showLiveStatusBadge: showLiveStatusBadge,
            isCheckingLiveStatus: isCheckingLiveStatus,
            isActive: isActive,
            scrollResetKey: scrollResetKey
        )
        return view
    }

    func updateNSView(_ nsView: NativeRoomGridView, context: Context) {
        nsView.onOpen = onOpen
        nsView.onFavorite = onFavorite
        nsView.update(
            rooms: rooms,
            favoriteIDs: favoriteIDs,
            showPlatformBadge: showPlatformBadge,
            showLiveStatusBadge: showLiveStatusBadge,
            isCheckingLiveStatus: isCheckingLiveStatus,
            isActive: isActive,
            scrollResetKey: scrollResetKey
        )
    }
}

@MainActor
final class NativeRoomGridView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    var onOpen: ((LiveRoom) -> Void)?
    var onFavorite: ((LiveRoom) -> Void)?

    private let scrollView = NSScrollView()
    private let collectionView = NSCollectionView()
    private let flowLayout = NSCollectionViewFlowLayout()

    private var rooms: [LiveRoom] = []
    private var favoriteIDs: Set<String> = []
    private var showPlatformBadge = false
    private var showLiveStatusBadge = false
    private var isCheckingLiveStatus = false
    private var isGridActive = true
    private var lastScrollResetKey = ""
    private var lastLayoutWidth: CGFloat = 0

    internal var collectionViewForTesting: NSCollectionView { collectionView }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        flowLayout.sectionInset = NSEdgeInsets(top: 18, left: 22, bottom: 28, right: 22)
        flowLayout.minimumInteritemSpacing = 18
        flowLayout.minimumLineSpacing = 22

        collectionView.collectionViewLayout = flowLayout
        collectionView.isSelectable = false
        collectionView.allowsMultipleSelection = false
        collectionView.register(RoomCollectionItem.self, forItemWithIdentifier: RoomCollectionItem.reuseIdentifier)
        collectionView.dataSource = self
        collectionView.delegate = self

        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        addSubview(scrollView)

        updateSurfaceColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurfaceColors()
        for case let item as RoomCollectionItem in collectionView.visibleItems() {
            item.refreshAppearance()
        }
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        let width = effectiveContentWidth()
        if width > 0 && abs(width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = width
            flowLayout.invalidateLayout()
        }
    }

    func update(
        rooms newRooms: [LiveRoom],
        favoriteIDs newFavoriteIDs: Set<String>,
        showPlatformBadge newShowPlatform: Bool,
        showLiveStatusBadge newShowLiveStatus: Bool,
        isCheckingLiveStatus newChecking: Bool,
        isActive newIsActive: Bool,
        scrollResetKey newResetKey: String
    ) {
        let oldIDs = rooms.map(\.id)
        let newIDs = newRooms.map(\.id)
        let sameIDs = (oldIDs == newIDs)
        let contentChanged = rooms != newRooms
            || favoriteIDs != newFavoriteIDs
            || showPlatformBadge != newShowPlatform
            || showLiveStatusBadge != newShowLiveStatus
            || isCheckingLiveStatus != newChecking
        let activeChanged = (isGridActive != newIsActive)
        let scrollKeyChanged = (lastScrollResetKey != newResetKey)

        rooms = newRooms
        favoriteIDs = newFavoriteIDs
        showPlatformBadge = newShowPlatform
        showLiveStatusBadge = newShowLiveStatus
        isCheckingLiveStatus = newChecking
        lastScrollResetKey = newResetKey

        if activeChanged {
            isGridActive = newIsActive
            isHidden = !newIsActive
            for case let item as RoomCollectionItem in collectionView.visibleItems() {
                item.setGridActive(newIsActive)
            }
        }

        if !contentChanged {
            if scrollKeyChanged {
                resetScrollPosition()
            }
            return
        }

        if sameIDs {
            for case let item as RoomCollectionItem in collectionView.visibleItems() {
                guard let indexPath = collectionView.indexPath(for: item),
                      rooms.indices.contains(indexPath.item) else {
                    continue
                }
                configureItem(item, at: indexPath.item)
            }
        } else {
            collectionView.reloadData()
            if scrollKeyChanged {
                resetScrollPosition()
            }
        }
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        rooms.count
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        let raw = collectionView.makeItem(withIdentifier: RoomCollectionItem.reuseIdentifier, for: indexPath)
        guard let item = raw as? RoomCollectionItem else {
            return raw
        }
        if rooms.indices.contains(indexPath.item) {
            configureItem(item, at: indexPath.item)
        }
        return item
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        layout collectionViewLayout: NSCollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> NSSize {
        let width = effectiveContentWidth()
        let available = max(200, width - 44)
        let columns = max(1, Int(floor((available + 18) / (248 + 18))))
        let itemWidth = floor((available - CGFloat(columns - 1) * 18) / CGFloat(columns))
        let coverHeight = floor(itemWidth * 9.0 / 16.0)
        return NSSize(width: itemWidth, height: coverHeight + 60)
    }

    private func configureItem(_ item: RoomCollectionItem, at index: Int) {
        let room = rooms[index]
        item.configure(
            room: room,
            isFavorite: favoriteIDs.contains(room.id),
            showPlatformBadge: showPlatformBadge,
            showLiveStatusBadge: showLiveStatusBadge,
            isCheckingLiveStatus: isCheckingLiveStatus,
            isGridActive: isGridActive,
            onOpen: { [weak self] in
                self?.onOpen?(room)
            },
            onFavorite: { [weak self] in
                self?.onFavorite?(room)
            }
        )
    }

    private func effectiveContentWidth() -> CGFloat {
        let w = scrollView.contentSize.width
        return w > 0 ? w : bounds.width
    }

    private func resetScrollPosition() {
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func updateSurfaceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            scrollView.backgroundColor = .windowBackgroundColor
            collectionView.backgroundColors = [.windowBackgroundColor]
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }
}

@MainActor
final class RoomCollectionItem: NSCollectionViewItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("RoomCollectionItem")

    private var cardView: RoomCardItemView {
        view as! RoomCardItemView
    }

    private var coverTask: Task<Void, Never>?
    private var avatarTask: Task<Void, Never>?
    private var currentCoverKey = ""
    private var currentAvatarKey = ""

    override func loadView() {
        view = RoomCardItemView(frame: .zero)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        coverTask?.cancel()
        coverTask = nil
        avatarTask?.cancel()
        avatarTask = nil
        currentCoverKey = ""
        currentAvatarKey = ""
        cardView.resetForReuse()
    }

    func setGridActive(_ active: Bool) {
        cardView.isGridActive = active
    }

    func refreshAppearance() {
        cardView.refreshAppearance()
    }

    func configure(
        room: LiveRoom,
        isFavorite: Bool,
        showPlatformBadge: Bool,
        showLiveStatusBadge: Bool,
        isCheckingLiveStatus: Bool,
        isGridActive: Bool,
        onOpen: @escaping () -> Void,
        onFavorite: @escaping () -> Void
    ) {
        cardView.applyContent(
            room: room,
            isFavorite: isFavorite,
            showPlatformBadge: showPlatformBadge,
            showLiveStatusBadge: showLiveStatusBadge,
            isCheckingLiveStatus: isCheckingLiveStatus,
            isGridActive: isGridActive,
            onOpen: onOpen,
            onFavorite: onFavorite
        )

        loadCover(urlString: room.cover)
        loadAvatar(urlString: room.avatar)
    }

    private func loadCover(urlString: String) {
        let key = "\(urlString)|520"
        if key == currentCoverKey {
            return
        }
        coverTask?.cancel()
        coverTask = nil
        currentCoverKey = key

        guard !urlString.isEmpty else {
            cardView.setCoverImage(nil)
            return
        }
        if let cached = ImageCache.shared.cachedCGImage(for: key) {
            cardView.setCoverImage(cached)
            return
        }
        cardView.setCoverImage(nil)
        coverTask = Task { @MainActor [weak self] in
            let loaded = await ImageCache.shared.loadCGImage(urlString: urlString, maxPixelSize: 520)
            guard let self, !Task.isCancelled, self.currentCoverKey == key else { return }
            self.cardView.setCoverImage(loaded)
        }
    }

    private func loadAvatar(urlString: String) {
        let key = "\(urlString)|96"
        if key == currentAvatarKey {
            return
        }
        avatarTask?.cancel()
        avatarTask = nil
        currentAvatarKey = key

        guard !urlString.isEmpty else {
            cardView.setAvatarImage(nil)
            return
        }
        if let cached = ImageCache.shared.cachedCGImage(for: key) {
            cardView.setAvatarImage(cached)
            return
        }
        cardView.setAvatarImage(nil)
        avatarTask = Task { @MainActor [weak self] in
            let loaded = await ImageCache.shared.loadCGImage(urlString: urlString, maxPixelSize: 96)
            guard let self, !Task.isCancelled, self.currentAvatarKey == key else { return }
            self.cardView.setAvatarImage(loaded)
        }
    }
}

private final class CoverTrackingView: NSView {
    var isTrackingEnabled = true {
        didSet {
            if oldValue != isTrackingEnabled {
                if !isTrackingEnabled {
                    clearHover()
                }
                updateTrackingAreas()
            }
        }
    }
    var onHoverChange: ((Bool) -> Void)?

    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            clearHover()
        }
        updateTrackingAreas()
    }

    override func viewDidHide() {
        super.viewDidHide()
        clearHover()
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
        guard isTrackingEnabled, window != nil, !isHiddenOrHasHiddenAncestor else {
            trackingArea = nil
            clearHover()
            return
        }
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(point) {
                options.insert(.assumeInside)
            }
        }
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isTrackingEnabled, !isHiddenOrHasHiddenAncestor, !isHovered else { return }
        isHovered = true
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    func resetHoverState() {
        isHovered = false
    }

    private func clearHover() {
        guard isHovered else { return }
        isHovered = false
        onHoverChange?(false)
    }
}

private final class RoomCardItemView: NSView {
    var onOpen: (() -> Void)?
    var onFavorite: (() -> Void)?

    var isGridActive = true {
        didSet {
            if oldValue != isGridActive {
                coverContainer.isTrackingEnabled = isGridActive
                if !isGridActive && isHovered {
                    isHovered = false
                    updateHoverVisuals()
                }
            }
        }
    }

    private let coverContainer = CoverTrackingView()
    private let coverImageLayer = CALayer()
    private let coverPlaceholderIcon = NSImageView()

    private let liveStatusPill = NSView()
    private let liveStatusDot = NSView()
    private let liveStatusLabel = NSTextField(labelWithString: "")

    private let favoriteButton = NSButton()

    private let platformPill = NSView()
    private let platformLabel = NSTextField(labelWithString: "")

    private let watchingPill = NSView()
    private let watchingIcon = NSImageView()
    private let watchingLabel = NSTextField(labelWithString: "")

    private static let onlineSymbolImage = NSImage(
        systemSymbolName: AudienceMetricKind.online.symbolName,
        accessibilityDescription: "在线观众"
    )?.withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
    private static let popularitySymbolImage = NSImage(
        systemSymbolName: AudienceMetricKind.popularity.symbolName,
        accessibilityDescription: "热度"
    )?.withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
    private static let unknownSymbolImage = NSImage(
        systemSymbolName: AudienceMetricKind.unknown.symbolName,
        accessibilityDescription: "观看"
    )?.withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))
    private static let popularityTintColor = NSColor(srgbRed: 1.0, green: 0.76, blue: 0.42, alpha: 0.96)

    private let avatarContainer = NSView()
    private let avatarImageLayer = CALayer()
    private let avatarLetterField = NSTextField(labelWithString: "")

    private let titleField = NSTextField(wrappingLabelWithString: "")
    private let metaField = NSTextField(labelWithString: "")

    private var currentPlatform: LivePlatform = .bilibili
    private var isFavorite = false
    private var isHovered = false
    private var mouseDownPoint: NSPoint?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupSubviews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupSubviews() {
        coverContainer.wantsLayer = true
        coverContainer.layer?.cornerRadius = AppleTheme.cardCornerRadius
        coverContainer.layer?.masksToBounds = true
        coverContainer.layer?.borderWidth = 0.5
        coverContainer.onHoverChange = { [weak self] hovered in
            guard let self else { return }
            self.isHovered = hovered
            self.updateHoverVisuals()
        }
        addSubview(coverContainer)

        coverImageLayer.contentsGravity = .resizeAspectFill
        coverImageLayer.masksToBounds = true
        coverContainer.layer?.addSublayer(coverImageLayer)

        coverPlaceholderIcon.image = NSImage(systemSymbolName: "play.tv", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .light))
        coverPlaceholderIcon.contentTintColor = .tertiaryLabelColor
        coverPlaceholderIcon.imageAlignment = .alignCenter
        coverPlaceholderIcon.imageScaling = .scaleNone
        coverContainer.addSubview(coverPlaceholderIcon)

        liveStatusPill.wantsLayer = true
        liveStatusPill.layer?.cornerRadius = AppleTheme.badgeCornerRadius
        liveStatusPill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        liveStatusDot.wantsLayer = true
        liveStatusDot.layer?.cornerRadius = 2.75
        liveStatusPill.addSubview(liveStatusDot)
        liveStatusLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
        liveStatusLabel.lineBreakMode = .byTruncatingTail
        liveStatusPill.addSubview(liveStatusLabel)
        coverContainer.addSubview(liveStatusPill)

        favoriteButton.isBordered = false
        favoriteButton.setButtonType(.momentaryChange)
        favoriteButton.title = ""
        favoriteButton.focusRingType = .none
        favoriteButton.wantsLayer = true
        favoriteButton.layer?.cornerRadius = 12
        favoriteButton.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.54).cgColor
        favoriteButton.target = self
        favoriteButton.action = #selector(favoriteClicked)
        coverContainer.addSubview(favoriteButton)

        platformPill.wantsLayer = true
        platformPill.layer?.cornerRadius = AppleTheme.badgeCornerRadius
        platformLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        platformLabel.textColor = .white
        platformPill.addSubview(platformLabel)
        coverContainer.addSubview(platformPill)

        watchingPill.wantsLayer = true
        watchingPill.layer?.cornerRadius = AppleTheme.badgeCornerRadius
        watchingPill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.58).cgColor
        watchingIcon.imageAlignment = .alignCenter
        watchingIcon.imageScaling = .scaleProportionallyDown
        watchingPill.addSubview(watchingIcon)
        watchingLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        watchingLabel.textColor = .white
        watchingPill.addSubview(watchingLabel)
        coverContainer.addSubview(watchingPill)

        avatarContainer.wantsLayer = true
        avatarContainer.layer?.cornerRadius = 14
        avatarContainer.layer?.masksToBounds = true
        avatarContainer.layer?.borderWidth = 0.5
        avatarImageLayer.contentsGravity = .resizeAspectFill
        avatarImageLayer.masksToBounds = true
        avatarContainer.layer?.addSublayer(avatarImageLayer)
        avatarLetterField.font = .systemFont(ofSize: 11, weight: .semibold)
        avatarLetterField.alignment = .center
        avatarContainer.addSubview(avatarLetterField)
        addSubview(avatarContainer)

        titleField.isEditable = false
        titleField.isSelectable = false
        titleField.isBezeled = false
        titleField.drawsBackground = false
        titleField.font = .systemFont(ofSize: 13, weight: .medium)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 2
        titleField.usesSingleLineMode = false
        titleField.cell?.wraps = true
        titleField.cell?.truncatesLastVisibleLine = true
        addSubview(titleField)

        metaField.isEditable = false
        metaField.isSelectable = false
        metaField.isBezeled = false
        metaField.drawsBackground = false
        metaField.font = .systemFont(ofSize: 11.5, weight: .regular)
        metaField.lineBreakMode = .byTruncatingTail
        addSubview(metaField)

        refreshAppearance()
    }

    func applyContent(
        room: LiveRoom,
        isFavorite: Bool,
        showPlatformBadge: Bool,
        showLiveStatusBadge: Bool,
        isCheckingLiveStatus: Bool,
        isGridActive: Bool,
        onOpen: @escaping () -> Void,
        onFavorite: @escaping () -> Void
    ) {
        self.currentPlatform = room.platform
        self.isFavorite = isFavorite
        self.isGridActive = isGridActive
        self.onOpen = onOpen
        self.onFavorite = onFavorite

        let opacity: Float
        switch room.status {
        case .live: opacity = 1.0
        case .unknown: opacity = 0.90
        case .offline, .carousel: opacity = 0.65
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        coverImageLayer.opacity = opacity
        CATransaction.commit()

        liveStatusPill.isHidden = !showLiveStatusBadge
        if showLiveStatusBadge {
            switch room.status {
            case .live:
                liveStatusDot.layer?.backgroundColor = AppleTheme.liveRedNSColor.cgColor
                liveStatusLabel.stringValue = "直播中"
                liveStatusLabel.textColor = NSColor.white.withAlphaComponent(0.96)
            case .unknown:
                liveStatusDot.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.45).cgColor
                liveStatusLabel.stringValue = isCheckingLiveStatus ? "检测中" : "状态未知"
                liveStatusLabel.textColor = NSColor.white.withAlphaComponent(0.88)
            case .offline, .carousel:
                liveStatusDot.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.45).cgColor
                liveStatusLabel.stringValue = "未开播"
                liveStatusLabel.textColor = NSColor.white.withAlphaComponent(0.88)
            }
        }

        platformPill.isHidden = !showPlatformBadge
        if showPlatformBadge {
            platformLabel.stringValue = room.platform.shortTitle
            platformPill.layer?.backgroundColor = room.platform.badgeNSColor.withAlphaComponent(0.90).cgColor
        }

        let formattedWatching = WatchingFormat.text(room.watching)
        let showWatching = room.isLive && !formattedWatching.isEmpty
        watchingPill.isHidden = !showWatching
        if showWatching {
            watchingLabel.stringValue = formattedWatching
            switch room.audienceMetric {
            case .online:
                watchingIcon.image = Self.onlineSymbolImage
                watchingIcon.contentTintColor = NSColor.white.withAlphaComponent(0.92)
            case .popularity:
                watchingIcon.image = Self.popularitySymbolImage
                watchingIcon.contentTintColor = Self.popularityTintColor
            case .unknown:
                watchingIcon.image = Self.unknownSymbolImage
                watchingIcon.contentTintColor = NSColor.white.withAlphaComponent(0.86)
            }
            watchingPill.toolTip = WatchingFormat.tooltip(raw: room.watching, metric: room.audienceMetric)
        } else {
            watchingPill.toolTip = nil
        }

        let symbolName = isFavorite ? "heart.fill" : "heart"
        favoriteButton.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: isFavorite ? "取消关注" : "关注")?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .semibold))
        favoriteButton.contentTintColor = isFavorite ? AppleTheme.liveRedNSColor : .white
        favoriteButton.toolTip = isFavorite ? "取消关注" : "关注"

        let prefix = String(room.nick.prefix(1))
        avatarLetterField.stringValue = prefix.isEmpty ? room.platform.badgeLetter : prefix
        avatarLetterField.textColor = room.platform.badgeNSColor

        titleField.stringValue = room.title

        let nickText = room.nick.isEmpty ? room.platform.title : room.nick
        let meta = NSMutableAttributedString(
            string: nickText,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11.5),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        if !room.area.isEmpty {
            meta.append(
                NSAttributedString(
                    string: " · \(room.area)",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11.5),
                        .foregroundColor: NSColor.tertiaryLabelColor,
                    ]
                )
            )
        }
        metaField.attributedStringValue = meta

        updateHoverVisuals()
        refreshAppearance()
        needsLayout = true
    }

    func setCoverImage(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        coverImageLayer.contents = image
        CATransaction.commit()
        coverPlaceholderIcon.isHidden = (image != nil)
    }

    func setAvatarImage(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        avatarImageLayer.contents = image
        CATransaction.commit()
        avatarLetterField.isHidden = (image != nil)
    }

    func resetForReuse() {
        isHovered = false
        mouseDownPoint = nil
        coverContainer.resetHoverState()
        watchingPill.toolTip = nil
        setCoverImage(nil)
        setAvatarImage(nil)
        onOpen = nil
        onFavorite = nil
        updateHoverVisuals()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            coverContainer.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            coverContainer.layer?.borderColor = (isHovered
                ? NSColor.labelColor.withAlphaComponent(0.22)
                : NSColor.labelColor.withAlphaComponent(0.08)).cgColor
            coverContainer.layer?.borderWidth = isHovered ? 1.0 : 0.5
            avatarContainer.layer?.backgroundColor = currentPlatform.badgeNSColor.withAlphaComponent(0.16).cgColor
            avatarContainer.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            titleField.textColor = .labelColor
            coverPlaceholderIcon.contentTintColor = .tertiaryLabelColor
        }
    }

    private func updateHoverVisuals() {
        favoriteButton.isHidden = !(isHovered || isFavorite)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            coverContainer.layer?.borderColor = (isHovered
                ? NSColor.labelColor.withAlphaComponent(0.22)
                : NSColor.labelColor.withAlphaComponent(0.08)).cgColor
            coverContainer.layer?.borderWidth = isHovered ? 1.0 : 0.5
        }
    }

    @objc private func favoriteClicked() {
        onFavorite?()
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil }
        guard let down = mouseDownPoint else { return }
        let up = convert(event.locationInWindow, from: nil)
        guard hypot(up.x - down.x, up.y - down.y) < 8, bounds.contains(up) else { return }
        if !favoriteButton.isHidden {
            let favFrame = convert(favoriteButton.bounds, from: favoriteButton)
            if favFrame.contains(up) {
                return
            }
        }
        onOpen?()
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let coverHeight = floor(width * 9.0 / 16.0)
        coverContainer.frame = NSRect(x: 0, y: 0, width: width, height: coverHeight)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        coverImageLayer.frame = coverContainer.bounds
        avatarImageLayer.frame = NSRect(x: 0, y: 0, width: 28, height: 28)
        CATransaction.commit()

        coverPlaceholderIcon.frame = NSRect(x: (width - 28) / 2, y: (coverHeight - 28) / 2, width: 28, height: 28)

        let inset: CGFloat = 8
        if !liveStatusPill.isHidden {
            let labelSize = liveStatusLabel.intrinsicContentSize
            let pillW = ceil(labelSize.width) + 6.5 * 2 + 5.5 + 4.5
            let pillH = ceil(labelSize.height) + 6
            liveStatusPill.frame = NSRect(x: inset, y: inset, width: pillW, height: pillH)
            liveStatusDot.frame = NSRect(x: 6.5, y: (pillH - 5.5) / 2, width: 5.5, height: 5.5)
            liveStatusLabel.frame = NSRect(x: 6.5 + 5.5 + 4.5, y: 3, width: ceil(labelSize.width), height: ceil(labelSize.height))
        }

        favoriteButton.frame = NSRect(x: width - inset - 24, y: inset, width: 24, height: 24)

        if !platformPill.isHidden {
            let size = platformLabel.intrinsicContentSize
            let pillW = ceil(size.width) + 12
            let pillH = ceil(size.height) + 5
            platformPill.frame = NSRect(x: inset, y: coverHeight - inset - pillH, width: pillW, height: pillH)
            platformLabel.frame = NSRect(x: 6, y: 2.5, width: ceil(size.width), height: ceil(size.height))
        }

        if !watchingPill.isHidden {
            let size = watchingLabel.intrinsicContentSize
            let iconSize: CGFloat = 11
            let iconGap: CGFloat = 3.5
            let padX: CGFloat = 6
            let pillW = ceil(size.width) + padX * 2 + iconSize + iconGap
            let pillH = max(ceil(size.height) + 5, iconSize + 5)
            watchingPill.frame = NSRect(x: width - inset - pillW, y: coverHeight - inset - pillH, width: pillW, height: pillH)
            watchingIcon.frame = NSRect(x: padX, y: (pillH - iconSize) / 2, width: iconSize, height: iconSize)
            watchingLabel.frame = NSRect(x: padX + iconSize + iconGap, y: (pillH - ceil(size.height)) / 2, width: ceil(size.width), height: ceil(size.height))
        }

        let metaTop = coverHeight + 8
        avatarContainer.frame = NSRect(x: 1, y: metaTop + 1, width: 28, height: 28)
        avatarLetterField.frame = NSRect(x: 0, y: 6, width: 28, height: 16)

        let textX: CGFloat = 37
        let textWidth = max(40, width - textX - 1)
        let measured = titleField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 38)) ?? NSSize(width: textWidth, height: 34)
        let titleHeight = min(34, max(17, ceil(measured.height)))
        titleField.frame = NSRect(x: textX, y: metaTop, width: textWidth, height: titleHeight)
        metaField.frame = NSRect(x: textX, y: metaTop + 36, width: textWidth, height: 15)
    }
}

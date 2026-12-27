import AppKit
import XCTest
@testable import PureLiveMac

@MainActor
final class CategoryChipBarTests: XCTestCase {
    func testNativeChipStripButtonsAreHitTestableAndClickable() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 600))
        window.contentView = host

        let strip = NativeChipStripView(style: .primary)
        strip.frame = NSRect(x: 0, y: 562, width: 960, height: 38)
        host.addSubview(strip)

        var selected = "recommend"
        strip.onSelect = { selected = $0 }

        let items = [
            ChipStripItem(id: "recommend", title: "推荐"),
            ChipStripItem(id: "1", title: "网游竞技"),
            ChipStripItem(id: "15", title: "单机热游"),
            ChipStripItem(id: "9", title: "手游休闲"),
            ChipStripItem(id: "2", title: "娱乐天地"),
        ]
        strip.update(items: items, selectedID: selected, style: .primary)
        host.layoutSubtreeIfNeeded()

        let buttons = strip.chipButtonsForTesting
        XCTAssertEqual(buttons.count, items.count)
        for button in buttons {
            XCTAssertGreaterThan(button.frame.width, 0)
            XCTAssertGreaterThan(button.frame.height, 0)
        }

        let targetButton = buttons[1]
        XCTAssertEqual(targetButton.title, "网游竞技")
        let centerInButton = NSPoint(x: targetButton.bounds.midX, y: targetButton.bounds.midY)
        let centerInHost = host.convert(centerInButton, from: targetButton)
        let hitView = host.hitTest(centerInHost)
        XCTAssertTrue(hitView === targetButton, "Expected hitTest to return 网游竞技 button, got \(String(describing: hitView))")

        targetButton.performClick(nil)
        XCTAssertEqual(selected, "1")
    }

    func testNativeChipStripHorizontalScrollAndSelectionVisibility() {
        let strip = NativeChipStripView(style: .primary)
        strip.frame = NSRect(x: 0, y: 0, width: 240, height: 38)

        let items = (0..<12).map { index in
            ChipStripItem(id: "cat-\(index)", title: "热门分类 \(index)")
        }
        strip.update(items: items, selectedID: "cat-0", style: .primary)
        strip.layoutSubtreeIfNeeded()
        XCTAssertEqual(strip.currentScrollOffsetForTesting, 0, accuracy: 0.01)

        strip.update(items: items, selectedID: "cat-11", style: .primary)
        strip.layoutSubtreeIfNeeded()

        let offset = strip.currentScrollOffsetForTesting
        XCTAssertGreaterThan(offset, 0)

        let lastButton = strip.chipButtonsForTesting[11]
        let visibleMinX = lastButton.frame.minX - offset
        let visibleMaxX = lastButton.frame.maxX - offset
        XCTAssertGreaterThanOrEqual(visibleMinX, 0)
        XCTAssertLessThanOrEqual(visibleMaxX, strip.bounds.width + 0.5)
    }

    func testWindowChromeVideoFullScreenTogglesToolbarAndSeparator() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let toolbar = NSToolbar(identifier: "TestToolbar")
        window.toolbar = toolbar

        WindowChromeInstaller.apply(to: window, appearanceMode: .system, isVideoFullScreen: true)
        XCTAssertEqual(window.toolbar?.isVisible, false)
        XCTAssertEqual(window.titlebarSeparatorStyle, .none)
        XCTAssertEqual(window.backgroundColor, .black)

        WindowChromeInstaller.apply(to: window, appearanceMode: .system, isVideoFullScreen: false)
        XCTAssertEqual(window.toolbar?.isVisible, true)
        XCTAssertEqual(window.titlebarSeparatorStyle, .line)
        XCTAssertEqual(window.backgroundColor, .windowBackgroundColor)
    }

    func testNativeChipStripDropsTrackingAreasWhenInactive() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 600))
        window.contentView = host

        let strip = NativeChipStripView(style: .primary)
        strip.frame = NSRect(x: 0, y: 562, width: 960, height: 38)
        host.addSubview(strip)

        let items = [
            ChipStripItem(id: "recommend", title: "推荐"),
            ChipStripItem(id: "1", title: "网游竞技"),
            ChipStripItem(id: "15", title: "单机热游"),
        ]
        strip.update(items: items, selectedID: "recommend", style: .primary, isActive: true)
        host.layoutSubtreeIfNeeded()
        for button in strip.chipButtonsForTesting {
            button.updateTrackingAreas()
        }
        XCTAssertFalse(strip.isHidden)
        XCTAssertTrue(strip.chipButtonsForTesting.allSatisfy { !$0.trackingAreas.isEmpty })

        strip.update(items: items, selectedID: "recommend", style: .primary, isActive: false)
        XCTAssertTrue(strip.isHidden)
        XCTAssertTrue(strip.chipButtonsForTesting.allSatisfy { $0.trackingAreas.isEmpty })

        strip.update(items: items, selectedID: "recommend", style: .primary, isActive: true)
        XCTAssertFalse(strip.isHidden)
        XCTAssertTrue(strip.chipButtonsForTesting.allSatisfy { !$0.trackingAreas.isEmpty })
    }

    func testBoundaryHoverViewUsesOnlyEnterExitAndDropsTrackingWhenDisabled() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = host

        let sensor = BoundaryHoverNSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        sensor.isEnabled = true
        host.addSubview(sensor)
        sensor.updateTrackingAreas()

        XCTAssertNil(sensor.hitTest(NSPoint(x: 50, y: 50)))
        XCTAssertEqual(sensor.trackingAreas.count, 1)
        let options = sensor.trackingAreas[0].options
        XCTAssertTrue(options.contains(.mouseEnteredAndExited))
        XCTAssertFalse(options.contains(.mouseMoved))

        sensor.isEnabled = false
        XCTAssertTrue(sensor.trackingAreas.isEmpty)
    }

    func testPlayerNSViewRemovesMouseMovedWhenControlsVisible() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 450),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 450))
        window.contentView = host

        let playerView = PlayerNSView(frame: NSRect(x: 0, y: 0, width: 800, height: 450))
        playerView.isInteractive = true
        playerView.isHidden = false
        playerView.controlsVisible = true
        host.addSubview(playerView)
        playerView.updateTrackingAreas()

        XCTAssertEqual(playerView.trackingAreas.count, 1)
        XCTAssertFalse(playerView.trackingAreas[0].options.contains(.mouseMoved))

        playerView.controlsVisible = false
        XCTAssertEqual(playerView.trackingAreas.count, 1)
        XCTAssertTrue(playerView.trackingAreas[0].options.contains(.mouseMoved))

        playerView.isInteractive = false
        playerView.updateTrackingAreas()
        XCTAssertTrue(playerView.trackingAreas.isEmpty)
    }
}

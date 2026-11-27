import AppKit
import Carbon
import class SwiftUI.NSHostingView
import XCTest
@testable import ClipboardHistory

@MainActor
final class ClipboardHistoryStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testDuplicateTextMovesExistingEntryToFront() {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("first"))
        store.add(.text("second"))
        store.add(.text("first"))

        XCTAssertEqual(store.entries.count, 2)
        XCTAssertEqual(store.entries.first?.text, "first")
    }

    func testPasteboardIgnoreMarkerAppliesOnlyToTheExactChangeCount() {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("existing"))
        let existingID = store.entries[0].id

        store.markPasteboardChangeIgnored(changeCount: 20)
        if !store.consumeIgnoredPasteboardChange(changeCount: 20) {
            store.add(.text("app-restored paste"))
        }
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertEqual(store.entries[0].id, existingID)

        store.markPasteboardChangeIgnored(changeCount: 21)
        if !store.consumeIgnoredPasteboardChange(changeCount: 22) {
            store.add(.text("real user copy"))
        }
        XCTAssertEqual(store.entries.first?.text, "real user copy")
        XCTAssertEqual(store.entries.count, 2)
    }

    func testUnavailableSavedPayloadDoesNotClearCurrentClipboard() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        let permission = DeviceControlAuthorization(
            trustCheck: { _ in true }, eventPostingPreflight: { true },
            keyboardCapturePreflight: { false }, supportsFinderCut: false
        )
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipboardHistoryTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("keep this", forType: .string))
        let missingItem = ClipboardEntry(kind: .generic, fingerprint: "missing-snapshot")
        let coordinator = PasteCoordinator(historyStore: store, permissionManager: permission, pasteboard: pasteboard)

        XCTAssertFalse(coordinator.copyToPasteboard(missingItem))
        XCTAssertEqual(pasteboard.string(forType: .string), "keep this")
        XCTAssertFalse(store.consumeIgnoredPasteboardChange(changeCount: pasteboard.changeCount))
    }

    func testFailedPasteboardWriteRollsBackPreviousClipboardAndDoesNotMarkItIgnored() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("replacement"))
        let entry = try XCTUnwrap(store.entries.first)
        let permission = DeviceControlAuthorization(
            trustCheck: { _ in true }, eventPostingPreflight: { true },
            keyboardCapturePreflight: { false }, supportsFinderCut: false
        )
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ClipboardHistoryTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.setString("original clipboard", forType: .string))
        var writeCount = 0
        let coordinator = PasteCoordinator(
            historyStore: store,
            permissionManager: permission,
            pasteboard: pasteboard,
            writeSnapshot: { snapshot, pasteboard in
                writeCount += 1
                if writeCount == 1 {
                    pasteboard.clearContents() // Model a failed writer after destructive replacement began.
                    return false
                }
                return snapshot.restore(to: pasteboard)
            }
        )

        XCTAssertFalse(coordinator.copyToPasteboard(entry))
        XCTAssertEqual(writeCount, 2, "A failed write should attempt one rollback")
        XCTAssertEqual(pasteboard.string(forType: .string), "original clipboard")
        XCTAssertFalse(store.consumeIgnoredPasteboardChange(changeCount: pasteboard.changeCount))
    }

    func testLoginStartupFailureIsVisibleAndRegistrationCanBeRetried() {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = StubLoginItemManager()
        service.shouldFailRegistration = true
        let controller = LaunchAtLoginController(service: service, defaults: defaults)

        controller.configureByDefaultIfNeeded()

        XCTAssertFalse(controller.isEnabled)
        XCTAssertTrue(controller.errorMessage?.contains("test registration failure") == true)
        XCTAssertFalse(defaults.bool(forKey: "didConfigureLaunchAtLogin"), "A failed first attempt must be retried on a later launch")

        service.shouldFailRegistration = false
        controller.configureByDefaultIfNeeded()

        XCTAssertTrue(controller.isEnabled)
        XCTAssertNil(controller.errorMessage)
        XCTAssertTrue(defaults.bool(forKey: "didConfigureLaunchAtLogin"))
    }

    func testLoginStartupApprovalRequirementShowsSystemSettingsInstructions() {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = StubLoginItemManager()
        service.needsApproval = true
        let controller = LaunchAtLoginController(service: service, defaults: defaults)

        controller.configureByDefaultIfNeeded()

        XCTAssertFalse(controller.isEnabled)
        XCTAssertTrue(controller.errorMessage?.contains("General > Login Items") == true)
    }

    func testPinnedEntriesSurviveCapacityEviction() {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("pinned"))
        guard let pinned = store.entries.first else { return XCTFail("Expected an entry") }
        store.togglePin(pinned)
        for index in 0...ClipboardHistoryStore.maximumEntries {
            store.add(.text("item-\(index)"))
        }

        XCTAssertTrue(store.entries.contains(where: { $0.text == "pinned" && $0.isPinned }))
        XCTAssertEqual(store.entries.count, ClipboardHistoryStore.maximumEntries)
    }

    func testClearAllRemovesPinnedItemsAndPersistedHistory() {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("keep"))
        store.togglePin(store.entries[0])
        store.clearAll()

        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(ClipboardHistoryStore(storageDirectory: directory).entries.isEmpty)
    }

    func testNativeClearAllControlClearsAssetsAndPersistsWithoutChangingClipboard() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        try populateRecentMenu(store)
        store.togglePin(store.entries[0])
        let controller = makePanelController(store: store)
        let recent = makePanelController(store: store, presentation: .menuBar)
        controller.show()
        defer { controller.hide(); recent.hide() }
        controller.window.contentView?.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(controller.clearAllButton)
        XCTAssertEqual(button.identifier?.rawValue, "ClipboardHistory.ClearAll")
        XCTAssertTrue(button.isEnabled)
        let frameView = try XCTUnwrap(controller.window.contentView?.superview)
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: frameView)
        let hit = frameView.hitTest(center)
        XCTAssertTrue(hit === button || hit?.isDescendant(of: button) == true,
                      "The visible control must receive mouse clicks: button=\(button.frame), bounds=\(button.bounds), center=\(center), hit=\(String(describing: hit)), super=\(String(describing: button.superview))")
        try attachPanelImage(controller.window, name: "Clear All native control")
        let clipboardCount = NSPasteboard.general.changeCount
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("Images").path).isEmpty)
        button.performClick(nil) // Actual native target/action, not the store method.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertTrue(recent.recentEntries.isEmpty)
        XCTAssertTrue(controller.window.isVisible)
        XCTAssertFalse(button.isEnabled)
        XCTAssertTrue(ClipboardHistoryStore(storageDirectory: directory).entries.isEmpty)
        for folder in ["Images", "Pasteboards"] {
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent(folder).path).isEmpty)
        }
        XCTAssertEqual(NSPasteboard.general.changeCount, clipboardCount)
    }

    func testPreviewPassesClearAllClickToNativeControlInOneAction() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("Disposable history only"))
        let permission = DeviceControlAuthorization(trustCheck: { _ in true }, eventPostingPreflight: { true }, keyboardCapturePreflight: { false }, supportsFinderCut: false)
        let preview = ClipboardPreviewController(historyStore: store)
        let controller = ClipboardPanelController(historyStore: store,
            pasteCoordinator: PasteCoordinator(historyStore: store, permissionManager: permission), previewController: preview)
        controller.show()
        defer { controller.hide() }
        controller.showPreview(for: try XCTUnwrap(store.entries.first))
        let button = try XCTUnwrap(controller.clearAllButton)
        // Put the owner header outside its preview; the user can click it.
        controller.window.setFrameOrigin(NSPoint(x: preview.window.frame.minX - 460, y: preview.window.frame.minY))
        let location = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: 0,
            windowNumber: controller.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        let clipboardCount = NSPasteboard.general.changeCount
        XCTAssertTrue(preview.handleClick(click) === click, "Dismissing preview must not swallow the button's click")
        button.performClick(nil)
        XCTAssertFalse(preview.isVisible)
        XCTAssertTrue(controller.window.isVisible)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(NSPasteboard.general.changeCount, clipboardCount)
    }

    func testHistoryOpeningDoesNotFocusClearAllButTabStillWorks() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("Focus test"))
        let controller = makePanelController(store: store)
        defer { controller.hide() }
        for _ in 0..<2 {
            controller.show()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
            XCTAssertTrue(controller.window.firstResponder === controller.window)
            XCTAssertTrue(controller.handlePreviewKeyEvent(try previewKeyEvent(window: controller.window, keyCode: UInt16(kVK_Tab))))
            XCTAssertFalse(controller.window.firstResponder === controller.window)
            XCTAssertTrue(controller.handlePreviewKeyEvent(try previewKeyEvent(window: controller.window, keyCode: UInt16(kVK_Tab), modifiers: .shift)))
            XCTAssertEqual(store.entries.count, 1)
            controller.hide()
        }
    }

    func testPreviewFrameStaysCenteredAcrossSquareWideTallAndRapidChanges() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        let controller = makePanelController(store: store)
        controller.show()
        defer { controller.hide() }
        let visible = try XCTUnwrap(controller.window.screen ?? NSScreen.main).visibleFrame
        let sizes = [NSSize(width: 900, height: 900), NSSize(width: 3000, height: 120),
                     NSSize(width: 120, height: 3000), NSSize(width: 3000, height: 120)]
        var samples: [ClipboardEntry] = []
        for size in sizes {
            let image = NSImage(size: size, flipped: false) { rect in
                NSColor.systemTeal.setFill(); rect.fill(); return true
            }
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            store.add(.image(try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))))
            let entry = try XCTUnwrap(store.entries.first)
            samples.append(entry)
            controller.showPreview(for: entry)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            let frame = controller.previewWindow.frame
            XCTAssertEqual(frame.midX, visible.midX, accuracy: 1)
            XCTAssertEqual(frame.midY, visible.midY, accuracy: 1)
            XCTAssertTrue(visible.contains(frame))
        }
        // Replace several differently sized previews without draining the run
        // loop: only the final presentation's deferred correction may run.
        for entry in samples { controller.showPreview(for: entry) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let wideSize = PreviewLayout.imagePreviewSize(imagePixelSize: sizes[3], visibleFrame: visible)
        let expectedWideFrame = PreviewLayout.centeredFrame(size: wideSize, visibleFrame: visible)
        // AppKit aligns window frames to device pixels.
        XCTAssertEqual(controller.previewWindow.frame.midX, expectedWideFrame.midX, accuracy: 1)
        XCTAssertEqual(controller.previewWindow.frame.midY, expectedWideFrame.midY, accuracy: 1)
        XCTAssertEqual(controller.previewWindow.frame.width, expectedWideFrame.width, accuracy: 1)
        XCTAssertEqual(controller.previewWindow.frame.height, expectedWideFrame.height, accuracy: 1)
        controller.showPreview(for: samples[0])
        controller.hide()
        controller.show()
        controller.showPreview(for: samples[2])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let tallSize = PreviewLayout.imagePreviewSize(imagePixelSize: sizes[2], visibleFrame: visible)
        let expectedTallFrame = PreviewLayout.centeredFrame(size: tallSize, visibleFrame: visible)
        XCTAssertEqual(controller.previewWindow.frame.minX, expectedTallFrame.minX, accuracy: 1)
        XCTAssertEqual(controller.previewWindow.frame.minY, expectedTallFrame.minY, accuracy: 1)
        controller.showPreview(for: samples[0])
        controller.hide()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        XCTAssertFalse(controller.previewWindow.isVisible, "A queued correction cannot reopen a dismissed preview")
    }

    func testPreviewFrameFitsDisplaysWithDifferentOriginsAndVisibleAreas() {
        for visible in [NSRect(x: -1920, y: 30, width: 1920, height: 1050),
                        NSRect(x: 1512, y: -900, width: 1280, height: 860),
                        NSRect(x: 0, y: 80, width: 400, height: 300)] {
            for size in [CGSize(width: 3000, height: 120), CGSize(width: 120, height: 3000), CGSize(width: 800, height: 800)] {
                let fitted = PreviewLayout.imagePreviewSize(imagePixelSize: size, visibleFrame: visible)
                let frame = PreviewLayout.centeredFrame(size: fitted, visibleFrame: visible)
                XCTAssertEqual(frame.midX, visible.midX, accuracy: 0.001)
                XCTAssertEqual(frame.midY, visible.midY, accuracy: 0.001)
                XCTAssertTrue(visible.contains(frame))
                XCTAssertEqual(PreviewLayout.boundedFrame(frame, visibleFrame: visible), frame)
            }
            XCTAssertTrue(visible.contains(PreviewLayout.centeredFrame(size: PreviewLayout.standardPreviewSize(visibleFrame: visible), visibleFrame: visible)))
        }
    }

    func testScreenshotRoutingDismissesBeforeForwardingNativeEventsUnchanged() throws {
        let driver = StubScreenshotEventTap()
        var visible = true
        var dismissed = 0
        var actions: [ShortcutAction] = []
        let interceptor = ScreenshotShortcutInterceptor(driver: driver, hasEventAccess: { true }, panelsVisible: { visible },
            dismissPanels: { dismissed += 1; visible = false }, statusChanged: { _ in }, handler: { actions.append($0) })
        XCTAssertEqual(interceptor.register(configuration: ShortcutConfiguration()), [.fullScreenScreenshot])
        for key in [kVK_ANSI_3, kVK_ANSI_4] {
            for flags: CGEventFlags in [[.maskCommand, .maskShift], [.maskCommand, .maskShift, .maskControl]] {
                let event = try screenshotEvent(key: key, flags: flags)
                let originalData = event.data
                visible = true
                let consumed = driver.callback?(.keyDown, event)
                XCTAssertFalse(visible, "Every native screenshot variant must dismiss synchronously")
                XCTAssertEqual(consumed, key == kVK_ANSI_3 && !flags.contains(.maskControl))
                XCTAssertEqual(event.data as Data?, originalData as Data?, "Forward the original event without modification")
            }
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        XCTAssertEqual(dismissed, 4)
        XCTAssertEqual(actions, [.fullScreenScreenshot])
        visible = true
        XCTAssertFalse(driver.callback?(.keyDown, try screenshotEvent(key: kVK_ANSI_4, flags: [.maskCommand])) ?? true)
        XCTAssertTrue(visible, "Unrelated shortcuts must not hide clipboard UI")
    }

    func testScreenshotTapFailurePermissionRecoveryAndTimeoutRecovery() throws {
        let driver = StubScreenshotEventTap()
        var granted = false
        var reports: [String?] = []
        let interceptor = ScreenshotShortcutInterceptor(driver: driver, hasEventAccess: { granted }, panelsVisible: { false },
            dismissPanels: {}, statusChanged: { reports.append($0) }, handler: { _ in })
        let config = ShortcutConfiguration()
        XCTAssertTrue(interceptor.register(configuration: config).isEmpty)
        XCTAssertEqual(driver.starts, 0, "No new permission prompt or tap attempt before access")
        XCTAssertNotNil(interceptor.failureMessage)
        granted = true
        driver.startSucceeds = false
        interceptor.recover(configuration: config)
        XCTAssertEqual(driver.starts, 1)
        XCTAssertNotNil(interceptor.failureMessage, "Installation failure must be reported")
        driver.startSucceeds = true
        interceptor.recover(configuration: config)
        XCTAssertTrue(driver.isEnabled)
        XCTAssertNil(interceptor.failureMessage)
        let starts = driver.starts
        interceptor.recover(configuration: config)
        XCTAssertEqual(driver.starts, starts, "A running tap must not be reinstalled")
        let event = try screenshotEvent(key: kVK_ANSI_3, flags: [])
        for reason in [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput] {
            driver.isEnabled = false
            XCTAssertFalse(driver.callback?(reason, event) ?? true)
            XCTAssertTrue(driver.isEnabled)
        }
        driver.enableSucceeds = false
        driver.isEnabled = false
        _ = driver.callback?(.tapDisabledByTimeout, event)
        XCTAssertNotNil(interceptor.failureMessage)
        granted = false
        interceptor.recover(configuration: config)
        XCTAssertFalse(driver.isEnabled)
        XCTAssertNil(driver.callback)
        XCTAssertFalse(reports.isEmpty)
    }

    func testNativeScreenshotDismissesHistoryRecentPanelAndSharedPreview() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("Screenshot routing fixture"))
        let permission = DeviceControlAuthorization(trustCheck: { _ in true }, eventPostingPreflight: { true }, keyboardCapturePreflight: { false }, supportsFinderCut: false)
        let preview = ClipboardPreviewController(historyStore: store)
        let coordinator = PasteCoordinator(historyStore: store, permissionManager: permission)
        let history = ClipboardPanelController(historyStore: store, pasteCoordinator: coordinator, previewController: preview)
        let menu = ClipboardPanelController(historyStore: store, pasteCoordinator: coordinator, presentation: .menuBar, previewController: preview)
        defer { history.hide(); menu.hide() }
        let driver = StubScreenshotEventTap()
        let interceptor = ScreenshotShortcutInterceptor(driver: driver, hasEventAccess: { true },
            panelsVisible: { history.window.isVisible || menu.window.isVisible || preview.isVisible },
            dismissPanels: { history.hide(); menu.hide() }, statusChanged: { _ in }, handler: { _ in })
        interceptor.register(configuration: ShortcutConfiguration())
        for owner in [history, menu] {
            owner.show()
            owner.showPreview(for: try XCTUnwrap(store.entries.first))
            XCTAssertTrue(preview.isVisible)
            XCTAssertFalse(driver.callback?(.keyDown, try screenshotEvent(key: kVK_ANSI_4, flags: [.maskCommand, .maskShift])) ?? true)
            XCTAssertFalse(history.window.isVisible)
            XCTAssertFalse(menu.window.isVisible)
            XCTAssertFalse(preview.isVisible)
        }
    }

    func testConfiguredScreenshotCaptureRetainsNativeClipboardFlagsAndBypassMarker() {
        let permission = DeviceControlAuthorization(trustCheck: { _ in true }, eventPostingPreflight: { true }, keyboardCapturePreflight: { false }, supportsFinderCut: false)
        var events: [CGEvent] = []
        let coordinator = ScreenshotCoordinator(permissionManager: permission, postEvent: { events.append($0) })
        for mode in [ScreenshotCoordinator.Mode.fullScreen, .area] {
            events.removeAll()
            coordinator.capture(mode)
            XCTAssertEqual(events.count, 2)
            XCTAssertEqual(events.map(\.type), [.keyDown, .keyUp])
            for event in events {
                XCTAssertEqual(event.flags, [.maskControl, .maskCommand, .maskShift])
                XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), Int64(mode.keyCode))
                XCTAssertEqual(event.getIntegerValueField(.eventSourceUserData), ScreenshotCoordinator.generatedEventMarker)
            }
        }
    }

    func testScreenshotInterceptionWorksWithoutReservedConfigurationAndAvoidsRecursiveCapture() throws {
        let driver = StubScreenshotEventTap()
        var dismissed = 0
        var actions: [ShortcutAction] = []
        let interceptor = ScreenshotShortcutInterceptor(driver: driver, hasEventAccess: { true }, panelsVisible: { true },
            dismissPanels: { dismissed += 1 }, statusChanged: { _ in }, handler: { actions.append($0) })
        var config = ShortcutConfiguration()
        config.fullScreenScreenshot = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(optionKey | shiftKey | cmdKey))
        XCTAssertTrue(interceptor.register(configuration: config).isEmpty)
        XCTAssertTrue(driver.isEnabled, "Native screenshots still need dismissal when both app shortcuts are customized")
        XCTAssertFalse(driver.callback?(.keyDown, try screenshotEvent(key: kVK_ANSI_3, flags: [.maskCommand, .maskShift])) ?? true)
        XCTAssertEqual(dismissed, 1)
        config.areaScreenshot = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(controlKey | cmdKey | shiftKey))
        XCTAssertEqual(interceptor.register(configuration: config), [.areaScreenshot])
        let generated = try screenshotEvent(key: kVK_ANSI_4, flags: [.maskControl, .maskCommand, .maskShift])
        generated.setIntegerValueField(.eventSourceUserData, value: ScreenshotCoordinator.generatedEventMarker)
        XCTAssertFalse(driver.callback?(.keyDown, generated) ?? true)
        let held = try screenshotEvent(key: kVK_ANSI_4, flags: [.maskControl, .maskCommand, .maskShift])
        held.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        XCTAssertTrue(driver.callback?(.keyDown, held) ?? false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        XCTAssertTrue(actions.isEmpty, "Generated and repeating events must not trigger additional captures")
        interceptor.unregister()
        XCTAssertNil(driver.callback)
    }

    private func screenshotEvent(key: Int, flags: CGEventFlags) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true))
        event.flags = flags
        return event // Never post native screenshot events during tests.
    }

    private final class StubScreenshotEventTap: ScreenshotEventTapDriver {
        var isEnabled = false
        var startSucceeds = true
        var enableSucceeds = true
        var starts = 0
        var callback: ((CGEventType, CGEvent) -> Bool)?
        func start(_ callback: @escaping (CGEventType, CGEvent) -> Bool) -> Bool {
            starts += 1
            self.callback = startSucceeds ? callback : nil
            isEnabled = startSucceeds
            return startSucceeds
        }
        func enable() { isEnabled = enableSucceeds }
        func stop() { isEnabled = false; callback = nil }
    }

    func testHistoryRestoresAfterStoreRecreation() {
        let firstStore = ClipboardHistoryStore(storageDirectory: directory)
        firstStore.add(.text("saved text"))
        let secondStore = ClipboardHistoryStore(storageDirectory: directory)

        XCTAssertEqual(secondStore.entries.first?.text, "saved text")
    }

    func testCutTextKeepsItsNativePasteboardSnapshotAfterRelaunch() {
        let snapshot = PasteboardSnapshot(
            items: [[PasteboardRepresentation(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("cut text".utf8))]],
            fileURLs: []
        )
        let firstStore = ClipboardHistoryStore(storageDirectory: directory)
        firstStore.add(.pasteboard(snapshot, .cut))

        let entry = try! XCTUnwrap(firstStore.entries.first)
        XCTAssertEqual(entry.kind, .text)
        XCTAssertEqual(entry.text, "cut text")
        XCTAssertEqual(entry.effectiveOperation, .cut)
        XCTAssertEqual(firstStore.snapshot(for: entry), snapshot)

        let secondStore = ClipboardHistoryStore(storageDirectory: directory)
        let restoredEntry = try! XCTUnwrap(secondStore.entries.first)
        XCTAssertEqual(restoredEntry.effectiveOperation, .cut)
        XCTAssertEqual(secondStore.snapshot(for: restoredEntry), snapshot)
    }

    func testCutFilesAreStoredWithTheirPasteboardPayload() {
        let snapshot = PasteboardSnapshot(
            items: [[PasteboardRepresentation(type: "public.file-url", data: Data("file:///tmp/example".utf8))]],
            fileURLs: ["/tmp/example", "/tmp/folder"]
        )
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.pasteboard(snapshot, .cut, requiresFinderMove: true))

        let entry = try! XCTUnwrap(store.entries.first)
        XCTAssertEqual(entry.kind, .files)
        XCTAssertEqual(entry.fileURLs, ["/tmp/example", "/tmp/folder"])
        XCTAssertEqual(entry.effectiveOperation, .cut)
        XCTAssertEqual(entry.requiresFinderMove, true)
        XCTAssertEqual(store.snapshot(for: entry), snapshot)
    }

    func testCutTrackingDefaultsToEnabledAndPersists() {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = CutTrackingSettings(defaults: defaults)
        XCTAssertTrue(settings.isEnabled)
        settings.isEnabled = false
        XCTAssertFalse(CutTrackingSettings(defaults: defaults).isEnabled)
    }

    func testCutTrackingToggleImmediatelyStopsAndRestartsListener() throws {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = CutTrackingSettings(defaults: defaults)
        let permission = DeviceControlAuthorization(
            trustCheck: { _ in true },
            eventPostingPreflight: { true },
            keyboardCapturePreflight: { false },
            supportsFinderCut: true
        )
        let listener = StubCutTrackingListener()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let monitor = PasteboardMonitor(
            historyStore: ClipboardHistoryStore(storageDirectory: directory),
            pasteboard: pasteboard,
            cutTrackingSettings: settings,
            permissionManager: permission,
            cutTrackingMonitor: listener
        )
        defer { monitor.stop() }

        monitor.start()
        XCTAssertTrue(listener.isRunning)
        for _ in 0..<2 {
            settings.isEnabled = false
            XCTAssertFalse(listener.isRunning)
            settings.isEnabled = true
            XCTAssertTrue(listener.isRunning)
        }

        monitor.stop()
        settings.isEnabled = false
        settings.isEnabled = true
        XCTAssertFalse(listener.isRunning, "Changing settings must not restart a stopped pasteboard monitor")
    }

    func testCutTrackingListenerStopsOnPermissionRevocationAndRecovers() throws {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var trusted = true
        let permission = DeviceControlAuthorization(
            trustCheck: { _ in trusted },
            eventPostingPreflight: { true },
            keyboardCapturePreflight: { false },
            supportsFinderCut: true
        )
        let listener = StubCutTrackingListener()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let monitor = PasteboardMonitor(
            historyStore: ClipboardHistoryStore(storageDirectory: directory),
            pasteboard: pasteboard,
            cutTrackingSettings: CutTrackingSettings(defaults: defaults),
            permissionManager: permission,
            cutTrackingMonitor: listener
        )
        defer { monitor.stop() }

        monitor.start()
        XCTAssertTrue(listener.isRunning)
        trusted = false
        permission.refresh()
        XCTAssertFalse(listener.isRunning)
        trusted = true
        permission.refresh()
        XCTAssertTrue(listener.isRunning)
    }

    func testGeneralHotkeyHandlerPassesFinderCutAndPasteToTheirHandler() throws {
        // Dispatch Carbon events only: no keyboard input or file moves occur.
        for identifier: UInt32 in [1, 2] {
            XCTAssertTrue(try sendHotkeyToFallback(signature: 0x46435848, identifier: identifier))
        }
        XCTAssertTrue(try sendHotkeyToFallback(
            signature: 0x46435848,
            identifier: ShortcutAction.clipboardHistory.rawValue
        ), "A different handler's signature must never be consumed, even if its numeric ID matches")
        XCTAssertTrue(try sendHotkeyToFallback(
            signature: clipboardHotkeySignature,
            identifier: UInt32.max
        ), "Unknown shortcut actions must remain available to other handlers")
    }

    func testSequenceNumberStartsAtOldestAndUpdatesWithHistory() {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("oldest"))
        let oldest = store.entries[0]
        store.add(.text("newest"))
        let newest = store.entries[0]

        XCTAssertEqual(store.sequenceNumber(for: oldest), 1)
        XCTAssertEqual(store.sequenceNumber(for: newest), 2)

        store.togglePin(oldest)
        XCTAssertEqual(store.sequenceNumber(for: oldest), 1)
        store.remove(oldest)
        XCTAssertEqual(store.sequenceNumber(for: newest), 1)
    }

    func testQuickPasteSlotsUseNewestHistoryOrderAndIgnorePinning() {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("oldest"))
        let oldest = try! XCTUnwrap(store.entries.first)
        store.togglePin(oldest)
        store.add(.text("middle"))
        store.add(.text("newest"))

        XCTAssertEqual(store.entryForQuickPaste(slot: 1)?.text, "newest")
        XCTAssertEqual(store.entryForQuickPaste(slot: 2)?.text, "middle")
        XCTAssertEqual(store.entryForQuickPaste(slot: 3)?.text, "oldest")
        XCTAssertNil(store.entryForQuickPaste(slot: 4))
        XCTAssertNil(store.entryForQuickPaste(slot: 0))
    }

    func testPermissionManagerRefreshesSharedPermissionState() {
        var trusted = false
        let manager = DeviceControlAuthorization(
            trustCheck: { _ in trusted },
            eventPostingPreflight: { trusted },
            eventPostingRequest: { trusted },
            keyboardCapturePreflight: { true },
            keyboardCaptureRequest: { true }
        )

        XCTAssertFalse(manager.isTrusted)
        trusted = true
        XCTAssertTrue(manager.refresh())
        XCTAssertTrue(manager.isTrusted)
    }

    func testFinderCutUsesDeviceControlAccessOnlyOnSupportedMacs() {
        let supported = DeviceControlAuthorization(
            trustCheck: { _ in true },
            eventPostingPreflight: { true },
            eventPostingRequest: { true },
            keyboardCapturePreflight: { true },
            keyboardCaptureRequest: { true },
            supportsFinderCut: true
        )
        let unsupported = DeviceControlAuthorization(
            trustCheck: { _ in true },
            eventPostingPreflight: { false },
            eventPostingRequest: { false },
            keyboardCapturePreflight: { false },
            keyboardCaptureRequest: { false },
            supportsFinderCut: false
        )
        supported.reportEventTapInstallation(true)

        XCTAssertEqual(supported.settingsName, "Device Control & Data Access")
        XCTAssertTrue(supported.canPerformFinderCut)
        XCTAssertEqual(unsupported.settingsName, "Accessibility")
        XCTAssertFalse(unsupported.canPerformFinderCut)
    }

    func testFinderCutAuthorizationRequestsAndReportsEventTapFailure() {
        var deviceControlGranted = false
        let manager = DeviceControlAuthorization(
            trustCheck: { prompt in
                if prompt { deviceControlGranted = true }
                return deviceControlGranted
            },
            eventPostingPreflight: { deviceControlGranted },
            eventPostingRequest: {
                deviceControlGranted = true
                return true
            },
            keyboardCapturePreflight: { deviceControlGranted },
            keyboardCaptureRequest: {
                deviceControlGranted = true
                return true
            },
            supportsFinderCut: true
        )

        XCTAssertEqual(manager.finderCutAvailability, .needsDeviceControlAccess)
        XCTAssertEqual(manager.requestFinderCutAccess(), .needsDeviceControlAccess)
        XCTAssertFalse(manager.canPerformFinderCut)

        manager.reportEventTapInstallation(false)
        XCTAssertEqual(manager.finderCutAvailability, .eventTapUnavailable)
        XCTAssertTrue(manager.isSetupComplete, "The independent event-post grant should keep paste setup complete")

        manager.reportEventTapInstallation(true)
        XCTAssertTrue(manager.isSetupComplete)
        XCTAssertTrue(manager.canPerformFinderCut)
    }

    func testRefreshDoesNotDiscardAnEventTapFailure() {
        let manager = DeviceControlAuthorization(
            trustCheck: { _ in true },
            eventPostingPreflight: { false },
            eventPostingRequest: { false },
            keyboardCapturePreflight: { false },
            keyboardCaptureRequest: { false },
            supportsFinderCut: true
        )

        manager.reportEventTapInstallation(false)
        _ = manager.refresh()

        XCTAssertEqual(manager.finderCutAvailability, .needsDeviceControlAccess)
        XCTAssertFalse(manager.isSetupComplete)
    }

    func testRunningEventTapDoesNotReplaceDeviceControlPermission() {
        let manager = DeviceControlAuthorization(
            trustCheck: { _ in false },
            eventPostingPreflight: { false },
            eventPostingRequest: { false },
            keyboardCapturePreflight: { false },
            keyboardCaptureRequest: { false },
            supportsFinderCut: true
        )

        manager.reportEventTapInstallation(true)

        XCTAssertFalse(manager.isSetupComplete)
        XCTAssertFalse(manager.canPostEvents)
        XCTAssertFalse(manager.canPerformFinderCut)
    }

    func testPasteSetupUsesEventPostingAccessIndependentlyOfAccessibilityAndKeyboardTap() {
        let accessDenied = DeviceControlAuthorization(
            trustCheck: { _ in true },
            eventPostingPreflight: { false },
            eventPostingRequest: { false },
            keyboardCapturePreflight: { true },
            keyboardCaptureRequest: { true },
            supportsFinderCut: true
        )
        XCTAssertFalse(accessDenied.isSetupComplete)
        XCTAssertFalse(accessDenied.canPostEvents)
        XCTAssertEqual(accessDenied.finderCutAvailability, .needsDeviceControlAccess)

        let accessGranted = DeviceControlAuthorization(
            trustCheck: { _ in false },
            eventPostingPreflight: { true },
            eventPostingRequest: { false },
            keyboardCapturePreflight: { false },
            keyboardCaptureRequest: { false },
            supportsFinderCut: true
        )
        XCTAssertTrue(accessGranted.isSetupComplete)
        XCTAssertTrue(accessGranted.canPostEvents)
        accessGranted.reportEventTapInstallation(false)
        XCTAssertEqual(accessGranted.finderCutAvailability, .needsDeviceControlAccess)
        XCTAssertTrue(accessGranted.isSetupComplete)
    }

    func testRequestEventPostingAccessRequestsAndRefreshesThePostingCapability() {
        var allowed = false
        var requests = 0
        let manager = DeviceControlAuthorization(
            trustCheck: { _ in false },
            eventPostingPreflight: { allowed },
            eventPostingRequest: {
                requests += 1
                allowed = true
                return true
            },
            keyboardCapturePreflight: { false },
            keyboardCaptureRequest: { false },
            supportsFinderCut: false
        )

        XCTAssertFalse(manager.canPostEvents)
        XCTAssertTrue(manager.requestEventPostingAccess())
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(manager.isSetupComplete)
    }

    func testPostingRequestGrantIsUsedWhenPreflightLagsAndRevocationIsRespected() {
        var trusted = true
        var granted = true
        var requests = 0
        let manager = DeviceControlAuthorization(
            trustCheck: { _ in trusted }, eventPostingPreflight: { false },
            eventPostingRequest: { requests += 1; return granted },
            keyboardCapturePreflight: { false }, supportsFinderCut: false)
        XCTAssertFalse(manager.canPostEvents, "Trust alone is not a post-event grant")
        XCTAssertTrue(manager.requestEventPostingAccess())
        manager.refresh()
        XCTAssertTrue(manager.canPostEvents)
        XCTAssertEqual(requests, 2, "Revalidate using the actual posting API")
        granted = false
        manager.refresh()
        XCTAssertFalse(manager.canPostEvents)
        trusted = false
        manager.refresh()
        XCTAssertFalse(manager.canPostEvents)
    }

    func testSetupRecoveryRequestsOnceForEachTrustGrantAndClosesAfterAccess() {
        var trusted = false
        var granted = false
        var requests = 0
        let manager = DeviceControlAuthorization(
            trustCheck: { _ in trusted }, eventPostingPreflight: { granted },
            eventPostingRequest: { requests += 1; return granted },
            keyboardCapturePreflight: { false }, supportsFinderCut: false)
        manager.recoverEventPostingAccessAfterSettings()
        XCTAssertEqual(requests, 0)
        trusted = true
        manager.recoverEventPostingAccessAfterSettings()
        manager.recoverEventPostingAccessAfterSettings()
        XCTAssertEqual(requests, 1, "A denied OS request must not be repeated on every timer tick")
        trusted = false
        manager.refresh()
        trusted = true
        manager.recoverEventPostingAccessAfterSettings()
        XCTAssertEqual(requests, 2)

        var completions = 0
        let setup = PermissionSetupWindowController(permissionManager: manager, activateApplication: {}, onSetupComplete: {
            XCTAssertTrue(manager.isSetupComplete, "Completion must run after published state is assigned")
            completions += 1
        })
        setup.showIfNeeded()
        defer {
            setup.close()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        }
        XCTAssertTrue(setup.window?.isVisible == true)
        granted = true
        setup.refreshAfterReturningFromSettings()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        XCTAssertFalse(setup.window?.isVisible == true)
        XCTAssertEqual(completions, 1)
        setup.refreshAfterReturningFromSettings()
        XCTAssertEqual(completions, 1)
        granted = false
        setup.showIfNeeded()
        XCTAssertTrue(setup.window?.isVisible == true, "A later revocation must reopen setup")
    }

    func testExplicitPostingGrantDoesNotRequireAccessibilityOrDuplicateTheOSRequest() {
        var requests = 0
        let manager = DeviceControlAuthorization(
            trustCheck: { _ in false }, eventPostingPreflight: { false },
            eventPostingRequest: { requests += 1; return true },
            keyboardCapturePreflight: { false }, supportsFinderCut: false)
        XCTAssertTrue(manager.requestEventPostingAccess())
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(manager.requestEventPostingAccess())
        XCTAssertEqual(requests, 2, "Each click must issue exactly one OS request")
        manager.refresh()
        XCTAssertTrue(manager.canPostEvents, "A fresh posting grant is independent of AX trust")
        XCTAssertEqual(requests, 3)
    }

    func testFinderCutSessionMovesOnlyTheCurrentClipboardPayload() {
        var session = FinderCutSession()

        session.arm(pasteboardChangeCount: 41)
        XCTAssertTrue(session.isArmed)
        XCTAssertFalse(session.consumePasteIfCurrent(pasteboardChangeCount: 42))
        XCTAssertFalse(session.isArmed)

        session.arm(pasteboardChangeCount: 43)
        XCTAssertTrue(session.consumePasteIfCurrent(pasteboardChangeCount: 43))
        XCTAssertFalse(session.isArmed)
    }

    func testFinderCutReadyHUDAppearsOnlyForCapturedFinderMoves() {
        XCTAssertTrue(FinderCutFeedback.shouldShowReadyHUD(requiresFinderMove: true))
        XCTAssertFalse(FinderCutFeedback.shouldShowReadyHUD(requiresFinderMove: false))
    }

    func testFinderCutTransactionAcceptsOnlyAChangedPayloadBeforeExpiry() {
        let active = FinderCutTransaction(
            originalPasteboardChangeCount: 10,
            expiresAt: .now.addingTimeInterval(1)
        )
        XCTAssertFalse(active.accepts(pasteboardChangeCount: 10))
        XCTAssertTrue(active.accepts(pasteboardChangeCount: 11))

        let expired = FinderCutTransaction(
            originalPasteboardChangeCount: 10,
            expiresAt: .now.addingTimeInterval(-1)
        )
        XCTAssertTrue(expired.hasExpired)
        XCTAssertFalse(expired.accepts(pasteboardChangeCount: 11))
    }

    func testAdaptiveImagePreviewMatchesImageAspectRatioAndScreenBounds() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1_200, height: 800)

        assertAdaptivePreview(imageSize: CGSize(width: 1_600, height: 900), visibleFrame: visibleFrame)
        assertAdaptivePreview(imageSize: CGSize(width: 900, height: 1_600), visibleFrame: visibleFrame)
        assertAdaptivePreview(imageSize: CGSize(width: 600, height: 600), visibleFrame: visibleFrame)
        assertAdaptivePreview(imageSize: CGSize(width: 16, height: 16), visibleFrame: visibleFrame)
    }

    func testNativeCloseButtonHidesBothPanelsAndHistoryCanReopen() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("A saved clipboard item"))
        let controller = makePanelController(store: store)
        defer { controller.hide() }
        controller.show()
        controller.window.contentView?.layoutSubtreeIfNeeded()
        let closeButton = try XCTUnwrap(controller.nativeCloseButton)
        XCTAssertTrue(closeButton === controller.window.standardWindowButton(.closeButton))
        XCTAssertTrue(controller.window.styleMask.contains(.closable))
        XCTAssertTrue(controller.window.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(closeButton.window === controller.window)
        XCTAssertFalse(closeButton.isHidden)
        XCTAssertTrue(controller.window.standardWindowButton(.miniaturizeButton)?.isHidden ?? true)
        XCTAssertTrue(controller.window.standardWindowButton(.zoomButton)?.isHidden ?? true)
        XCTAssertEqual(controller.window.contentView?.bounds.size, CGSize(width: 440, height: 560))
        XCTAssertEqual(controller.window.frame.size, CGSize(width: 440, height: 560))
        if let content = controller.window.contentView {
            XCTAssertFalse(closeButton.isDescendant(of: content), "AppKit must retain ownership and hover tracking")
            let closeRect = content.convert(closeButton.bounds, from: closeButton)
            XCTAssertGreaterThanOrEqual(closeRect.minX, 12, "The native close button must be inset from the panel edge")
            XCTAssertEqual(closeRect.midY, content.isFlipped ? 26 : content.bounds.maxY - 26, accuracy: 2)
            let clearAllPoint = NSPoint(x: 380, y: content.bounds.maxY - 26)
            let hit = content.superview?.hitTest(clearAllPoint)
            XCTAssertTrue(hit?.isDescendant(of: content) == true, "The titlebar must not intercept Clear All")
        }

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            controller.window.appearance = NSAppearance(named: appearance)
            if let frameView = controller.window.contentView?.superview {
                frameView.layoutSubtreeIfNeeded()
                frameView.displayIfNeeded()
                let bitmap = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
                frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
                let image = NSImage(size: frameView.bounds.size)
                image.addRepresentation(bitmap)
                let attachment = XCTAttachment(image: image)
                attachment.name = "Native close button \(appearance.rawValue)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }

        controller.showPreview(for: try XCTUnwrap(store.entries.first))
        XCTAssertTrue(controller.isPreviewVisible)
        closeButton.performClick(nil)
        XCTAssertFalse(controller.window.isVisible)
        XCTAssertFalse(controller.isPreviewVisible)
        XCTAssertNil(controller.hoveredEntryID)
        controller.show()
        XCTAssertTrue(controller.window.isVisible)
    }

    func testPreviewUsesWindowOwnedCloseButtonAndPreservesAdaptiveDimensions() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("Copy anything. Find it here."))
        let image = NSImage(size: NSSize(width: 640, height: 360))
        image.lockFocus()
        NSGradient(starting: .systemIndigo, ending: .systemTeal)?.draw(
            in: NSRect(x: 0, y: 0, width: 640, height: 360), angle: 25)
        ("Clipboard History" as NSString).draw(at: NSPoint(x: 44, y: 180), withAttributes: [
            .font: NSFont.systemFont(ofSize: 42, weight: .semibold), .foregroundColor: NSColor.white
        ])
        ("Image preview sample" as NSString).draw(at: NSPoint(x: 46, y: 142), withAttributes: [
            .font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.white.withAlphaComponent(0.8)
        ])
        image.unlockFocus()
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        store.add(.image(try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))))
        let controller = makePanelController(store: store)
        defer { controller.hide() }
        controller.show()
        let entry = try XCTUnwrap(store.entries.first)
        let pasteboardChangeCount = NSPasteboard.general.changeCount
        let savedEntries = store.entries

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            controller.window.appearance = NSAppearance(named: appearance)
            try attachPanelImage(controller.window, name: "History final \(appearance.rawValue)")
            controller.showPreview(for: entry)
            let preview = controller.previewWindow
            preview.appearance = NSAppearance(named: appearance)
            preview.contentView?.superview?.layoutSubtreeIfNeeded()
            XCTAssertTrue(preview.styleMask.contains(.titled))
            XCTAssertTrue(preview.styleMask.contains(.closable))
            XCTAssertTrue(preview.styleMask.contains(.nonactivatingPanel))
            XCTAssertFalse(preview.canBecomeKey)
            XCTAssertTrue(controller.window.isKeyWindow)
            let close = try XCTUnwrap(preview.standardWindowButton(.closeButton))
            let content = try XCTUnwrap(preview.contentView)
            XCTAssertFalse(close.isHidden)
            XCTAssertFalse(close.isDescendant(of: content))
            XCTAssertTrue(preview.standardWindowButton(.miniaturizeButton)?.isHidden ?? true)
            XCTAssertTrue(preview.standardWindowButton(.zoomButton)?.isHidden ?? true)
            let closeRect = content.convert(close.bounds, from: close)
            XCTAssertEqual(closeRect.midY, content.isFlipped ? 26 : content.bounds.maxY - 26, accuracy: 2)
            if let screen = controller.window.screen ?? NSScreen.main {
                let expected = PreviewLayout.imagePreviewSize(imagePixelSize: bitmap.size, visibleFrame: screen.visibleFrame)
                XCTAssertEqual(preview.frame.width, expected.width, accuracy: 1)
                XCTAssertEqual(preview.frame.height, expected.height, accuracy: 1)
                XCTAssertEqual(content.bounds.size, preview.frame.size)
            }
            try attachPanelImage(preview, name: "Preview final \(appearance.rawValue)")
            close.performClick(nil)
            XCTAssertFalse(preview.isVisible)
            XCTAssertTrue(controller.window.isVisible)
        }
        XCTAssertEqual(NSPasteboard.general.changeCount, pasteboardChangeCount)
        XCTAssertEqual(store.entries, savedEntries)
    }

    private func attachPanelImage(_ window: NSWindow, name: String) throws {
        let frameView = try XCTUnwrap(window.contentView?.superview)
        frameView.layoutSubtreeIfNeeded()
        frameView.displayIfNeeded()
        let bitmap = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
        frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
        let image = NSImage(size: frameView.bounds.size)
        image.addRepresentation(bitmap)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSpacePreviewsEveryClipboardKindWithoutChangingClipboardOrHistory() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("Text preview"))
        let image = NSImage(size: NSSize(width: 120, height: 60), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        store.add(.image(try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))))
        store.add(.pasteboard(PasteboardSnapshot(
            items: [[PasteboardRepresentation(type: "public.file-url", data: Data("file:///tmp/example.pdf".utf8))]],
            fileURLs: ["/tmp/example.pdf"]
        ), .copy))
        store.add(.pasteboard(PasteboardSnapshot(
            items: [[PasteboardRepresentation(type: "com.example.custom", data: Data([1, 2, 3]))]],
            fileURLs: []
        ), .copy))
        XCTAssertEqual(Set(store.entries.map(\.kind)), Set([.text, .image, .files, .generic]))
        let controller = makePanelController(store: store)
        defer { controller.hide() }
        controller.show()
        let target = try addPreviewTestTarget(to: controller)
        defer { target.removeFromSuperview() }
        let point = controller.window.convertPoint(toScreen: target.convert(NSPoint(x: 8, y: 8), to: nil))
        let initialHistory = store.entries
        let pasteboardCount = NSPasteboard.general.changeCount
        for entry in store.entries {
            controller.registerPreviewTarget(target, entryID: entry.id)
            let space = try previewKeyEvent(window: controller.window, keyCode: UInt16(kVK_Space))
            XCTAssertTrue(controller.handlePreviewKeyEvent(space, mouseLocation: point))
            XCTAssertTrue(controller.isPreviewVisible, "Expected preview for \(entry.kind)")
            controller.setHoveredEntry(entry.id, isHovered: false)
            XCTAssertTrue(controller.handlePreviewKeyEvent(space, mouseLocation: .zero))
            XCTAssertFalse(controller.isPreviewVisible, "Space must dismiss even after the pointer leaves the card")
        }
        XCTAssertEqual(store.entries, initialHistory)
        XCTAssertEqual(NSPasteboard.general.changeCount, pasteboardCount)
    }

    func testPreviewKeysHandleEmptyHoverRepeatsEscapeAndHiddenPanel() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        let controller = makePanelController(store: store)
        defer { controller.hide() }
        controller.show()
        let space = try previewKeyEvent(window: controller.window, keyCode: UInt16(kVK_Space))
        let escape = try previewKeyEvent(window: controller.window, keyCode: UInt16(kVK_Escape))
        XCTAssertTrue(controller.handlePreviewKeyEvent(space, mouseLocation: .zero))
        XCTAssertFalse(controller.isPreviewVisible)
        store.add(.text("Preview target"))
        let entry = try XCTUnwrap(store.entries.first)
        let target = try addPreviewTestTarget(to: controller)
        defer { target.removeFromSuperview() }
        controller.registerPreviewTarget(target, entryID: entry.id)
        let point = controller.window.convertPoint(toScreen: target.convert(NSPoint(x: 8, y: 8), to: nil))
        let repeatSpace = try previewKeyEvent(window: controller.window, keyCode: UInt16(kVK_Space), isRepeat: true)
        XCTAssertTrue(controller.handlePreviewKeyEvent(repeatSpace, mouseLocation: point))
        XCTAssertFalse(controller.isPreviewVisible)
        let commandSpace = try previewKeyEvent(window: controller.window, keyCode: UInt16(kVK_Space), modifiers: .command)
        XCTAssertFalse(controller.handlePreviewKeyEvent(commandSpace, mouseLocation: point))
        XCTAssertFalse(controller.isPreviewVisible)
        XCTAssertTrue(controller.handlePreviewKeyEvent(space, mouseLocation: point))
        XCTAssertTrue(controller.isPreviewVisible)
        XCTAssertTrue(controller.handlePreviewKeyEvent(repeatSpace, mouseLocation: point))
        XCTAssertTrue(controller.isPreviewVisible)
        XCTAssertTrue(controller.handlePreviewKeyEvent(escape))
        XCTAssertFalse(controller.isPreviewVisible)
        XCTAssertTrue(controller.window.isVisible)

        store.remove(entry)
        XCTAssertNil(controller.previewEntry(at: point), "Removed entries must not remain preview targets")
        XCTAssertTrue(controller.handlePreviewKeyEvent(escape))
        XCTAssertFalse(controller.window.isVisible)
        XCTAssertFalse(controller.handlePreviewKeyEvent(space, mouseLocation: point))
    }

    func testPreviewHitTestingUsesCurrentCardPositionAndClearsRemovedTargets() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("Moved card"))
        let entry = try XCTUnwrap(store.entries.first)
        let controller = makePanelController(store: store)
        defer { controller.hide() }
        controller.show()
        let target = try addPreviewTestTarget(to: controller)
        defer { target.removeFromSuperview() }
        controller.registerPreviewTarget(target, entryID: entry.id)
        let point = controller.window.convertPoint(toScreen: target.convert(NSPoint(x: 8, y: 8), to: nil))
        XCTAssertEqual(controller.previewEntry(at: point)?.id, entry.id)
        let oldOrigin = target.frame.origin
        target.setFrameOrigin(NSPoint(x: oldOrigin.x + 250, y: oldOrigin.y))
        let localPoint = target.convert(controller.window.convertPoint(fromScreen: point), from: nil)
        XCTAssertFalse(target.bounds.contains(localPoint), "The pointer must lie outside the moved card")
        XCTAssertNil(controller.previewEntry(at: point), "Moving a card must invalidate its old hover position")
        controller.setHoveredEntry(entry.id, isHovered: true)
        controller.unregisterPreviewTarget(target)
        XCTAssertNil(controller.hoveredEntryID)
    }

    func testDefaultScreenshotShortcutsUseCommandShift3AndOptionShiftS() {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShortcutStore(defaults: defaults)

        XCTAssertEqual(store.shortcut(for: .fullScreenScreenshot), .commandShift3)
        XCTAssertEqual(store.shortcut(for: .areaScreenshot), .optionShiftS)
    }

    func testQuickPasteDefaultsToEnabledWithFixedCommandAndOptionNumberShortcuts() {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShortcutStore(defaults: defaults)

        XCTAssertTrue(store.isQuickPasteEnabled)
        XCTAssertTrue(store.isOptionQuickPasteEnabled)
        XCTAssertEqual(store.shortcut(for: .quickPaste1), .command1)
        XCTAssertEqual(store.shortcut(for: .quickPaste2), .command2)
        XCTAssertEqual(store.shortcut(for: .quickPaste3), .command3)
        XCTAssertEqual(store.shortcut(for: .quickPaste4), .command4)
        XCTAssertEqual(store.shortcut(for: .quickPaste5), .command5)
        XCTAssertEqual(store.shortcut(for: .optionQuickPaste1), .option1)
        XCTAssertEqual(store.shortcut(for: .optionQuickPaste2), .option2)
        XCTAssertEqual(store.shortcut(for: .optionQuickPaste3), .option3)
        XCTAssertEqual(store.shortcut(for: .optionQuickPaste4), .option4)
        XCTAssertEqual(store.shortcut(for: .optionQuickPaste5), .option5)
    }

    func testQuickPastePreferencePersistsAndLegacyShortcutsDefaultToEnabled() throws {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let legacy = LegacyShortcutConfiguration(
            clipboardHistory: .optionV,
            fullScreenScreenshot: .commandShift3,
            areaScreenshot: .optionShiftS
        )
        defaults.set(try JSONEncoder().encode(legacy), forKey: "shortcutConfiguration")
        let migratedStore = ShortcutStore(defaults: defaults)
        XCTAssertTrue(migratedStore.isQuickPasteEnabled)
        XCTAssertTrue(migratedStore.isOptionQuickPasteEnabled)

        let store = ShortcutStore(defaults: defaults)
        store.setQuickPasteEnabled(false)
        store.setOptionQuickPasteEnabled(false)
        let reloadedStore = ShortcutStore(defaults: defaults)
        XCTAssertFalse(reloadedStore.isQuickPasteEnabled)
        XCTAssertFalse(reloadedStore.isOptionQuickPasteEnabled)
    }

    func testDuplicateShortcutIsRejected() {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShortcutStore(defaults: defaults)

        XCTAssertFalse(store.update(.commandShift3, for: .areaScreenshot))
        XCTAssertEqual(store.shortcut(for: .areaScreenshot), .optionShiftS)
        XCTAssertEqual(store.conflictMessage, "Each action needs a different shortcut.")
    }

    func testDisabledQuickPasteShortcutCanBeReusedButReenableIsRejectedWithGuidance() {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShortcutStore(defaults: defaults)

        XCTAssertTrue(store.setQuickPasteEnabled(false))
        XCTAssertTrue(store.update(.command1, for: .clipboardHistory))
        XCTAssertFalse(store.setQuickPasteEnabled(true))
        XCTAssertFalse(store.isQuickPasteEnabled)
        XCTAssertTrue(store.conflictMessage?.contains("⌘1") == true)
        XCTAssertTrue(store.conflictMessage?.contains("Open Clipboard History") == true)

        XCTAssertTrue(store.setOptionQuickPasteEnabled(false))
        XCTAssertTrue(store.update(.option1, for: .areaScreenshot))
        XCTAssertFalse(store.setOptionQuickPasteEnabled(true))
        XCTAssertFalse(store.isOptionQuickPasteEnabled)
        XCTAssertTrue(store.conflictMessage?.contains("⌥1") == true)
    }

    func testLegacyClipboardShortcutMigratesToNewConfiguration() throws {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacyShortcut = KeyboardShortcut(keyCode: 0, modifiers: UInt32(cmdKey))
        defaults.set(try JSONEncoder().encode(legacyShortcut), forKey: "globalShortcut")

        let store = ShortcutStore(defaults: defaults)

        XCTAssertEqual(store.shortcut(for: .clipboardHistory), legacyShortcut)
        XCTAssertEqual(store.shortcut(for: .fullScreenScreenshot), .commandShift3)
    }

    func testResetShortcutsRestoresEveryDefault() {
        let suite = "ClipboardHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ShortcutStore(defaults: defaults)
        XCTAssertTrue(store.update(KeyboardShortcut(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(cmdKey | optionKey)), for: .clipboardHistory))
        XCTAssertTrue(store.update(KeyboardShortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(cmdKey | optionKey)), for: .fullScreenScreenshot))

        store.resetToDefaults()

        XCTAssertEqual(store.shortcut(for: .clipboardHistory), .optionV)
        XCTAssertEqual(store.shortcut(for: .fullScreenScreenshot), .commandShift3)
        XCTAssertEqual(store.shortcut(for: .areaScreenshot), .optionShiftS)
    }

    func testMenuRecentFiveUsesSavedOrderAndUpdatesLiveWithoutPinPromotion() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        let menu = makePanelController(store: store, presentation: .menuBar)
        menu.show()
        defer { menu.hide() }
        XCTAssertTrue(menu.recentEntries.isEmpty)
        let emptyHeight = menu.menuSize.height
        for index in 1...7 { store.add(.text("Item \(index)")) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
        XCTAssertEqual(menu.recentEntries.map(\.text), ["Item 7", "Item 6", "Item 5", "Item 4", "Item 3"])
        XCTAssertGreaterThan(menu.menuSize.height, emptyHeight)
        let oldest = try XCTUnwrap(store.entries.last)
        store.togglePin(oldest)
        XCTAssertEqual(menu.recentEntries, Array(store.entries.prefix(5)))
        XCTAssertFalse(menu.recentEntries.contains(where: { $0.id == oldest.id }))
        let previewEntry = try XCTUnwrap(menu.recentEntries.first)
        menu.setHoveredEntry(previewEntry.id, isHovered: true)
        menu.showPreview(for: previewEntry)
        store.remove(previewEntry)
        XCTAssertNil(menu.hoveredEntryID)
        XCTAssertFalse(menu.isPreviewVisible)
        XCTAssertEqual(menu.recentEntries.count, 5)
        store.clearAll()
        XCTAssertTrue(menu.recentEntries.isEmpty)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
        XCTAssertEqual(menu.menuSize.height, emptyHeight)
    }

    func testMenuPreviewSharesHistoryWindowAndDoesNotRecaptureDestination() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        try populateRecentMenu(store)
        let permission = DeviceControlAuthorization(trustCheck: { _ in true }, eventPostingPreflight: { true }, keyboardCapturePreflight: { false }, supportsFinderCut: false)
        var destinationCaptureCount = 0
        let paste = PasteCoordinator(historyStore: store, permissionManager: permission, destinationApplicationProvider: {
            destinationCaptureCount += 1
            return NSWorkspace.shared.frontmostApplication
        })
        let sharedPreview = ClipboardPreviewController(historyStore: store)
        let history = ClipboardPanelController(historyStore: store, pasteCoordinator: paste, previewController: sharedPreview)
        let menu = ClipboardPanelController(historyStore: store, pasteCoordinator: paste, presentation: .menuBar, previewController: sharedPreview)
        history.onWillShow = { [weak menu] in menu?.hide() }
        menu.onWillShow = { [weak history] in history?.hide() }
        defer { menu.hide(); history.hide() }
        menu.show()
        XCTAssertEqual(destinationCaptureCount, 1)
        let destination = paste.destinationProcessIdentifier
        let savedEntries = store.entries
        let clipboardCount = NSPasteboard.general.changeCount
        let target = try addPreviewTestTarget(to: menu)
        let point = menu.window.convertPoint(toScreen: target.convert(NSPoint(x: 5, y: 5), to: nil))
        let space = try previewKeyEvent(window: menu.window, keyCode: UInt16(kVK_Space))
        let escape = try previewKeyEvent(window: menu.window, keyCode: UInt16(kVK_Escape))
        let heldSpace = try previewKeyEvent(window: menu.window, keyCode: UInt16(kVK_Space), isRepeat: true)
        XCTAssertTrue(menu.handlePreviewKeyEvent(space, mouseLocation: .zero))
        XCTAssertFalse(menu.isPreviewVisible)
        for entry in menu.recentEntries {
            menu.registerPreviewTarget(target, entryID: entry.id)
            XCTAssertTrue(menu.handlePreviewKeyEvent(space, mouseLocation: point))
            XCTAssertTrue(sharedPreview.isVisible, "Expected preview for \(entry.kind)")
            XCTAssertEqual(sharedPreview.entryID, entry.id)
            XCTAssertTrue(menu.previewWindow === history.previewWindow)
            XCTAssertTrue(menu.handlePreviewKeyEvent(heldSpace, mouseLocation: point))
            XCTAssertTrue(sharedPreview.isVisible)
            history.hide()
            XCTAssertTrue(sharedPreview.isVisible, "Hiding another owner cannot close this preview")
            XCTAssertTrue(menu.handlePreviewKeyEvent(space, mouseLocation: .zero))
            XCTAssertFalse(sharedPreview.isVisible)
        }
        menu.showPreview(for: try XCTUnwrap(menu.recentEntries.first))
        menu.previewWindow.standardWindowButton(.closeButton)?.performClick(nil)
        XCTAssertFalse(sharedPreview.isVisible)
        XCTAssertTrue(menu.window.isVisible)
        menu.showPreview(for: try XCTUnwrap(menu.recentEntries.first))
        XCTAssertTrue(menu.handlePreviewKeyEvent(escape))
        XCTAssertTrue(menu.window.isVisible)
        XCTAssertFalse(sharedPreview.isVisible)
        XCTAssertEqual(destinationCaptureCount, 1)
        XCTAssertEqual(paste.destinationProcessIdentifier, destination)
        XCTAssertEqual(NSPasteboard.general.changeCount, clipboardCount)
        XCTAssertEqual(store.entries, savedEntries)
        XCTAssertTrue(menu.handlePreviewKeyEvent(escape))
        XCTAssertFalse(menu.window.isVisible)
        XCTAssertFalse(menu.handlePreviewKeyEvent(space, mouseLocation: point))
        menu.show()
        menu.showPreview(for: try XCTUnwrap(menu.recentEntries.first))
        history.show()
        XCTAssertFalse(menu.window.isVisible)
        XCTAssertFalse(sharedPreview.isVisible)
        XCTAssertTrue(history.window.isVisible)
    }

    func testMenuSelectionPreservesPayloadAndDismissesBeforeDispatch() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        try populateRecentMenu(store)
        let menu = makePanelController(store: store, presentation: .menuBar)
        defer { menu.hide() }
        var chosen: [ClipboardEntry] = []
        menu.onChooseRecentEntry = { entry in
            XCTAssertFalse(menu.window.isVisible)
            XCTAssertFalse(menu.isPreviewVisible)
            chosen.append(entry)
        }
        for entry in store.entries {
            menu.show()
            menu.showPreview(for: entry)
            menu.chooseRecentEntry(id: entry.id)
            XCTAssertEqual(chosen.last, entry)
        }
        XCTAssertEqual(chosen.count, 5)
        let cut = try XCTUnwrap(chosen.first(where: { $0.requiresFinderMove == true }))
        XCTAssertEqual(cut.effectiveOperation, .cut)
        XCTAssertNotNil(store.snapshot(for: cut))
        menu.chooseRecentEntry(id: UUID())
        XCTAssertEqual(chosen.count, 5)
        let previous = store.entries.last!
        store.add(.text("A new item"))
        menu.chooseRecentEntry(id: previous.id)
        XCTAssertEqual(chosen.count, 5, "A stale row outside the five recent entries must not paste")
    }

    func testMenuCommandsAndOutsideDismissal() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("Preview"))
        let menu = makePanelController(store: store, presentation: .menuBar)
        defer { menu.hide() }
        var actions: [ClipboardMenuAction] = []
        menu.onMenuAction = { action in
            XCTAssertFalse(menu.window.isVisible)
            actions.append(action)
        }
        for action in ClipboardMenuAction.allCases {
            menu.show()
            menu.performMenuAction(action)
            XCTAssertEqual(actions.last, action)
        }
        for (key, action) in [(UInt16(kVK_ANSI_Comma), ClipboardMenuAction.settings), (UInt16(kVK_ANSI_Q), .quit)] {
            menu.show()
            let event = try previewKeyEvent(window: menu.window, keyCode: key, modifiers: .command)
            XCTAssertTrue(menu.handlePreviewKeyEvent(event))
            XCTAssertEqual(actions.last, action)
        }
        menu.show()
        let inside = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
                                                     windowNumber: menu.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        XCTAssertFalse(menu.handleOutsideClick(inside))
        XCTAssertTrue(menu.window.isVisible)
        menu.showPreview(for: store.entries[0])
        let inPreview = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 40, y: 40), modifierFlags: [], timestamp: 0,
                                                       windowNumber: menu.previewWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        XCTAssertFalse(menu.handleOutsideClick(inPreview))
        let outside = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: [], timestamp: 0,
                                                     windowNumber: menu.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        XCTAssertTrue(menu.handleOutsideClick(outside))
        XCTAssertFalse(menu.window.isVisible)
        XCTAssertFalse(menu.isPreviewVisible)
        menu.toggle()
        XCTAssertTrue(menu.window.isVisible)
        menu.toggle()
        XCTAssertFalse(menu.window.isVisible)
    }

    func testMenuLayoutFitsScreensAndRendersMixedRecentEntries() throws {
        for visible in [NSRect(x: 0, y: 25, width: 1440, height: 850), NSRect(x: -1280, y: 400, width: 1280, height: 720),
                        NSRect(x: 0, y: 0, width: 280, height: 320)] {
            for count in [0, 2, 5, 20] {
                let size = RecentItemsLayout.size(entryCount: count, visibleFrame: visible)
                for x in [visible.minX, visible.maxX] {
                    let frame = RecentItemsLayout.frame(size: size, anchor: NSRect(x: x, y: visible.maxY, width: 24, height: 24), visibleFrame: visible)
                    XCTAssertTrue(visible.contains(frame))
                }
            }
        }
        let store = ClipboardHistoryStore(storageDirectory: directory)
        try populateRecentMenu(store)
        let menu = makePanelController(store: store, presentation: .menuBar)
        menu.show()
        defer { menu.hide() }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            menu.window.appearance = NSAppearance(named: appearance)
            try attachPanelImage(menu.window, name: "Recent 5 final \(appearance.rawValue)")
            XCTAssertEqual(menu.window.contentView?.bounds.size, menu.menuSize)
            let content = try XCTUnwrap(menu.window.contentView)
            func checkThumbnails(in view: NSView) {
                if let imageView = view as? NSImageView {
                    let rect = content.convert(imageView.bounds, from: imageView)
                    XCTAssertTrue(abs(rect.width - 60) < 1 || abs(rect.width - 16) < 1)
                    XCTAssertGreaterThanOrEqual(rect.minX, 8)
                }
                view.subviews.forEach { checkThumbnails(in: $0) }
            }
            checkThumbnails(in: content)
            var rowTop: CGFloat = 24
            for entry in menu.recentEntries {
                let rowHeight = RecentItemsLayout.rowHeight(for: entry)
                let topOffset = rowTop + rowHeight / 2
                let local = NSPoint(x: 180, y: content.isFlipped ? topOffset : content.bounds.height - topOffset)
                let point = menu.window.convertPoint(toScreen: content.convert(local, to: nil))
                XCTAssertEqual(menu.previewEntry(at: point)?.id, entry.id, "Every real menu row must be a hover-preview target")
                rowTop += rowHeight + 2
            }
        }
        XCTAssertEqual(Set(menu.recentEntries.map(\.kind)), [.text, .image, .files, .generic])
    }

    func testMenuPreviewLetsTheSameClickReachItsRow() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("Click to paste"))
        let permission = DeviceControlAuthorization(trustCheck: { _ in true }, eventPostingPreflight: { true }, keyboardCapturePreflight: { false }, supportsFinderCut: false)
        let preview = ClipboardPreviewController(historyStore: store)
        let menu = ClipboardPanelController(historyStore: store,
                                            pasteCoordinator: PasteCoordinator(historyStore: store, permissionManager: permission),
                                            presentation: .menuBar, previewController: preview)
        menu.show()
        defer { menu.hide() }
        let entry = try XCTUnwrap(store.entries.first)
        menu.showPreview(for: entry)
        // Use a controlled point outside the centered preview but inside its
        // owner menu; no system mouse or keyboard events are posted.
        menu.window.setFrameOrigin(NSPoint(x: preview.window.frame.minX - 400, y: preview.window.frame.minY))
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
                                                   windowNumber: menu.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        XCTAssertNotNil(preview.handleClick(click))
        XCTAssertFalse(preview.isVisible)
        XCTAssertTrue(menu.window.isVisible)
        var chosen = false
        menu.onChooseRecentEntry = { _ in chosen = true }
        menu.chooseRecentEntry(id: entry.id)
        XCTAssertTrue(chosen)
        XCTAssertFalse(menu.window.isVisible)
    }

    private func populateRecentMenu(_ store: ClipboardHistoryStore) throws {
        let generic = PasteboardSnapshot(items: [[PasteboardRepresentation(type: "com.example.clipboard", data: Data([1, 2]))]], fileURLs: [])
        store.add(.pasteboard(generic, .copy))
        let file = PasteboardSnapshot(items: [[PasteboardRepresentation(type: NSPasteboard.PasteboardType.fileURL.rawValue,
                                                                       data: Data("file:///Applications/Clipboard%20History.app".utf8))]],
                                      fileURLs: ["/Applications/Clipboard History.app"])
        store.add(.pasteboard(file, .copy))
        store.add(.pasteboard(file, .cut, requiresFinderMove: true))
        store.add(.text("A note copied a moment ago"))
        let image = NSImage(size: NSSize(width: 320, height: 180))
        image.lockFocus()
        NSGradient(starting: .systemIndigo, ending: .systemTeal)?.draw(in: NSRect(x: 0, y: 0, width: 320, height: 180), angle: 25)
        ("Screenshot" as NSString).draw(at: NSPoint(x: 30, y: 80), withAttributes: [
            .font: NSFont.systemFont(ofSize: 28, weight: .semibold), .foregroundColor: NSColor.white
        ])
        image.unlockFocus()
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
        store.add(.image(try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))))
    }

    func testHistoryCardsKeepTheirMeasuredHeightAfterLiveChanges() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        for (index, size) in [NSSize(width: 120, height: 60), NSSize(width: 60, height: 120), NSSize(width: 80, height: 80)].enumerated() {
            let image = NSImage(size: size, flipped: false) { bounds in
                [NSColor.systemBlue, .systemTeal, .systemIndigo][index].setFill()
                bounds.fill()
                return true
            }
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            store.add(.image(try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))))
        }
        store.add(.text(String(repeating: "A longer clipboard note that wraps across several lines. ", count: 8)))
        let controller = makePanelController(store: store)
        controller.show()
        defer { controller.hide() }
        let initialBands = assertHistoryCards(controller, expected: store.entries)
        XCTAssertGreaterThan(initialBands[store.entries[0].id]?.height ?? 0, 72, "Wrapped text must be measured at the card's actual width")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            controller.window.appearance = NSAppearance(named: appearance)
            try attachPanelImage(controller.window, name: "Fixed history cards \(appearance.rawValue)")
        }
        store.remove(store.entries[1])
        _ = assertHistoryCards(controller, expected: store.entries)
        store.togglePin(try XCTUnwrap(store.entries.last))
        _ = assertHistoryCards(controller, expected: store.entries)
        controller.hide()
        controller.show()
        let reopened = assertHistoryCards(controller, expected: store.entries)
        let entry = try XCTUnwrap(store.entries.first)
        let band = try XCTUnwrap(reopened[entry.id])
        let screenPoint = controller.window.convertPoint(toScreen: NSPoint(x: 180, y: band.midY))
        let space = try previewKeyEvent(window: controller.window, keyCode: UInt16(kVK_Space))
        XCTAssertTrue(controller.handlePreviewKeyEvent(space, mouseLocation: screenPoint))
        XCTAssertTrue(controller.isPreviewVisible)
    }

    func testCompactMenuHasNoAutomaticFocusButKeepsKeyboardNavigation() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        try populateRecentMenu(store)
        let menu = makePanelController(store: store, presentation: .menuBar)
        defer { menu.hide() }
        var actions = 0
        menu.onMenuAction = { _ in actions += 1 }
        for _ in 0..<2 {
            menu.show()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
            XCTAssertTrue(menu.window.firstResponder === menu.window, "Mouse opening must not focus Show Clipboard History")
            let tab = try previewKeyEvent(window: menu.window, keyCode: UInt16(kVK_Tab))
            XCTAssertTrue(menu.handlePreviewKeyEvent(tab))
            XCTAssertFalse(menu.window.firstResponder === menu.window, "Tab must still reach the menu controls")
            let emptySpace = try previewKeyEvent(window: menu.window, keyCode: UInt16(kVK_Space))
            XCTAssertTrue(menu.handlePreviewKeyEvent(emptySpace, mouseLocation: .zero))
            XCTAssertEqual(actions, 0, "Space without a hovered item must not activate a focused command")
            menu.hide()
        }
    }

    func testCompactMenuBottomGapForEveryCountAndLiveTransitions() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        let menu = makePanelController(store: store, presentation: .menuBar)
        menu.show()
        defer { menu.hide() }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            menu.window.appearance = NSAppearance(named: appearance)
            for images in [false, true] {
                for count in [0, 1, 2, 3, 4, 5, 4, 2, 0, 5, 1] {
                    store.clearAll()
                    for index in 0..<count {
                        if images {
                            let image = NSImage(size: NSSize(width: 160 + index * 8, height: 90))
                            image.lockFocus()
                            NSColor.systemTeal.setFill()
                            NSRect(origin: .zero, size: image.size).fill()
                            image.unlockFocus()
                            store.add(.image(try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))))
                        } else { store.add(.text("Compact text \(index)")) }
                    }
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
                    menu.window.contentView?.layoutSubtreeIfNeeded()
                    XCTAssertEqual(menu.menuSize.height, RecentItemsLayout.contentHeight(for: store.entries), accuracy: 0.1)
                    XCTAssertEqual(menu.window.frame.size, menu.menuSize)
                    let quit = try XCTUnwrap(allViews(in: try XCTUnwrap(menu.window.contentView)).first {
                        $0.identifier?.rawValue == "ClipboardHistory.Menu.quit"
                    })
                    let quitFrame = menu.window.convertToScreen(quit.convert(quit.bounds, to: nil))
                    XCTAssertEqual(quitFrame.minY - menu.window.frame.minY, 6, accuracy: 0.5,
                                   "Quit must have the same real bottom inset for \(count) items")
                    if images, (0...5).contains(count) {
                        try attachPanelImage(menu.window, name: "Menu spacing \(count) images \(appearance.rawValue)")
                    }
                    menu.hide()
                    menu.show()
                }
            }
        }
    }

    private func allViews(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap { allViews(in: $0) }
    }

    func testMixedMenuKeepsItsInsetDuringPinningAndDeletion() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        try populateRecentMenu(store)
        let menu = makePanelController(store: store, presentation: .menuBar)
        menu.show()
        defer { menu.hide() }
        while true {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
            menu.window.contentView?.layoutSubtreeIfNeeded()
            let quit = try XCTUnwrap(allViews(in: try XCTUnwrap(menu.window.contentView)).first {
                $0.identifier?.rawValue == "ClipboardHistory.Menu.quit"
            })
            let frame = menu.window.convertToScreen(quit.convert(quit.bounds, to: nil))
            XCTAssertEqual(frame.minY - menu.window.frame.minY, 6, accuracy: 0.5)
            XCTAssertEqual(menu.menuSize.height, RecentItemsLayout.contentHeight(for: store.entries), accuracy: 0.1)
            guard let entry = store.entries.first else { break }
            store.togglePin(entry)
            store.remove(entry)
        }
    }

    private func renderedContent(_ window: NSWindow) throws -> Data {
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testRapidPastesKeepSnapshotsAndDestinationsInFIFOOrder() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("A"))
        let first = try XCTUnwrap(store.entries.first)
        store.add(.text("B"))
        let second = try XCTUnwrap(store.entries.first)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("original", forType: .string)
        let destinations = NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        let firstApp = try XCTUnwrap(destinations.first)
        let secondApp = try XCTUnwrap(destinations.last)
        var destination = firstApp
        var scheduled: [(TimeInterval, () -> Void)] = []
        var activationAttempts = 0
        var activations: [pid_t] = []
        var pasted: [String] = []
        let permission = DeviceControlAuthorization(trustCheck: { _ in true }, eventPostingPreflight: { true }, supportsFinderCut: false)
        let coordinator = PasteCoordinator(historyStore: store, permissionManager: permission, pasteboard: pasteboard,
            destinationApplicationProvider: { destination }, schedule: { scheduled.append(($0, $1)) },
            activateApplication: { activations.append($0.processIdentifier) },
            isApplicationActive: { _ in activationAttempts += 1; return activationAttempts > 1 },
            sendPaste: { _ in pasted.append(pasteboard.string(forType: .string) ?? "") })
        coordinator.pasteFromCurrentApp(first)
        destination = secondApp
        coordinator.pasteFromCurrentApp(second)
        store.clearAll() // Requests must retain their already-resolved payloads.
        XCTAssertEqual(pasteboard.string(forType: .string), "original")
        scheduled.removeFirst().1()
        XCTAssertTrue(pasted.isEmpty)
        scheduled.removeFirst().1()
        XCTAssertEqual(pasted, ["A"])
        XCTAssertEqual(pasteboard.string(forType: .string), "A")
        XCTAssertEqual(scheduled.first?.0, 0.15)
        scheduled.removeFirst().1()
        XCTAssertEqual(pasteboard.string(forType: .string), "A", "The next item must wait for its destination")
        scheduled.removeFirst().1()
        XCTAssertEqual(pasted, ["A", "B"])
        XCTAssertEqual(activations, [firstApp.processIdentifier, firstApp.processIdentifier, secondApp.processIdentifier])
        scheduled.removeFirst().1()
        XCTAssertTrue(scheduled.isEmpty)
    }

    func testSettingsReflectChildStoreChangesWithoutReopening() throws {
        let suite = "ClipboardHistorySettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let shortcuts = ShortcutStore(defaults: defaults)
        let service = StubLoginItemManager()
        service.shouldFailRegistration = true
        let startup = LaunchAtLoginController(service: service, defaults: defaults)
        let cuts = CutTrackingSettings(defaults: defaults)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 1800),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: SettingsView(environment: AppEnvironment.shared,
            shortcutStore: shortcuts, launchAtLoginController: startup, cutTrackingSettings: cuts))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertTrue(shortcuts.setQuickPasteEnabled(false))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let switches = allViews(in: try XCTUnwrap(window.contentView)).compactMap { $0 as? NSSwitch }
        XCTAssertGreaterThanOrEqual(switches.count, 3)
        XCTAssertEqual(try XCTUnwrap(switches.first).state, .off)
        XCTAssertTrue(shortcuts.update(.command1, for: .clipboardHistory))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        let beforeConflict = try renderedContent(window)
        XCTAssertFalse(shortcuts.setQuickPasteEnabled(true))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        XCTAssertNotEqual(try renderedContent(window), beforeConflict, "The conflict message must appear in the existing window")
        let beforeStartupFailure = try renderedContent(window)
        startup.configureByDefaultIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertNotEqual(try renderedContent(window), beforeStartupFailure, "The startup error must appear immediately")
        let withStartupFailure = try renderedContent(window)
        service.shouldFailRegistration = false
        startup.retry()
        shortcuts.setOptionQuickPasteEnabled(false)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        XCTAssertNotEqual(try renderedContent(window), withStartupFailure)
        let updatedSwitches = allViews(in: try XCTUnwrap(window.contentView)).compactMap { $0 as? NSSwitch }
        XCTAssertEqual(try XCTUnwrap(updatedSwitches.dropFirst().first).state, .off)
    }

    func testPasteQueueRecoversFromFailedWriteAndCancelsPendingWork() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("fails"))
        let first = try XCTUnwrap(store.entries.first)
        store.add(.text("works"))
        let second = try XCTUnwrap(store.entries.first)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let destination = try XCTUnwrap(NSWorkspace.shared.runningApplications.first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier })
        var scheduled: [() -> Void] = []
        var pasted: [String] = []
        var errors: [String] = []
        let coordinator = PasteCoordinator(historyStore: store,
            permissionManager: DeviceControlAuthorization(trustCheck: { _ in true }, eventPostingPreflight: { true }, supportsFinderCut: false),
            pasteboard: pasteboard,
            writeSnapshot: { snapshot, board in snapshot.text == "fails" ? false : snapshot.restore(to: board) },
            destinationApplicationProvider: { destination }, schedule: { _, action in scheduled.append(action) },
            activateApplication: { _ in }, isApplicationActive: { _ in true },
            sendPaste: { _ in pasted.append(pasteboard.string(forType: .string) ?? "") })
        coordinator.onError = { errors.append($0.localizedDescription) }
        coordinator.pasteFromCurrentApp(first)
        coordinator.pasteFromCurrentApp(second)
        scheduled.removeFirst()()
        scheduled.removeFirst()()
        XCTAssertEqual(pasted, ["works"])
        XCTAssertEqual(errors, [PasteCoordinator.PasteError.unavailableContent.localizedDescription])
        scheduled.removeFirst()()
        coordinator.pasteFromCurrentApp(second)
        coordinator.pasteFromCurrentApp(first)
        coordinator.cancelPendingPastes()
        while !scheduled.isEmpty { scheduled.removeFirst()() }
        XCTAssertEqual(pasted, ["works"])
    }

    func testFailedDestinationDoesNotOverwriteClipboardOrBlockNextPaste() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        store.add(.text("unreachable"))
        let first = try XCTUnwrap(store.entries.first)
        store.add(.text("reachable"))
        let second = try XCTUnwrap(store.entries.first)
        let apps = NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        let unavailable = try XCTUnwrap(apps.first)
        let available = try XCTUnwrap(apps.last { $0.processIdentifier != unavailable.processIdentifier })
        var destination = unavailable
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("keep until ready", forType: .string)
        var scheduled: [() -> Void] = []
        var pasted: [String] = []
        var failures = 0
        let coordinator = PasteCoordinator(historyStore: store,
            permissionManager: DeviceControlAuthorization(trustCheck: { _ in true }, eventPostingPreflight: { true }, supportsFinderCut: false),
            pasteboard: pasteboard, destinationApplicationProvider: { destination },
            schedule: { _, action in scheduled.append(action) }, activateApplication: { _ in },
            isApplicationActive: { $0.processIdentifier == available.processIdentifier },
            sendPaste: { _ in pasted.append(pasteboard.string(forType: .string) ?? "") })
        coordinator.onError = { _ in
            failures += 1
            XCTAssertEqual(pasteboard.string(forType: .string), "keep until ready")
        }
        coordinator.pasteFromCurrentApp(first)
        destination = available
        coordinator.pasteFromCurrentApp(second)
        while !scheduled.isEmpty { scheduled.removeFirst()() }
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(pasted, ["reachable"])
    }

    func testQueuedFinderCutUsesMovePasteAndPermissionFallbackStillCopies() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        let snapshot = PasteboardSnapshot(items: [[PasteboardRepresentation(type: "public.file-url", data: Data("file:///tmp/test-file".utf8))]], fileURLs: ["/tmp/test-file"])
        store.add(.pasteboard(snapshot, .cut, requiresFinderMove: true))
        let cut = try XCTUnwrap(store.entries.first)
        let finder = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        var allowed = true
        var scheduled: [() -> Void] = []
        var moves: [Bool] = []
        var errors: [String] = []
        let coordinator = PasteCoordinator(historyStore: store,
            permissionManager: DeviceControlAuthorization(trustCheck: { _ in true }, eventPostingPreflight: { allowed }, supportsFinderCut: false),
            pasteboard: pasteboard, destinationApplicationProvider: { finder },
            schedule: { _, action in scheduled.append(action) }, activateApplication: { _ in },
            isApplicationActive: { _ in true }, sendPaste: { moves.append($0) })
        coordinator.onError = { errors.append($0.localizedDescription) }
        coordinator.pasteFromCurrentApp(cut)
        while !scheduled.isEmpty { scheduled.removeFirst()() }
        XCTAssertEqual(moves, [true])
        XCTAssertEqual(PasteboardSnapshot.capture(from: pasteboard)?.items, snapshot.items)
        store.add(.text("manual"))
        allowed = false
        coordinator.pasteFromCurrentApp(try XCTUnwrap(store.entries.first))
        XCTAssertEqual(pasteboard.string(forType: .string), "manual")
        XCTAssertEqual(moves, [true])
        XCTAssertEqual(errors.last, PasteCoordinator.PasteError.accessibilityPermissionRequired.localizedDescription)
    }

    private final class StubHotkeyRegistration: HotkeyRegistrationDriver {
        var canInstall = true
        var failingActions: Set<ShortcutAction> = []
        var registered: [ShortcutAction] = []
        func install(_ handler: @escaping (UInt32) -> Void) -> Bool { canInstall }
        func register(_ shortcut: KeyboardShortcut, action: ShortcutAction) -> Bool {
            registered.append(action)
            return !failingActions.contains(action)
        }
        func unregister() { registered.removeAll() }
        func stop() { unregister() }
    }

    func testShortcutRegistrationReportsAffectedKeysAndRecoversOnRetry() {
        let driver = StubHotkeyRegistration()
        driver.failingActions = [.quickPaste2, .optionQuickPaste4]
        var issues: [String] = []
        let manager = HotkeyManager(configuration: ShortcutConfiguration(), hasEventAccess: { false },
            registrationDriver: driver, registrationStatus: { issues = $0 }, handler: { _ in })
        defer { manager.unregister() }
        XCTAssertEqual(issues.count, 2)
        XCTAssertTrue(issues.contains { $0.contains("⌘2") })
        XCTAssertTrue(issues.contains { $0.contains("⌥4") })
        driver.failingActions.removeAll()
        manager.register(configuration: ShortcutConfiguration())
        XCTAssertTrue(issues.isEmpty)
        driver.canInstall = false
        manager.register(configuration: ShortcutConfiguration())
        XCTAssertFalse(issues.isEmpty)
        XCTAssertTrue(driver.registered.isEmpty)
        driver.canInstall = true
        manager.register(configuration: ShortcutConfiguration())
        XCTAssertTrue(issues.isEmpty)
    }

    func testCompactMenuShortcutLabelsFollowEnabledPreferences() throws {
        let store = ClipboardHistoryStore(storageDirectory: directory)
        try populateRecentMenu(store)
        let menu = makePanelController(store: store, presentation: .menuBar)
        defer { menu.hide() }
        XCTAssertEqual(menu.recentEntries.compactMap { menu.quickPasteLabel(for: $0.id) }, ["⌘1 / ⌥1", "⌘2 / ⌥2", "⌘3 / ⌥3", "⌘4 / ⌥4", "⌘5 / ⌥5"])
        var configuration = ShortcutConfiguration()
        configuration.optionQuickPasteEnabled = false
        menu.menuShortcutConfiguration = configuration
        XCTAssertEqual(menu.recentEntries.compactMap { menu.quickPasteLabel(for: $0.id) }, ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5"])
        configuration.quickPasteEnabled = false
        configuration.optionQuickPasteEnabled = true
        menu.menuShortcutConfiguration = configuration
        XCTAssertEqual(menu.recentEntries.compactMap { menu.quickPasteLabel(for: $0.id) }, ["⌥1", "⌥2", "⌥3", "⌥4", "⌥5"])
        menu.show()
        menu.window.appearance = NSAppearance(named: .darkAqua)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        try attachPanelImage(menu.window, name: "Compact menu Option shortcuts")
        configuration.optionQuickPasteEnabled = false
        menu.menuShortcutConfiguration = configuration
        XCTAssertTrue(menu.recentEntries.compactMap { menu.quickPasteLabel(for: $0.id) }.isEmpty)
    }

    private func assertHistoryCards(_ controller: ClipboardPanelController, expected: [ClipboardEntry],
                                    file: StaticString = #filePath, line: UInt = #line) -> [UUID: NSRect] {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        controller.window.contentView?.superview?.layoutSubtreeIfNeeded()
        var bands: [UUID: NSRect] = [:]
        for y in stride(from: CGFloat(0), to: controller.window.frame.height, by: 2) {
            let point = controller.window.convertPoint(toScreen: NSPoint(x: 180, y: y))
            if let entry = controller.previewEntry(at: point) {
                let previous = bands[entry.id]
                let low = min(previous?.minY ?? y, y)
                let high = max(previous?.maxY ?? y, y)
                bands[entry.id] = NSRect(x: 180, y: low, width: 1, height: high - low)
            }
        }
        XCTAssertEqual(Set(bands.keys), Set(expected.map(\.id)), "All cards must have distinct visible rows", file: file, line: line)
        for band in bands.values { XCTAssertGreaterThanOrEqual(band.height, 68, "Cards must not collapse", file: file, line: line) }
        let sorted = bands.values.sorted { $0.minY < $1.minY }
        for (first, second) in zip(sorted, sorted.dropFirst()) {
            XCTAssertGreaterThanOrEqual(second.minY - first.maxY, 8, "Cards need a visible gap", file: file, line: line)
        }
        return bands
    }

    private func makePanelController(store: ClipboardHistoryStore, presentation: ClipboardPanelPresentation = .history) -> ClipboardPanelController {
        let permission = DeviceControlAuthorization(
            trustCheck: { _ in true },
            eventPostingPreflight: { true },
            keyboardCapturePreflight: { false },
            supportsFinderCut: false
        )
        return ClipboardPanelController(
            historyStore: store,
            pasteCoordinator: PasteCoordinator(historyStore: store, permissionManager: permission),
            presentation: presentation
        )
    }

    private func addPreviewTestTarget(to controller: ClipboardPanelController) throws -> NSView {
        let contentView = try XCTUnwrap(controller.window.contentView)
        contentView.layoutSubtreeIfNeeded()
        let frameView = try XCTUnwrap(contentView.superview)
        // Put a controlled target in the header, away from real history cards.
        let y: CGFloat = frameView.isFlipped ? 8 : frameView.bounds.height - 28
        let target = NSView(frame: NSRect(x: 80, y: y, width: 60, height: 20))
        frameView.addSubview(target)
        return target
    }

    private func previewKeyEvent(window: NSWindow, keyCode: UInt16,
                                 modifiers: NSEvent.ModifierFlags = [], isRepeat: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: keyCode == UInt16(kVK_Space) ? " " : "\u{1b}",
            charactersIgnoringModifiers: keyCode == UInt16(kVK_Space) ? " " : "\u{1b}",
            isARepeat: isRepeat, keyCode: keyCode
        ))
    }

    private func sendHotkeyToFallback(signature: OSType, identifier: UInt32) throws -> Bool {
        var receivedByFallback = false
        try withUnsafeMutablePointer(to: &receivedByFallback) { receipt in
            let fallback: EventHandlerUPP = { _, _, context in
                guard let context else { return OSStatus(eventNotHandledErr) }
                context.assumingMemoryBound(to: Bool.self).pointee = true
                return noErr
            }
            let target = GetApplicationEventTarget()
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            var fallbackReference: EventHandlerRef?
            XCTAssertEqual(InstallEventHandler(target, fallback, 1, &eventType, receipt, &fallbackReference), noErr)
            let installedFallback = try XCTUnwrap(fallbackReference)
            defer { RemoveEventHandler(installedFallback) }

            // Match startup ordering: Finder's handler is installed first,
            // then the general shortcut handler runs first in the chain.
            // The hosted test app already installed the production callback,
            // so forward through a distinct callback on this temporary handler.
            let forwardToGeneral: EventHandlerUPP = { handler, event, context in
                clipboardHotkeyCallback(handler, event, context)
            }
            var generalReference: EventHandlerRef?
            XCTAssertEqual(InstallEventHandler(target, forwardToGeneral, 1, &eventType, nil, &generalReference), noErr)
            let installedGeneral = try XCTUnwrap(generalReference)
            defer { RemoveEventHandler(installedGeneral) }

            var event: EventRef?
            XCTAssertEqual(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0,
                                       EventAttributes(kEventAttributeNone), &event), noErr)
            let hotkeyEvent = try XCTUnwrap(event)
            defer { ReleaseEvent(hotkeyEvent) }
            var hotkeyID = EventHotKeyID(signature: signature, id: identifier)
            XCTAssertEqual(SetEventParameter(hotkeyEvent, EventParamName(kEventParamDirectObject),
                                            EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &hotkeyID), noErr)
            XCTAssertEqual(SendEventToEventTarget(hotkeyEvent, target), noErr)
        }
        return receivedByFallback
    }

    private final class StubCutTrackingListener: CutTrackingListening {
        private(set) var isRunning = false

        func start() -> Bool {
            isRunning = true
            return true
        }

        func stop() { isRunning = false }
        func armFinderMove(pasteboardChangeCount: Int) {}
        func cancelFinderMove() {}
    }

    @MainActor
    private final class StubLoginItemManager: LoginItemManaging {
        private(set) var isEnabled = false
        var needsApproval = false
        var shouldFailRegistration = false
        var requiresApproval: Bool { needsApproval }

        func register() throws {
            if shouldFailRegistration { throw StubLoginError.registrationFailed }
            isEnabled = !needsApproval
        }

        func unregister() throws {
            isEnabled = false
            needsApproval = false
        }
    }

    private enum StubLoginError: LocalizedError {
        case registrationFailed
        var errorDescription: String? { "test registration failure" }
    }

    private func assertAdaptivePreview(imageSize: CGSize, visibleFrame: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        let previewSize = PreviewLayout.imagePreviewSize(imagePixelSize: imageSize, visibleFrame: visibleFrame)
        let imageWidth = previewSize.width - PreviewLayout.imagePadding * 2
        let imageHeight = previewSize.height - PreviewLayout.headerHeight - PreviewLayout.imagePadding * 2

        XCTAssertLessThanOrEqual(previewSize.width, visibleFrame.width - PreviewLayout.outerMargin * 2, file: file, line: line)
        XCTAssertLessThanOrEqual(previewSize.height, visibleFrame.height - PreviewLayout.outerMargin * 2, file: file, line: line)
        XCTAssertEqual(imageWidth / imageHeight, imageSize.width / imageSize.height, accuracy: 0.0001, file: file, line: line)
    }

    private struct LegacyShortcutConfiguration: Codable {
        let clipboardHistory: KeyboardShortcut
        let fullScreenScreenshot: KeyboardShortcut
        let areaScreenshot: KeyboardShortcut
    }
}

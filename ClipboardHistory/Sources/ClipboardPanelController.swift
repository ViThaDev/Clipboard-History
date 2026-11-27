import AppKit
import Carbon
import Combine
import SwiftUI

enum ClipboardPanelPresentation {
    case history, menuBar
}

enum ClipboardMenuAction: CaseIterable {
    case history, fullScreen, area, settings, quit

    var title: String {
        switch self {
        case .history: "Show Clipboard History"
        case .fullScreen: "Capture Full Screen to Clipboard"
        case .area: "Capture Area to Clipboard"
        case .settings: "Settings…"
        case .quit: "Quit Clipboard History"
        }
    }

    var keyLabel: String? {
        switch self {
        case .settings: "⌘,"
        case .quit: "⌘Q"
        default: nil
        }
    }
}

struct RecentItemsLayout {
    static let headerHeight: CGFloat = 24
    static let commandHeight: CGFloat = 26
    static let rowSpacing: CGFloat = 2
    static let recentBottomPadding: CGFloat = 6
    static let dividerHeight: CGFloat = 1
    static let dividerPadding: CGFloat = 3
    static let commandsTopPadding: CGFloat = 4
    static let bottomPadding: CGFloat = 6
    static var chromeHeight: CGFloat {
        headerHeight + recentBottomPadding + dividerHeight + commandHeight * 5
            + (dividerHeight + dividerPadding * 2) * 3 + commandsTopPadding + bottomPadding
    }
    static func rowHeight(for entry: ClipboardEntry) -> CGFloat { entry.kind == .image ? 44 : 26 }

    static func contentHeight(for entries: [ClipboardEntry]) -> CGFloat {
        let recent = Array(entries.prefix(5))
        return chromeHeight + (recent.isEmpty ? commandHeight : recent.reduce(0) { $0 + rowHeight(for: $1) })
            + CGFloat(max(0, recent.count - 1)) * rowSpacing
    }

    static func size(entryCount: Int, visibleFrame: NSRect, contentHeight: CGFloat? = nil) -> NSSize {
        let count = max(0, min(5, entryCount))
        let fallbackHeight = chromeHeight + (count == 0 ? commandHeight : CGFloat(44 * count) + rowSpacing * CGFloat(count - 1))
        return NSSize(width: min(320, max(1, visibleFrame.width - 24)),
                      height: min(contentHeight ?? fallbackHeight, max(1, visibleFrame.height - 24)))
    }

    static func frame(size: NSSize, anchor: NSRect, visibleFrame: NSRect) -> NSRect {
        let x = min(max(anchor.maxX - size.width, visibleFrame.minX + 12), visibleFrame.maxX - size.width - 12)
        let y = min(max(anchor.minY - size.height - 5, visibleFrame.minY + 12), visibleFrame.maxY - size.height)
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }
}

struct PreviewLayout {
    static let outerMargin: CGFloat = 32
    static let headerHeight: CGFloat = 53
    static let imagePadding: CGFloat = 16

    static func imagePreviewSize(imagePixelSize: CGSize, visibleFrame: CGRect) -> CGSize {
        guard imagePixelSize.width > 0, imagePixelSize.height > 0 else {
            return standardPreviewSize(visibleFrame: visibleFrame)
        }
        let maximumWidth = max(1, visibleFrame.width - outerMargin * 2)
        let maximumImageWidth = max(1, maximumWidth - imagePadding * 2)
        let maximumImageHeight = max(1, visibleFrame.height - outerMargin * 2 - headerHeight - imagePadding * 2)
        let aspectRatio = imagePixelSize.width / imagePixelSize.height
        let imageWidth = min(maximumImageWidth, maximumImageHeight * aspectRatio)
        let imageHeight = imageWidth / aspectRatio
        return CGSize(
            width: imageWidth + imagePadding * 2,
            height: imageHeight + imagePadding * 2 + headerHeight
        )
    }

    static func standardPreviewSize(visibleFrame: CGRect) -> CGSize {
        CGSize(
            width: min(1_000, max(1, visibleFrame.width - outerMargin * 2)),
            height: min(720, max(1, visibleFrame.height - outerMargin * 2))
        )
    }

    static func centeredFrame(size: NSSize, visibleFrame: NSRect) -> NSRect {
        boundedFrame(NSRect(x: visibleFrame.midX - size.width / 2,
                            y: visibleFrame.midY - size.height / 2,
                            width: size.width, height: size.height), visibleFrame: visibleFrame)
    }

    static func boundedFrame(_ frame: NSRect, visibleFrame: NSRect) -> NSRect {
        let size = NSSize(width: min(frame.width, visibleFrame.width), height: min(frame.height, visibleFrame.height))
        return NSRect(x: min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - size.width),
                      y: min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - size.height),
                      width: size.width, height: size.height)
    }
}

@MainActor
final class ClipboardPanelController: NSObject, ObservableObject, NSWindowDelegate {
    private let historyStore: ClipboardHistoryStore
    private let pasteCoordinator: PasteCoordinator
    private let panel: FloatingPanel
    private let previewController: ClipboardPreviewController
    private let finderCutHUDController: FinderCutHUDController
    let presentation: ClipboardPanelPresentation
    var onWillShow: (() -> Void)?
    var onDidHide: (() -> Void)?
    var onMenuAction: ((ClipboardMenuAction) -> Void)?
    var onChooseRecentEntry: ((ClipboardEntry) -> Void)?
    weak var statusButton: NSStatusBarButton?
    private var historyCancellable: AnyCancellable?
    private var menuLayoutRevision = 0
    private var keyboardMonitor: Any?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var previewTargets: [ObjectIdentifier: PreviewTarget] = [:]
    private(set) var hoveredEntryID: UUID?
    var nativeCloseButton: NSButton? { panel.standardWindowButton(.closeButton) }
    private(set) weak var clearAllButton: NSButton?

    private func connectClearAllButton(_ button: NSButton) {
        clearAllButton = button
        button.target = self
        button.action = #selector(clearHistory)
    }

    @objc func clearHistory() {
        previewController.hide(ownedBy: panel)
        historyStore.clearAll()
    }

    var window: NSWindow { panel }
    var previewWindow: NSWindow { previewController.window }
    var isPreviewVisible: Bool { previewController.isVisible }
    var recentEntries: [ClipboardEntry] { Array(historyStore.entries.prefix(5)) }
    @Published private(set) var menuSize = NSSize(width: 360, height: 300)
    @Published var menuShortcutConfiguration = ShortcutConfiguration()

    func quickPasteLabel(for id: UUID) -> String? {
        guard let index = recentEntries.firstIndex(where: { $0.id == id }) else { return nil }
        var labels: [String] = []
        if menuShortcutConfiguration.quickPasteEnabled { labels.append("⌘\(index + 1)") }
        if menuShortcutConfiguration.optionQuickPasteEnabled { labels.append("⌥\(index + 1)") }
        return labels.isEmpty ? nil : labels.joined(separator: " / ")
    }

    private struct PreviewTarget {
        weak var view: NSView?
        let entryID: UUID
    }

    init(historyStore: ClipboardHistoryStore, pasteCoordinator: PasteCoordinator,
         presentation: ClipboardPanelPresentation = .history,
         previewController: ClipboardPreviewController? = nil) {
        self.historyStore = historyStore
        self.pasteCoordinator = pasteCoordinator
        self.presentation = presentation
        self.previewController = previewController ?? ClipboardPreviewController(historyStore: historyStore)
        finderCutHUDController = FinderCutHUDController()
        panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
            styleMask: presentation == .history
                ? [.titled, .closable, .nonactivatingPanel, .fullSizeContentView]
                : [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()
        panel.delegate = self
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        if presentation == .history { panel.configureClipboardTitlebar(identifier: "ClipboardHistory.Header") }
        nativeCloseButton?.setAccessibilityLabel("Close Clipboard History")
        if presentation == .history {
            let hostingView = NSHostingView(
                rootView: ClipboardPanelView(historyStore: historyStore, pasteCoordinator: pasteCoordinator, panelController: self)
            )
            hostingView.sizingOptions = []
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 560))
            hostingView.frame = content.bounds
            hostingView.autoresizingMask = [.width, .height]
            content.addSubview(hostingView)
            let button = NSButton(title: "Clear All", target: nil, action: nil)
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.identifier = NSUserInterfaceItemIdentifier("ClipboardHistory.ClearAll")
            button.setAccessibilityIdentifier("ClipboardHistory.ClearAll")
            button.isEnabled = !historyStore.entries.isEmpty
            button.frame = NSRect(x: 354, y: 522, width: 68, height: 24)
            button.autoresizingMask = [.minXMargin, .minYMargin]
            content.addSubview(button)
            connectClearAllButton(button)
            panel.contentView = content
        } else {
            let hostingView = NSHostingView(rootView: RecentClipboardMenuView(historyStore: historyStore, controller: self))
            hostingView.sizingOptions = []
            panel.contentView = hostingView
        }
        // AppKit adds title-bar height to an init(contentRect:) frame even
        // when content extends underneath it. Preserve the original footprint.
        panel.setFrame(NSRect(origin: panel.frame.origin, size: NSSize(width: 440, height: 560)), display: false)
        historyCancellable = historyStore.$entries.dropFirst().sink { [weak self] entries in
            self?.historyDidChange(entries)
        }
    }

    deinit {
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
    }

    func show() {
        pasteCoordinator.rememberDestinationApp()
        onWillShow?()
        if presentation == .menuBar {
            positionMenu(entries: recentEntries)
        } else {
            positionAtCursor()
        }
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.contentView?.layoutSubtreeIfNeeded()
        // Only remove automatic opening focus, not subsequent keyboard or AX focus.
        panel.makeFirstResponder(nil)
        installKeyboardMonitor()
        if presentation == .menuBar { installOutsideClickMonitors() }
    }

    func hide() {
        previewController.hide(ownedBy: panel)
        hoveredEntryID = nil
        if let keyboardMonitor {
            NSEvent.removeMonitor(keyboardMonitor)
            self.keyboardMonitor = nil
        }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor); self.localClickMonitor = nil }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor); self.globalClickMonitor = nil }
        panel.orderOut(nil)
        onDidHide?()
    }

    func showFinderCutReadyHUD() {
        finderCutHUDController.show()
    }

    func toggle() {
        panel.isVisible ? hide() : show()
    }

    func showPermissionMessage(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Automatic Paste Needs Permission"
        alert.informativeText = message
        alert.addButton(withTitle: "Open Device Control & Data Access Settings")
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            pasteCoordinator.openDeviceControlSettings()
        }
    }

    func showPasteError(_ error: PasteCoordinator.PasteError) {
        if case .accessibilityPermissionRequired = error {
            showPermissionMessage(error.localizedDescription)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Couldn’t Paste Clipboard Item"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func showPreview(for entry: ClipboardEntry) {
        previewController.show(entry, on: panel.screen, owner: panel,
                               allowsOutsideClickThrough: presentation == .menuBar,
                               clearAllButton: clearAllButton)
    }

    func chooseRecentEntry(id: UUID) {
        guard let entry = recentEntries.first(where: { $0.id == id }) else { return }
        hide()
        if let onChooseRecentEntry { onChooseRecentEntry(entry) }
        else { pasteCoordinator.paste(entry) }
    }

    func performMenuAction(_ action: ClipboardMenuAction) {
        hide()
        onMenuAction?(action)
    }

    private func historyDidChange(_ entries: [ClipboardEntry]) {
        clearAllButton?.isEnabled = !entries.isEmpty
        // @Published emits before the stored value changes: use the incoming
        // entries for geometry and invalidation, not historyStore.entries.
        let displayed = presentation == .menuBar ? Array(entries.prefix(5)) : entries
        let ids = Set(displayed.map(\.id))
        if let hoveredEntryID, !ids.contains(hoveredEntryID) { self.hoveredEntryID = nil }
        if previewController.ownerWindow === panel,
           let previewID = previewController.entryID, !ids.contains(previewID) {
            previewController.hide(ownedBy: panel)
        }
        if presentation == .menuBar, panel.isVisible {
            // @Published emits in willSet. Resizing the NSPanel here forces
            // SwiftUI to render the previous rows at the next rows' height,
            // consuming its update before the new value is even stored.
            // Coalesce rapid copies and draw only after assignment completes.
            menuLayoutRevision &+= 1
            let revision = menuLayoutRevision
            DispatchQueue.main.async { [weak self] in
                guard let self, self.panel.isVisible, self.menuLayoutRevision == revision else { return }
                self.positionMenu(entries: self.recentEntries)
            }
        }
    }

    private func positionMenu(entries: [ClipboardEntry]) {
        let screen = statusButton?.window?.screen ?? panel.screen ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        let anchor = statusButton.flatMap { button in
            button.window.map { $0.convertToScreen(button.convert(button.bounds, to: nil)) }
        } ?? NSRect(x: NSEvent.mouseLocation.x, y: visible.maxY, width: 0, height: 0)
        let size = RecentItemsLayout.size(entryCount: entries.count, visibleFrame: visible,
                                         contentHeight: RecentItemsLayout.contentHeight(for: entries))
        if menuSize != size { menuSize = size }
        panel.setFrame(RecentItemsLayout.frame(size: menuSize, anchor: anchor, visibleFrame: visible), display: true)
    }

    @discardableResult
    func handleOutsideClick(_ event: NSEvent) -> Bool {
        guard presentation == .menuBar, panel.isVisible else { return false }
        let point = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
        if panel.frame.contains(point) { return false }
        if previewController.ownerWindow === panel, previewController.isVisible,
           previewController.window.frame.contains(point) { return false }
        if let button = statusButton, let window = button.window,
           window.convertToScreen(button.convert(button.bounds, to: nil)).contains(point) { return false }
        hide()
        return true
    }

    private func installOutsideClickMonitors() {
        guard localClickMonitor == nil else { return }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.handleOutsideClick(event)
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            DispatchQueue.main.async { self?.handleOutsideClick(event) }
        }
    }

    func setHoveredEntry(_ id: UUID, isHovered: Bool) {
        if isHovered {
            hoveredEntryID = id
        } else if hoveredEntryID == id {
            hoveredEntryID = nil
        }
    }

    func registerPreviewTarget(_ view: NSView, entryID: UUID) {
        previewTargets[ObjectIdentifier(view)] = PreviewTarget(view: view, entryID: entryID)
    }

    func unregisterPreviewTarget(_ view: NSView) {
        if let target = previewTargets.removeValue(forKey: ObjectIdentifier(view)), hoveredEntryID == target.entryID {
            hoveredEntryID = nil
        }
    }

    func previewEntry(at screenPoint: NSPoint) -> ClipboardEntry? {
        // Check live view geometry as well as hover callbacks. Scrolling or
        // pinning can move cards underneath a stationary pointer.
        previewTargets = previewTargets.filter { $0.value.view?.window === panel }
        let windowPoint = panel.convertPoint(fromScreen: screenPoint)
        let target = previewTargets.values.first { target in
            guard let view = target.view, !view.isHiddenOrHasHiddenAncestor else { return false }
            let localPoint = view.convert(windowPoint, from: nil)
            // Unclipped AppKit views can report a visibleRect larger than their
            // own bounds. A pointer must be inside both the card and viewport.
            return view.bounds.contains(localPoint) && view.visibleRect.contains(localPoint)
        }
        hoveredEntryID = target?.entryID
        let entries = presentation == .menuBar ? recentEntries : historyStore.entries
        return entries.first { $0.id == hoveredEntryID }
    }

    @discardableResult
    func handlePreviewKeyEvent(_ event: NSEvent, mouseLocation: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard panel.isVisible, panel.isKeyWindow, event.window === panel else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == UInt16(kVK_Tab),
           modifiers.isEmpty || modifiers == .shift {
            if modifiers == .shift { panel.selectPreviousKeyView(nil) }
            else { panel.selectNextKeyView(nil) }
            return true
        }
        if presentation == .menuBar, modifiers == .command,
           event.keyCode == UInt16(kVK_ANSI_Comma) || event.keyCode == UInt16(kVK_ANSI_Q) {
            if !event.isARepeat { performMenuAction(event.keyCode == UInt16(kVK_ANSI_Comma) ? .settings : .quit) }
            return true
        }
        guard modifiers.isEmpty,
              event.keyCode == UInt16(kVK_Space) || event.keyCode == UInt16(kVK_Escape) else { return false }
        // Consume repeats and empty-space presses without activating a focused
        // button (for example Clear All) or producing the invalid-key sound.
        guard !event.isARepeat else { return true }
        if previewController.isVisible, previewController.ownerWindow === panel {
            previewController.hide(ownedBy: panel)
        } else if event.keyCode == UInt16(kVK_Escape) {
            hide()
        } else if let entry = previewEntry(at: mouseLocation) {
            showPreview(for: entry)
        }
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    private func installKeyboardMonitor() {
        guard keyboardMonitor == nil else { return }
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handlePreviewKeyEvent(event) == true ? nil : event
        }
    }

    private func positionAtCursor() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        var origin = NSPoint(x: mouse.x - panel.frame.width + 26, y: mouse.y - panel.frame.height - 18)
        origin.x = min(max(origin.x, visible.minX + 12), visible.maxX - panel.frame.width - 12)
        origin.y = min(max(origin.y, visible.minY + 12), visible.maxY - panel.frame.height - 12)
        panel.setFrameOrigin(origin)
    }
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private extension NSPanel {
    func configureClipboardTitlebar(identifier: String) {
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        // An empty unified toolbar gives AppKit a compact, full-width header.
        // Leave the actual close button in its titlebar: its container owns
        // native rollover tracking, including while this panel is non-activating.
        let headerToolbar = NSToolbar(identifier: identifier)
        headerToolbar.allowsUserCustomization = false
        headerToolbar.showsBaselineSeparator = false
        toolbar = headerToolbar
        toolbarStyle = .unified
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
    }
}

@MainActor
final class ClipboardPreviewController: NSObject, NSWindowDelegate {
    private let historyStore: ClipboardHistoryStore
    private let panel: PreviewPanel
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private(set) weak var ownerWindow: NSWindow?
    private(set) var entryID: UUID?
    private var allowsOutsideClickThrough = false
    private weak var clearAllButton: NSButton?
    private var presentationID = UUID()

    var isVisible: Bool { panel.isVisible }
    var window: NSWindow { panel }

    init(historyStore: ClipboardHistoryStore) {
        self.historyStore = historyStore
        panel = PreviewPanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 440),
            styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()
        panel.delegate = self
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.configureClipboardTitlebar(identifier: "ClipboardHistory.PreviewHeader")
        panel.standardWindowButton(.closeButton)?.setAccessibilityLabel("Close preview")
    }

    func show(_ entry: ClipboardEntry, on screen: NSScreen?, owner: NSWindow,
              allowsOutsideClickThrough: Bool = false, clearAllButton: NSButton? = nil) {
        ownerWindow = owner
        entryID = entry.id
        self.allowsOutsideClickThrough = allowsOutsideClickThrough
        self.clearAllButton = clearAllButton
        let targetScreen = screen ?? owner.screen ?? NSScreen.main
        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1064, height: 784)
        let previewSize = size(for: entry, screen: targetScreen)
        let targetFrame = PreviewLayout.centeredFrame(size: previewSize, visibleFrame: visibleFrame)
        let identifier = UUID()
        presentationID = identifier
        panel.targetVisibleFrame = visibleFrame
        let hostingView = NSHostingView(
            rootView: ClipboardPreviewView(entry: entry, historyStore: historyStore, size: previewSize)
        )
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        // Size and position are one operation, independent of the previous image.
        panel.setFrame(targetFrame, display: false)
        panel.orderFrontRegardless()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.setFrame(targetFrame, display: true)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentationID == identifier, self.isVisible else { return }
            self.panel.contentView?.layoutSubtreeIfNeeded()
            if self.panel.frame != targetFrame { self.panel.setFrame(targetFrame, display: true) }
        }
        installClickMonitors()
    }

    func hide(ownedBy window: NSWindow? = nil) {
        if let window, ownerWindow !== window { return }
        presentationID = UUID() // Invalidate any correction queued by a previous preview.
        panel.orderOut(nil)
        removeClickMonitors()
        ownerWindow = nil
        entryID = nil
        clearAllButton = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    private func size(for entry: ClipboardEntry, screen: NSScreen?) -> NSSize {
        guard let screen else { return NSSize(width: 1_000, height: 720) }
        if entry.kind == .image,
           let image = historyStore.image(for: entry) {
            return PreviewLayout.imagePreviewSize(
                imagePixelSize: image.pixelSize,
                visibleFrame: screen.visibleFrame
            )
        }
        return PreviewLayout.standardPreviewSize(visibleFrame: screen.visibleFrame)
    }

    private func installClickMonitors() {
        removeClickMonitors()
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.handleClick(event)
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            DispatchQueue.main.async {
                guard let self, self.shouldDismiss(for: event) else { return }
                self.hide()
            }
        }
    }

    func handleClick(_ event: NSEvent) -> NSEvent? {
        guard shouldDismiss(for: event) else { return event }
        let isCloseClick = event.type == .leftMouseDown
            && ownerWindow?.standardWindowButton(.closeButton).map { button in
                event.window === button.window
                    && button.bounds.contains(button.convert(event.locationInWindow, from: nil))
            } == true
        let isClearClick = event.type == .leftMouseDown && clearAllButton.map { button in
            button.isEnabled && event.window === button.window
                && button.bounds.contains(button.convert(event.locationInWindow, from: nil))
        } == true
        let passesClickThrough = allowsOutsideClickThrough || isCloseClick || isClearClick
        hide()
        // A menu row or command must get the same click that closes its
        // preview. History retains its existing outside-click behavior.
        return passesClickThrough ? event : nil
    }

    private func removeClickMonitors() {
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
    }

    private func shouldDismiss(for event: NSEvent) -> Bool {
        guard panel.isVisible else { return false }
        let point = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
        return !panel.frame.contains(point)
    }
}

private extension NSImage {
    var pixelSize: CGSize {
        if let bitmap = representations.compactMap({ $0 as? NSBitmapImageRep }).first {
            return CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        }
        return size
    }
}

private final class PreviewPanel: NSPanel {
    var targetVisibleFrame: NSRect?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        guard let visible = targetVisibleFrame ?? screen?.visibleFrame else { return frameRect }
        return PreviewLayout.boundedFrame(frameRect, visibleFrame: visible)
    }
}

@MainActor
private final class FinderCutHUDController {
    private let panel: NSPanel
    private var dismissWorkItem: DispatchWorkItem?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 126),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentView = NSHostingView(rootView: FinderCutReadyHUDView())
    }

    func show() {
        dismissWorkItem?.cancel()
        positionOnActiveScreen()
        panel.orderFrontRegardless()
        let dismiss = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        dismissWorkItem = dismiss
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: dismiss)
    }

    private func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let screen else {
            panel.center()
            return
        }
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.maxY - panel.frame.height - 44))
    }
}

private struct FinderCutReadyHUDView: View {
    var body: some View {
        VStack(spacing: 10) {
            Label("Command + X ready", systemImage: "command")
                .font(.headline)
            Text("Paste with Command + V in the destination folder to move your selection.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 430)
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

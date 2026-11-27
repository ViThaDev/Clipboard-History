import ApplicationServices
import AppKit
import Combine
import Foundation

@MainActor
final class DeviceControlAuthorization: ObservableObject {
    enum FinderCutAvailability: Equatable {
        case ready
        case needsDeviceControlAccess
        case unsupported
        case eventTapUnavailable

        var message: String {
            switch self {
            case .ready:
                "Finder Command–X is ready."
            case .needsDeviceControlAccess:
                "Allow Device Control & Data Access to enable Finder Command–X."
            case .unsupported:
                "Finder Command–X is unavailable on this macOS version."
            case .eventTapUnavailable:
                "Finder Command–X could not register its shortcut. Another app may be using it; try again or restart Clipboard History."
            }
        }
    }

    @Published private(set) var isTrusted: Bool
    @Published private(set) var isEventPostingAllowed: Bool
    @Published private(set) var isKeyboardCaptureAllowed: Bool
    @Published private(set) var finderCutAvailability: FinderCutAvailability
    @Published private(set) var authorizationRevision = 0
    private let trustCheck: (Bool) -> Bool
    private let eventPostingPreflight: () -> Bool
    private let eventPostingRequest: () -> Bool
    private let keyboardCapturePreflight: () -> Bool
    private let keyboardCaptureRequest: () -> Bool
    private var eventTapInstalled: Bool?
    private var requestedPostingGrant = false
    private var didAttemptPostingRecovery = false
    let supportsFinderCut: Bool

    init(
        trustCheck: @escaping (Bool) -> Bool = DeviceControlAuthorization.systemTrustCheck,
        eventPostingPreflight: @escaping () -> Bool = CGPreflightPostEventAccess,
        eventPostingRequest: @escaping () -> Bool = CGRequestPostEventAccess,
        keyboardCapturePreflight: @escaping () -> Bool = CGPreflightListenEventAccess,
        keyboardCaptureRequest: @escaping () -> Bool = CGRequestListenEventAccess,
        supportsFinderCut: Bool = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    ) {
        self.trustCheck = trustCheck
        self.eventPostingPreflight = eventPostingPreflight
        self.eventPostingRequest = eventPostingRequest
        self.keyboardCapturePreflight = keyboardCapturePreflight
        self.keyboardCaptureRequest = keyboardCaptureRequest
        self.supportsFinderCut = supportsFinderCut
        // macOS 27 renamed Accessibility to “Device Control & Data Access”.
        // AXIsProcessTrusted remains the API that owns the user-facing request.
        let trusted = trustCheck(false)
        let eventPostingAllowed = eventPostingPreflight()
        let keyboardCaptureAllowed = supportsFinderCut && keyboardCapturePreflight()
        isTrusted = trusted
        isEventPostingAllowed = eventPostingAllowed
        isKeyboardCaptureAllowed = keyboardCaptureAllowed
        finderCutAvailability = Self.availability(
            supportsFinderCut: supportsFinderCut,
            isTrusted: trusted,
            canPostEvents: eventPostingAllowed,
            isKeyboardCaptureAllowed: keyboardCaptureAllowed,
            eventTapInstalled: nil
        )
    }

    @discardableResult
    func refresh(prompt: Bool = false) -> Bool {
        let trusted: Bool
        trusted = trustCheck(prompt)
        isTrusted = trusted
        let preflight = eventPostingPreflight()
        // Revalidate a prior explicit grant while preflight catches up; never
        // substitute Accessibility trust for permission to send keystrokes.
        if !trusted { didAttemptPostingRecovery = false }
        if requestedPostingGrant, !preflight {
            requestedPostingGrant = eventPostingRequest()
        }
        isEventPostingAllowed = preflight || requestedPostingGrant
        isKeyboardCaptureAllowed = supportsFinderCut && keyboardCapturePreflight()
        // Device Control & Data Access is a unified macOS permission. Its
        // individual preflight calls can lag behind System Settings, so do not
        // erase the result of an event tap that is already running. The tap
        // itself is the reliable proof that Finder Command-X is available.
        finderCutAvailability = Self.availability(
            supportsFinderCut: supportsFinderCut,
            isTrusted: trusted,
            canPostEvents: isEventPostingAllowed,
            isKeyboardCaptureAllowed: isKeyboardCaptureAllowed,
            eventTapInstalled: eventTapInstalled
        )
        authorizationRevision &+= 1
        return trusted
    }

    /// Requests the capability used by automatic paste and native screenshot shortcuts.
    /// Keyboard listening remains a separate capability for Finder Command-X.
    @discardableResult
    func requestEventPostingAccess() -> Bool {
        let granted = eventPostingRequest()
        // Avoid issuing another request inside refresh for an older grant.
        requestedPostingGrant = false
        _ = refresh()
        if granted {
            requestedPostingGrant = true
            isEventPostingAllowed = true
            updateFinderAvailability()
        }
        return isEventPostingAllowed
    }

    /// Called only during the user-initiated setup flow, after returning from
    /// Settings. Do not issue repeated OS requests on the one-second timer.
    func recoverEventPostingAccessAfterSettings() {
        refresh()
        guard isTrusted, !canPostEvents, !didAttemptPostingRecovery else { return }
        didAttemptPostingRecovery = true
        requestEventPostingAccess()
    }

    private func updateFinderAvailability() {
        finderCutAvailability = Self.availability(
            supportsFinderCut: supportsFinderCut, isTrusted: isTrusted,
            canPostEvents: isEventPostingAllowed,
            isKeyboardCaptureAllowed: isKeyboardCaptureAllowed, eventTapInstalled: eventTapInstalled)
    }

    @discardableResult
    func requestFinderCutAccess() -> FinderCutAvailability {
        guard supportsFinderCut else {
            finderCutAvailability = .unsupported
            return finderCutAvailability
        }
        eventTapInstalled = nil
        // Request the shared Device Control capability once. Keyboard listening
        // remains validated separately by the installed event tap; do not issue
        // a second Accessibility prompt or request legacy Input Monitoring.
        requestEventPostingAccess()
        if !canPostEvents { openSettings() }
        return finderCutAvailability
    }

    func reportEventTapInstallation(_ installed: Bool) {
        eventTapInstalled = installed
        finderCutAvailability = Self.availability(
            supportsFinderCut: supportsFinderCut,
            isTrusted: isTrusted,
            canPostEvents: isEventPostingAllowed,
            isKeyboardCaptureAllowed: isKeyboardCaptureAllowed,
            eventTapInstalled: installed
        )
    }

    func openSettings() {
        // The legacy Accessibility anchor now opens “Device Control & Data
        // Access” on macOS 27, while remaining correct on older macOS releases.
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"),
           NSWorkspace.shared.open(url) {
            return
        }

        // If the deep link is unavailable on a particular macOS release,
        // still take the user to System Settings instead of silently doing
        // nothing.
        let settingsAppURL = URL(fileURLWithPath: "/System/Applications/System Settings.app")
        NSWorkspace.shared.open(settingsAppURL)
    }

    var settingsName: String {
        supportsFinderCut ? "Device Control & Data Access" : "Accessibility"
    }

    var canPerformFinderCut: Bool {
        supportsFinderCut && finderCutAvailability == .ready
    }

    var isSetupComplete: Bool {
        isEventPostingAllowed
    }

    var hasPostingPermissionMismatch: Bool {
        isTrusted && !isEventPostingAllowed
    }

    var canPostEvents: Bool {
        isEventPostingAllowed
    }

    private static func availability(
        supportsFinderCut: Bool,
        isTrusted: Bool,
        canPostEvents: Bool,
        isKeyboardCaptureAllowed: Bool,
        eventTapInstalled: Bool?
    ) -> FinderCutAvailability {
        guard supportsFinderCut else { return .unsupported }
        guard isTrusted, canPostEvents else { return .needsDeviceControlAccess }
        switch eventTapInstalled {
        case true:
            // The event tap is the runtime authority: on current macOS it is
            // the operation that confirms Device Control can handle Finder X.
            return .ready
        case false:
            return .eventTapUnavailable
        case nil:
            return .needsDeviceControlAccess
        }
    }

    nonisolated private static func systemTrustCheck(prompt: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }
}

@MainActor
final class PasteCoordinator: ObservableObject {
    enum PasteError: LocalizedError {
        case accessibilityPermissionRequired
        case unavailableContent
        case destinationApplicationUnavailable

        var errorDescription: String? {
            switch self {
            case .accessibilityPermissionRequired:
                "Allow Device Control & Data Access in System Settings to paste automatically. The item is already copied and ready to paste manually."
            case .unavailableContent:
                "This clipboard item is no longer available."
            case .destinationApplicationUnavailable:
                "Return to the app where you want to paste, then open Clipboard History again."
            }
        }
    }

    private let historyStore: ClipboardHistoryStore
    private let permissionManager: DeviceControlAuthorization
    private let pasteboard: NSPasteboard
    private let writeSnapshot: (PasteboardSnapshot, NSPasteboard) -> Bool
    weak var panelController: ClipboardPanelController?
    var dismissClipboardUI: (() -> Void)?
    private var destinationApp: NSRunningApplication?
    private let destinationApplicationProvider: () -> NSRunningApplication?
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private let activateApplication: (NSRunningApplication) -> Void
    private let isApplicationActive: (NSRunningApplication) -> Bool
    private let sendPaste: (Bool) -> Void
    var onError: ((PasteError) -> Void)?
    private struct Request {
        let id = UUID()
        let snapshot: PasteboardSnapshot
        let destination: NSRunningApplication?
        let moveInFinder: Bool
    }
    private var pendingRequests: [Request] = []
    private var activeRequestID: UUID?
    var destinationProcessIdentifier: pid_t? { destinationApp?.processIdentifier }

    init(historyStore: ClipboardHistoryStore, permissionManager: DeviceControlAuthorization,
         pasteboard: NSPasteboard = .general,
         writeSnapshot: @escaping (PasteboardSnapshot, NSPasteboard) -> Bool = { snapshot, pasteboard in
             snapshot.restore(to: pasteboard)
         },
         destinationApplicationProvider: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, action in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay) { action() }
         },
         activateApplication: @escaping (NSRunningApplication) -> Void = { $0.activate(options: [.activateIgnoringOtherApps]) },
         isApplicationActive: @escaping (NSRunningApplication) -> Bool = {
             NSWorkspace.shared.frontmostApplication?.processIdentifier == $0.processIdentifier
         },
         sendPaste: @escaping (Bool) -> Void = { PasteCoordinator.sendPasteKeystroke(moveInFinder: $0) }) {
        self.historyStore = historyStore
        self.permissionManager = permissionManager
        self.pasteboard = pasteboard
        self.writeSnapshot = writeSnapshot
        self.destinationApplicationProvider = destinationApplicationProvider
        self.schedule = schedule
        self.activateApplication = activateApplication
        self.isApplicationActive = isApplicationActive
        self.sendPaste = sendPaste
    }

    func rememberDestinationApp() {
        let current = destinationApplicationProvider()
        if current?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            destinationApp = current
        }
    }

    func paste(_ entry: ClipboardEntry) {
        if let dismissClipboardUI { dismissClipboardUI() }
        else { panelController?.hide() }
        guard let snapshot = snapshotToPaste(for: entry) else {
            report(.unavailableContent)
            return
        }
        pendingRequests.append(Request(snapshot: snapshot, destination: destinationApp,
                                       moveInFinder: entry.requiresFinderMove == true && destinationApp?.bundleIdentifier == "com.apple.finder"))
        startNextRequest()
    }

    /// Captures the active app before a global shortcut is handled, then restores and pastes the item.
    func pasteFromCurrentApp(_ entry: ClipboardEntry) {
        rememberDestinationApp()
        paste(entry)
    }

    @discardableResult
    func copyToPasteboard(_ entry: ClipboardEntry) -> Bool {
        // Resolve and validate the complete payload before touching the live
        // clipboard. File and generic entries depend on their saved snapshot.
        guard let targetSnapshot = snapshotToPaste(for: entry) else {
            report(.unavailableContent)
            return false
        }
        return writeSafely(targetSnapshot)
    }

    private func writeSafely(_ targetSnapshot: PasteboardSnapshot) -> Bool {
        let previousSnapshot = PasteboardSnapshot.capture(from: pasteboard)
        guard writeSnapshot(targetSnapshot, pasteboard) else {
            // NSPasteboard writes replace their contents before reporting a
            // failure. Best-effort rollback prevents a bad saved item from
            // leaving the user with an unexpectedly empty clipboard.
            if let previousSnapshot { _ = writeSnapshot(previousSnapshot, pasteboard) }
            report(.unavailableContent)
            return false
        }

        historyStore.markPasteboardChangeIgnored(changeCount: pasteboard.changeCount)
        return true
    }

    private func snapshotToPaste(for entry: ClipboardEntry) -> PasteboardSnapshot? {
        if let snapshot = historyStore.snapshot(for: entry) { return snapshot }
        switch entry.kind {
        case .text:
            guard let text = entry.text else { return nil }
            return PasteboardSnapshot(items: [[PasteboardRepresentation(
                type: NSPasteboard.PasteboardType.string.rawValue, data: Data(text.utf8)
            )]], fileURLs: [])
        case .image:
            guard let imageData = historyStore.imageData(for: entry), NSImage(data: imageData) != nil else { return nil }
            return PasteboardSnapshot(items: [[PasteboardRepresentation(
                type: NSPasteboard.PasteboardType.png.rawValue, data: imageData
            )]], fileURLs: [])
        case .files, .generic:
            return nil
        }
    }

    func openDeviceControlSettings() {
        permissionManager.openSettings()
    }

    func cancelPendingPastes() {
        pendingRequests.removeAll()
        activeRequestID = nil
    }

    private func report(_ error: PasteError) {
        if let onError { onError(error) }
        else { panelController?.showPasteError(error) }
    }

    private func startNextRequest() {
        guard activeRequestID == nil, !pendingRequests.isEmpty else { return }
        let request = pendingRequests.removeFirst()
        activeRequestID = request.id
        permissionManager.refresh()
        guard permissionManager.canPostEvents else {
            // Preserve the existing fallback: leave the selected content ready
            // for a manual paste when macOS does not allow event posting.
            if writeSafely(request.snapshot) { report(.accessibilityPermissionRequired) }
            finish(request)
            return
        }
        guard request.destination != nil else {
            report(.destinationApplicationUnavailable)
            finish(request)
            return
        }
        activateAndPaste(request)
    }

    private func finish(_ request: Request) {
        guard activeRequestID == request.id else { return }
        activeRequestID = nil
        startNextRequest()
    }

    private func activateAndPaste(_ request: Request, attemptsRemaining: Int = 8) {
        guard activeRequestID == request.id, let destination = request.destination else { return }
        activateApplication(destination)
        schedule(0.10) { [weak self] in
            guard let self, self.activeRequestID == request.id else { return }
            guard self.isApplicationActive(destination) else {
                guard attemptsRemaining > 0 else {
                    self.report(.destinationApplicationUnavailable)
                    self.finish(request)
                    return
                }
                self.activateAndPaste(request, attemptsRemaining: attemptsRemaining - 1)
                return
            }
            self.permissionManager.refresh()
            guard self.permissionManager.canPostEvents else {
                if self.writeSafely(request.snapshot) { self.report(.accessibilityPermissionRequired) }
                self.finish(request)
                return
            }
            guard self.writeSafely(request.snapshot) else { self.finish(request); return }
            self.sendPaste(request.moveInFinder)
            self.schedule(0.15) { [weak self] in self?.finish(request) }
        }
    }

    nonisolated private static func sendPasteKeystroke(moveInFinder: Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        let flags: CGEventFlags = moveInFinder ? [.maskCommand, .maskAlternate] : .maskCommand
        keyDown?.flags = flags
        keyUp?.flags = flags
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }
}

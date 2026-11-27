import AppKit
import ApplicationServices
import Combine
import Carbon
import Foundation

@MainActor
final class CutTrackingSettings: ObservableObject {
    private static let defaultsKey = "trackCommandXCuts"
    private let defaults: UserDefaults

    @Published var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.defaultsKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.defaultsKey) == nil {
            isEnabled = true
        } else {
            isEnabled = defaults.bool(forKey: Self.defaultsKey)
        }
    }
}

/// Tracks the one Finder clipboard payload that should be pasted as a move.
struct FinderCutSession {
    private(set) var pasteboardChangeCount: Int?

    var isArmed: Bool { pasteboardChangeCount != nil }

    mutating func arm(pasteboardChangeCount: Int) {
        self.pasteboardChangeCount = pasteboardChangeCount
    }

    mutating func consumePasteIfCurrent(pasteboardChangeCount: Int) -> Bool {
        guard self.pasteboardChangeCount == pasteboardChangeCount else {
            self.pasteboardChangeCount = nil
            return false
        }
        self.pasteboardChangeCount = nil
        return true
    }

    mutating func cancel() {
        pasteboardChangeCount = nil
    }
}

enum FinderCutFeedback {
    static func shouldShowReadyHUD(requiresFinderMove: Bool) -> Bool {
        requiresFinderMove
    }
}

/// A Finder copy requested after consuming Command-X. It keeps normal
/// clipboard changes separate so the ready HUD is only shown for real files.
struct FinderCutTransaction {
    let originalPasteboardChangeCount: Int
    let expiresAt: Date

    func accepts(pasteboardChangeCount: Int, now: Date = .now) -> Bool {
        pasteboardChangeCount != originalPasteboardChangeCount && now <= expiresAt
    }

    var hasExpired: Bool { Date.now > expiresAt }
}

/// Observes native cuts in other apps and turns Finder's unsupported Command-X
/// into a Finder copy followed by an Option-Command-V move.
protocol CutTrackingListening: AnyObject {
    @discardableResult func start() -> Bool
    func stop()
    func armFinderMove(pasteboardChangeCount: Int)
    func cancelFinderMove()
}

private final class CutTrackingMonitor: CutTrackingListening {
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var finderHotkeyHandler: EventHandlerRef?
    private var finderCutHotkey: EventHotKeyRef?
    private var finderPasteHotkey: EventHotKeyRef?
    private var activationObserver: NSObjectProtocol?
    private var usesFinderHotkeys = false
    private let onNativeCut: () -> Void
    private let onFinderCut: () -> Void
    private let onFinderPaste: () -> Void
    private let onFinderNormalPaste: () -> Void
    private let onForwardNativeCut: () -> Void
    private let onAvailabilityChanged: (Bool) -> Void
    private let canPerformFinderMove: () -> Bool
    private var finderCutSession = FinderCutSession()

    private static let finderHotkeySignature: OSType = 0x46435848
    private static let cutHotkeyID: UInt32 = 1
    private static let pasteHotkeyID: UInt32 = 2

    init(
        onNativeCut: @escaping () -> Void,
        onFinderCut: @escaping () -> Void,
        onFinderPaste: @escaping () -> Void,
        onFinderNormalPaste: @escaping () -> Void,
        onForwardNativeCut: @escaping () -> Void,
        onAvailabilityChanged: @escaping (Bool) -> Void,
        canPerformFinderMove: @escaping () -> Bool
    ) {
        self.onNativeCut = onNativeCut
        self.onFinderCut = onFinderCut
        self.onFinderPaste = onFinderPaste
        self.onFinderNormalPaste = onFinderNormalPaste
        self.onForwardNativeCut = onForwardNativeCut
        self.onAvailabilityChanged = onAvailabilityChanged
        self.canPerformFinderMove = canPerformFinderMove
    }

    @discardableResult
    func start() -> Bool {
        if eventTap != nil || usesFinderHotkeys { return true }
        // The active tap needs listening access, which is distinct from the
        // permission used to post keys. Finder can use registered hotkeys when
        // macOS has not granted that additional capability.
        if CGPreflightListenEventAccess(), installEventTap() { return true }
        return installFinderHotkeys()
    }

    func stop() {
        finderCutSession.cancel()
        if let eventTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), eventTapSource, .commonModes)
            self.eventTapSource = nil
        }
        eventTap = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        unregisterFinderHotkeys()
        if let finderHotkeyHandler {
            RemoveEventHandler(finderHotkeyHandler)
            self.finderHotkeyHandler = nil
        }
        usesFinderHotkeys = false
    }

    private func installEventTap() -> Bool {
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        guard let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.eventTapCallback,
            userInfo: pointer
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.eventTap = eventTap
        eventTapSource = source
        CGEvent.tapEnable(tap: eventTap, enable: true)
        return true
    }

    private static let finderHotkeyCallback: EventHandlerUPP = { _, event, userInfo in
        guard let event, let userInfo else { return OSStatus(eventNotHandledErr) }
        let monitor = Unmanaged<CutTrackingMonitor>.fromOpaque(userInfo).takeUnretainedValue()
        var identifier = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &identifier
        )
        guard status == noErr, identifier.signature == finderHotkeySignature else { return OSStatus(eventNotHandledErr) }
        return monitor.handleFinderHotkey(identifier.id)
    }

    private func installFinderHotkeys() -> Bool {
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        guard InstallEventHandler(
            GetApplicationEventTarget(),
            Self.finderHotkeyCallback,
            1,
            &eventType,
            pointer,
            &finderHotkeyHandler
        ) == noErr else { return false }

        // Verify that macOS accepts Command-X before reporting the fallback as
        // ready. It is held only while Finder is the frontmost app.
        var reference: EventHotKeyRef?
        let identifier = EventHotKeyID(signature: Self.finderHotkeySignature, id: Self.cutHotkeyID)
        guard RegisterEventHotKey(UInt32(kVK_ANSI_X), UInt32(cmdKey), identifier,
                                  GetApplicationEventTarget(), 0, &reference) == noErr,
              let reference else {
            if let finderHotkeyHandler { RemoveEventHandler(finderHotkeyHandler) }
            finderHotkeyHandler = nil
            return false
        }
        finderCutHotkey = reference
        usesFinderHotkeys = true
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshFinderHotkeys()
        }
        refreshFinderHotkeys()
        return true
    }

    private func refreshFinderHotkeys() {
        guard usesFinderHotkeys else { return }
        guard Self.isFinderFrontmost() else {
            unregisterFinderHotkeys()
            return
        }
        if finderCutHotkey == nil {
            var reference: EventHotKeyRef?
            let identifier = EventHotKeyID(signature: Self.finderHotkeySignature, id: Self.cutHotkeyID)
            let status = RegisterEventHotKey(UInt32(kVK_ANSI_X), UInt32(cmdKey), identifier,
                                             GetApplicationEventTarget(), 0, &reference)
            guard status == noErr, let reference else {
                onAvailabilityChanged(false)
                return
            }
            finderCutHotkey = reference
            onAvailabilityChanged(true)
        }
        updateFinderPasteHotkey()
    }

    private func updateFinderPasteHotkey() {
        guard usesFinderHotkeys, Self.isFinderFrontmost(), finderCutSession.isArmed else {
            if let finderPasteHotkey { UnregisterEventHotKey(finderPasteHotkey) }
            finderPasteHotkey = nil
            return
        }
        guard finderPasteHotkey == nil else { return }
        var reference: EventHotKeyRef?
        let identifier = EventHotKeyID(signature: Self.finderHotkeySignature, id: Self.pasteHotkeyID)
        if RegisterEventHotKey(UInt32(kVK_ANSI_V), UInt32(cmdKey), identifier,
                               GetApplicationEventTarget(), 0, &reference) == noErr {
            finderPasteHotkey = reference
        }
    }

    private func unregisterFinderHotkeys() {
        if let finderCutHotkey { UnregisterEventHotKey(finderCutHotkey) }
        if let finderPasteHotkey { UnregisterEventHotKey(finderPasteHotkey) }
        finderCutHotkey = nil
        finderPasteHotkey = nil
    }

    private func handleFinderHotkey(_ identifier: UInt32) -> OSStatus {
        guard Self.isFinderFrontmost() else {
            unregisterFinderHotkeys()
            if identifier == Self.cutHotkeyID { onForwardNativeCut() }
            if identifier == Self.pasteHotkeyID { onFinderNormalPaste() }
            return noErr
        }
        switch identifier {
        case Self.cutHotkeyID:
            onFinderCut()
            return noErr
        case Self.pasteHotkeyID:
            let shouldMove = finderCutSession.consumePasteIfCurrent(
                pasteboardChangeCount: NSPasteboard.general.changeCount
            )
            updateFinderPasteHotkey()
            if shouldMove { onFinderPaste() } else { onFinderNormalPaste() }
            return noErr
        default:
            return OSStatus(eventNotHandledErr)
        }
    }

    func armFinderMove(pasteboardChangeCount: Int) {
        finderCutSession.arm(pasteboardChangeCount: pasteboardChangeCount)
        updateFinderPasteHotkey()
    }

    func cancelFinderMove() {
        finderCutSession.cancel()
        updateFinderPasteHotkey()
    }

    private func shouldConsumeKeyDown(_ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
              Self.hasOnlyCommandModifier(event.flags) else { return false }

        switch event.getIntegerValueField(.keyboardEventKeycode) {
        case Int64(kVK_ANSI_X):
            guard Self.isFinderFrontmost(), canPerformFinderMove() else {
                onNativeCut()
                return false
            }
            onFinderCut()
            return true

        case Int64(kVK_ANSI_V):
            guard Self.isFinderFrontmost(), canPerformFinderMove(),
                  finderCutSession.consumePasteIfCurrent(pasteboardChangeCount: NSPasteboard.general.changeCount) else {
                return false
            }
            onFinderPaste()
            return true

        default:
            return false
        }
    }

    private static func hasOnlyCommandModifier(_ flags: CGEventFlags) -> Bool {
        let shortcutModifiers = flags.intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl])
        return shortcutModifiers == .maskCommand
    }

    private static func isFinderFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let monitor = Unmanaged<CutTrackingMonitor>.fromOpaque(userInfo).takeUnretainedValue()
        switch type {
        case .keyDown:
            if monitor.shouldConsumeKeyDown(event) {
                return nil
            }
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let eventTap = monitor.eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }
}

@MainActor
final class PasteboardMonitor {
    private let historyStore: ClipboardHistoryStore
    private let pasteboard: NSPasteboard
    private let cutTrackingSettings: CutTrackingSettings
    private let permissionManager: DeviceControlAuthorization
    private let onFinderCutReady: () -> Void
    private lazy var cutTrackingMonitor: any CutTrackingListening = CutTrackingMonitor(
        onNativeCut: { [weak self] in
            Task { @MainActor in self?.didReceiveNativeCutKeystroke() }
        },
        onFinderCut: { [weak self] in
            Task { @MainActor in self?.didReceiveFinderCutKeystroke() }
        },
        onFinderPaste: {
            Task { @MainActor in Self.sendFinderMovePasteKeystroke() }
        },
        onFinderNormalPaste: {
            Task { @MainActor in Self.sendNormalPasteKeystroke() }
        },
        onForwardNativeCut: { [weak self] in
            Task { @MainActor in
                self?.didReceiveNativeCutKeystroke()
                Self.sendNativeCutKeystroke()
            }
        },
        onAvailabilityChanged: { [weak self] available in
            Task { @MainActor in self?.permissionManager.reportEventTapInstallation(available) }
        },
        canPerformFinderMove: { [weak self] in self?.permissionManager.canPerformFinderCut ?? false }
    )
    private var timer: Timer?
    private var lastChangeCount: Int
    private var mostRecentNativeCutDate: Date?
    private var pendingFinderCut: FinderCutTransaction?
    private var permissionCancellable: AnyCancellable?
    private var authorizationCancellable: AnyCancellable?
    private var keyboardCaptureCancellable: AnyCancellable?
    private var cutSettingCancellable: AnyCancellable?

    init(
        historyStore: ClipboardHistoryStore,
        pasteboard: NSPasteboard = .general,
        cutTrackingSettings: CutTrackingSettings,
        permissionManager: DeviceControlAuthorization,
        cutTrackingMonitor: (any CutTrackingListening)? = nil,
        onFinderCutReady: @escaping () -> Void = {}
    ) {
        self.historyStore = historyStore
        self.pasteboard = pasteboard
        self.cutTrackingSettings = cutTrackingSettings
        self.permissionManager = permissionManager
        self.onFinderCutReady = onFinderCutReady
        lastChangeCount = pasteboard.changeCount
        if let cutTrackingMonitor { self.cutTrackingMonitor = cutTrackingMonitor }
        permissionCancellable = permissionManager.$isTrusted
            .sink { [weak self] trusted in self?.updateCutTrackingMonitor(isTrusted: trusted) }
        authorizationCancellable = permissionManager.$authorizationRevision
            .dropFirst()
            .sink { [weak self] _ in self?.updateCutTrackingMonitor() }
        keyboardCaptureCancellable = permissionManager.$isKeyboardCaptureAllowed
            .sink { [weak self] _ in self?.updateCutTrackingMonitor() }
        cutSettingCancellable = cutTrackingSettings.$isEnabled
            .sink { [weak self] enabled in self?.updateCutTrackingMonitor(isEnabled: enabled) }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.captureIfNeeded()
            }
        }
        updateCutTrackingMonitor()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pendingFinderCut = nil
        mostRecentNativeCutDate = nil
        cutTrackingMonitor.stop()
    }

    private func captureIfNeeded() {
        if pendingFinderCut?.hasExpired == true {
            pendingFinderCut = nil
            cutTrackingMonitor.cancelFinderMove()
        }
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount

        if historyStore.consumeIgnoredPasteboardChange(changeCount: lastChangeCount) {
            pendingFinderCut = nil
            cutTrackingMonitor.cancelFinderMove()
            return
        }

        guard let snapshot = PasteboardSnapshot.capture(from: pasteboard) else {
            pendingFinderCut = nil
            cutTrackingMonitor.cancelFinderMove()
            return
        }

        if let transaction = pendingFinderCut {
            pendingFinderCut = nil
            guard transaction.accepts(pasteboardChangeCount: pasteboard.changeCount), !snapshot.fileURLs.isEmpty else {
                cutTrackingMonitor.cancelFinderMove()
                historyStore.add(.pasteboard(snapshot, .copy))
                return
            }
            historyStore.add(.pasteboard(snapshot, .cut, requiresFinderMove: true))
            cutTrackingMonitor.armFinderMove(pasteboardChangeCount: pasteboard.changeCount)
            if FinderCutFeedback.shouldShowReadyHUD(requiresFinderMove: true) {
                onFinderCutReady()
            }
            return
        }

        let isCut = mostRecentNativeCutDate.map { Date.now.timeIntervalSince($0) < 2 } ?? false
        mostRecentNativeCutDate = nil
        if isCut, !cutTrackingSettings.isEnabled { return }
        historyStore.add(.pasteboard(snapshot, isCut ? .cut : .copy))
        cutTrackingMonitor.cancelFinderMove()
    }

    private func didReceiveNativeCutKeystroke() {
        mostRecentNativeCutDate = .now
    }

    private func didReceiveFinderCutKeystroke() {
        guard cutTrackingSettings.isEnabled, permissionManager.canPerformFinderCut else { return }

        // Finder has no native Command-X command for files. The keyboard
        // handler consumes that invalid command, then copies the selection so
        // it can be replayed as Option-Command-V on the next Finder paste.
        pendingFinderCut = FinderCutTransaction(
            originalPasteboardChangeCount: pasteboard.changeCount,
            expiresAt: .now.addingTimeInterval(1.25)
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self,
                  self.pendingFinderCut != nil,
                  NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return }
            Self.sendCopyKeystroke()
        }
    }

    private func updateCutTrackingMonitor(isEnabled: Bool? = nil, isTrusted: Bool? = nil) {
        // @Published sends from willSet, before the stored property changes.
        // Use the delivered value when reacting to a toggle or permission edit.
        let enabled = isEnabled ?? cutTrackingSettings.isEnabled
        let trusted = isTrusted ?? permissionManager.isTrusted
        guard timer != nil, enabled,
              permissionManager.supportsFinderCut, trusted else {
            pendingFinderCut = nil
            mostRecentNativeCutDate = nil
            cutTrackingMonitor.stop()
            return
        }
        permissionManager.reportEventTapInstallation(cutTrackingMonitor.start())
    }

    private static func sendCopyKeystroke() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    private static func sendFinderMovePasteKeystroke() {
        sendKeystroke(CGKeyCode(kVK_ANSI_V), flags: [.maskCommand, .maskAlternate])
    }

    private static func sendNormalPasteKeystroke() {
        sendKeystroke(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
    }

    private static func sendNativeCutKeystroke() {
        sendKeystroke(CGKeyCode(kVK_ANSI_X), flags: .maskCommand)
    }

    private static func sendKeystroke(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        keyDown?.flags = flags
        keyUp?.flags = flags
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }
}

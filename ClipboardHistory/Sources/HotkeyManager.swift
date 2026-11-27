import Carbon
import Combine
import Foundation

struct KeyboardShortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let optionV = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(optionKey))
    static let command1 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(cmdKey))
    static let command2 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey))
    static let command3 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(cmdKey))
    static let command4 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey))
    static let command5 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_5), modifiers: UInt32(cmdKey))
    static let option1 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(optionKey))
    static let option2 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(optionKey))
    static let option3 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(optionKey))
    static let option4 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(optionKey))
    static let option5 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_5), modifiers: UInt32(optionKey))
    static let commandShift3 = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(cmdKey | shiftKey))
    static let optionShiftS = KeyboardShortcut(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(optionKey | shiftKey))

    var displayString: String {
        var result = ""
        if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        return result + Self.keyName(for: keyCode)
    }

    private static func keyName(for keyCode: UInt32) -> String {
        let names: [UInt32: String] = [
            UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C",
            UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F",
            UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I",
            UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
            UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
            UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R",
            UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U",
            UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
            UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
            UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3",
            UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5",
            UInt32(kVK_Space): "Space", UInt32(kVK_Return): "↩"
        ]
        return names[keyCode] ?? "Key \(keyCode)"
    }
}

enum ShortcutAction: UInt32, CaseIterable, Codable {
    case clipboardHistory = 731
    case fullScreenScreenshot = 732
    case areaScreenshot = 733
    case quickPaste1 = 734
    case quickPaste2 = 735
    case quickPaste3 = 736
    case quickPaste4 = 737
    case quickPaste5 = 738
    case optionQuickPaste1 = 739
    case optionQuickPaste2 = 740
    case optionQuickPaste3 = 741
    case optionQuickPaste4 = 742
    case optionQuickPaste5 = 743

    var quickPasteSlot: Int? {
        switch self {
        case .quickPaste1, .optionQuickPaste1: 1
        case .quickPaste2, .optionQuickPaste2: 2
        case .quickPaste3, .optionQuickPaste3: 3
        case .quickPaste4, .optionQuickPaste4: 4
        case .quickPaste5, .optionQuickPaste5: 5
        default: nil
        }
    }

    var isQuickPaste: Bool {
        quickPasteSlot != nil
    }

    var isOptionQuickPaste: Bool {
        switch self {
        case .optionQuickPaste1, .optionQuickPaste2, .optionQuickPaste3, .optionQuickPaste4, .optionQuickPaste5:
            true
        default:
            false
        }
    }

    var isScreenshot: Bool {
        self == .fullScreenScreenshot || self == .areaScreenshot
    }
}

struct ShortcutConfiguration: Codable, Equatable {
    var clipboardHistory: KeyboardShortcut = .optionV
    var fullScreenScreenshot: KeyboardShortcut = .commandShift3
    var areaScreenshot: KeyboardShortcut = .optionShiftS
    var quickPasteEnabled = true
    var optionQuickPasteEnabled = true

    private enum CodingKeys: String, CodingKey {
        case clipboardHistory
        case fullScreenScreenshot
        case areaScreenshot
        case quickPasteEnabled
        case optionQuickPasteEnabled
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        clipboardHistory = try container.decodeIfPresent(KeyboardShortcut.self, forKey: .clipboardHistory) ?? .optionV
        fullScreenScreenshot = try container.decodeIfPresent(KeyboardShortcut.self, forKey: .fullScreenScreenshot) ?? .commandShift3
        areaScreenshot = try container.decodeIfPresent(KeyboardShortcut.self, forKey: .areaScreenshot) ?? .optionShiftS
        quickPasteEnabled = try container.decodeIfPresent(Bool.self, forKey: .quickPasteEnabled) ?? true
        optionQuickPasteEnabled = try container.decodeIfPresent(Bool.self, forKey: .optionQuickPasteEnabled) ?? true
    }

    func shortcut(for action: ShortcutAction) -> KeyboardShortcut {
        switch action {
        case .clipboardHistory: clipboardHistory
        case .fullScreenScreenshot: fullScreenScreenshot
        case .areaScreenshot: areaScreenshot
        case .quickPaste1: .command1
        case .quickPaste2: .command2
        case .quickPaste3: .command3
        case .quickPaste4: .command4
        case .quickPaste5: .command5
        case .optionQuickPaste1: .option1
        case .optionQuickPaste2: .option2
        case .optionQuickPaste3: .option3
        case .optionQuickPaste4: .option4
        case .optionQuickPaste5: .option5
        }
    }

    mutating func set(_ shortcut: KeyboardShortcut, for action: ShortcutAction) {
        switch action {
        case .clipboardHistory: clipboardHistory = shortcut
        case .fullScreenScreenshot: fullScreenScreenshot = shortcut
        case .areaScreenshot: areaScreenshot = shortcut
        case .quickPaste1, .quickPaste2, .quickPaste3, .quickPaste4, .quickPaste5,
             .optionQuickPaste1, .optionQuickPaste2, .optionQuickPaste3, .optionQuickPaste4, .optionQuickPaste5:
            break
        }
    }
}

@MainActor
final class ShortcutStore: ObservableObject {
    @Published private(set) var configuration: ShortcutConfiguration {
        didSet { save() }
    }
    @Published private(set) var conflictMessage: String?

    private static let storageKey = "shortcutConfiguration"
    private static let legacyClipboardStorageKey = "globalShortcut"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(ShortcutConfiguration.self, from: data) {
            configuration = saved
        } else {
            var migrated = ShortcutConfiguration()
            if let data = defaults.data(forKey: Self.legacyClipboardStorageKey),
               let legacyShortcut = try? JSONDecoder().decode(KeyboardShortcut.self, from: data) {
                migrated.clipboardHistory = legacyShortcut
            }
            configuration = migrated
            if let data = try? JSONEncoder().encode(migrated) {
                defaults.set(data, forKey: Self.storageKey)
            }
        }
    }

    func shortcut(for action: ShortcutAction) -> KeyboardShortcut {
        configuration.shortcut(for: action)
    }

    var isQuickPasteEnabled: Bool {
        configuration.quickPasteEnabled
    }

    var isOptionQuickPasteEnabled: Bool {
        configuration.optionQuickPasteEnabled
    }

    @discardableResult
    func setQuickPasteEnabled(_ enabled: Bool) -> Bool {
        guard configuration.quickPasteEnabled != enabled else { return true }
        if enabled, let conflict = quickPasteConflict(option: false) {
            conflictMessage = "Cannot enable Command 1–5 Quick Paste: \(conflict.shortcut.displayString) is assigned to \(displayName(for: conflict.action)). Change that shortcut first."
            return false
        }
        var updated = configuration
        updated.quickPasteEnabled = enabled
        configuration = updated
        conflictMessage = nil
        return true
    }

    @discardableResult
    func setOptionQuickPasteEnabled(_ enabled: Bool) -> Bool {
        guard configuration.optionQuickPasteEnabled != enabled else { return true }
        if enabled, let conflict = quickPasteConflict(option: true) {
            conflictMessage = "Cannot enable Option 1–5 Quick Paste: \(conflict.shortcut.displayString) is assigned to \(displayName(for: conflict.action)). Change that shortcut first."
            return false
        }
        var updated = configuration
        updated.optionQuickPasteEnabled = enabled
        configuration = updated
        conflictMessage = nil
        return true
    }

    @discardableResult
    func update(_ shortcut: KeyboardShortcut, for action: ShortcutAction) -> Bool {
        let hasDuplicate = ShortcutAction.allCases.contains {
            $0 != action && isEnabled($0, in: configuration) && configuration.shortcut(for: $0) == shortcut
        }
        guard !hasDuplicate else {
            conflictMessage = "Each action needs a different shortcut."
            return false
        }
        conflictMessage = nil
        configuration.set(shortcut, for: action)
        return true
    }

    private func quickPasteConflict(option: Bool) -> (action: ShortcutAction, shortcut: KeyboardShortcut)? {
        let candidateActions = ShortcutAction.allCases.filter { $0.isOptionQuickPaste == option && $0.isQuickPaste }
        for candidate in candidateActions {
            let shortcut = configuration.shortcut(for: candidate)
            if let conflict = ShortcutAction.allCases.first(where: {
                $0 != candidate && isEnabled($0, in: configuration) && configuration.shortcut(for: $0) == shortcut
            }) {
                return (conflict, shortcut)
            }
        }
        return nil
    }

    private func isEnabled(_ action: ShortcutAction, in configuration: ShortcutConfiguration) -> Bool {
        guard action.isQuickPaste else { return true }
        return action.isOptionQuickPaste ? configuration.optionQuickPasteEnabled : configuration.quickPasteEnabled
    }

    private func displayName(for action: ShortcutAction) -> String {
        switch action {
        case .clipboardHistory: "Open Clipboard History"
        case .fullScreenScreenshot: "Capture Full Screen"
        case .areaScreenshot: "Capture Area"
        case .quickPaste1, .quickPaste2, .quickPaste3, .quickPaste4, .quickPaste5:
            "Command Quick Paste"
        case .optionQuickPaste1, .optionQuickPaste2, .optionQuickPaste3, .optionQuickPaste4, .optionQuickPaste5:
            "Option Quick Paste"
        }
    }

    func resetToDefaults() {
        conflictMessage = nil
        configuration = ShortcutConfiguration()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(configuration) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

private var hotkeyHandler: ((UInt32) -> Void)?

let clipboardHotkeySignature: OSType = 0x434C4950

let clipboardHotkeyCallback: EventHandlerUPP = { _, event, _ in
    guard let event else { return OSStatus(eventNotHandledErr) }
    var identifier = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
    // Finder's cut handler shares this event target. Leave its events in the
    // handler chain instead of silently consuming an unrecognized action.
    guard status == noErr,
          identifier.signature == clipboardHotkeySignature,
          ShortcutAction(rawValue: identifier.id) != nil else {
        return OSStatus(eventNotHandledErr)
    }
    hotkeyHandler?(identifier.id)
    return noErr
}

@MainActor
protocol HotkeyRegistrationDriver: AnyObject {
    func install(_ handler: @escaping (UInt32) -> Void) -> Bool
    func register(_ shortcut: KeyboardShortcut, action: ShortcutAction) -> Bool
    func unregister()
    func stop()
}

@MainActor
final class SystemHotkeyRegistration: HotkeyRegistrationDriver {
    private var hotkeyRefs: [ShortcutAction: EventHotKeyRef] = [:]
    private var eventHandlerRef: EventHandlerRef?

    func install(_ handler: @escaping (UInt32) -> Void) -> Bool {
        hotkeyHandler = handler
        if eventHandlerRef != nil { return true }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), clipboardHotkeyCallback, 1, &eventType, nil, &eventHandlerRef) == noErr
    }

    func register(_ shortcut: KeyboardShortcut, action: ShortcutAction) -> Bool {
        let identifier = EventHotKeyID(signature: clipboardHotkeySignature, id: action.rawValue)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, identifier, GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else {
            NSLog("Could not register %@ (%d)", shortcut.displayString, status)
            return false
        }
        hotkeyRefs[action] = reference
        return true
    }

    func unregister() {
        hotkeyRefs.values.forEach { _ = UnregisterEventHotKey($0) }
        hotkeyRefs.removeAll()
    }

    func stop() {
        unregister()
        if let eventHandlerRef { RemoveEventHandler(eventHandlerRef) }
        eventHandlerRef = nil
    }
}

@MainActor
final class HotkeyManager {
    private let registrationDriver: any HotkeyRegistrationDriver
    private let registrationStatus: ([String]) -> Void
    private let screenshotInterceptor: ScreenshotShortcutInterceptor
    private let handler: (ShortcutAction) -> Void
    private var configuration: ShortcutConfiguration

    init(configuration: ShortcutConfiguration,
         hasEventAccess: @escaping () -> Bool = { CGPreflightPostEventAccess() },
         panelsVisible: @escaping () -> Bool = { false },
         dismissPanels: @escaping () -> Void = {},
         screenshotStatus: @escaping (String?) -> Void = { _ in },
         registrationDriver: (any HotkeyRegistrationDriver)? = nil,
         registrationStatus: @escaping ([String]) -> Void = { _ in },
         handler: @escaping (ShortcutAction) -> Void) {
        self.handler = handler
        self.configuration = configuration
        self.registrationDriver = registrationDriver ?? SystemHotkeyRegistration()
        self.registrationStatus = registrationStatus
        screenshotInterceptor = ScreenshotShortcutInterceptor(
            hasEventAccess: hasEventAccess, panelsVisible: panelsVisible,
            dismissPanels: dismissPanels, statusChanged: screenshotStatus, handler: handler)
        register(configuration: configuration)
    }

    deinit {
        MainActor.assumeIsolated { registrationDriver.stop() }
    }

    func register(configuration: ShortcutConfiguration) {
        unregister()
        self.configuration = configuration
        screenshotInterceptor.register(configuration: configuration)
        let handlerReady = registrationDriver.install { [weak self] identifier in
            guard let action = ShortcutAction(rawValue: identifier) else { return }
            DispatchQueue.main.async { self?.handler(action) }
        }
        var issues: [String] = []
        for action in ShortcutAction.allCases {
            if action.isQuickPaste {
                guard action.isOptionQuickPaste ? configuration.optionQuickPasteEnabled : configuration.quickPasteEnabled else { continue }
            }
            let shortcut = configuration.shortcut(for: action)
            // Reserved native screenshot combinations need an event tap. Carbon
            // registration is not a working fallback when that tap is unavailable.
            if action.isScreenshot && ScreenshotShortcutInterceptor.requiresSystemInterception(shortcut) { continue }
            if !handlerReady {
                issues.append("\(shortcut.displayString) could not start because keyboard shortcuts are unavailable. Retry Shortcuts to try again.")
            } else if !registrationDriver.register(shortcut, action: action) {
                issues.append("\(shortcut.displayString) could not start. Another app may be using it. Change the shortcut or retry.")
            }
        }
        registrationStatus(issues)
    }

    func recoverScreenshotInterception() {
        screenshotInterceptor.recover(configuration: configuration)
    }

    func unregister() {
        registrationDriver.unregister()
        screenshotInterceptor.unregister()
    }
}

protocol ScreenshotEventTapDriver: AnyObject {
    var isEnabled: Bool { get }
    func start(_ callback: @escaping (CGEventType, CGEvent) -> Bool) -> Bool
    func enable()
    func stop()
}

final class SystemScreenshotEventTap: ScreenshotEventTapDriver {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var callback: ((CGEventType, CGEvent) -> Bool)?
    var isEnabled: Bool { eventTap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    func start(_ callback: @escaping (CGEventType, CGEvent) -> Bool) -> Bool {
        stop()
        self.callback = callback
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << CGEventType.keyDown.rawValue,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let driver = Unmanaged<SystemScreenshotEventTap>.fromOpaque(context).takeUnretainedValue()
                return driver.callback?(type, event) == true ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            self.callback = nil
            return false
        }
        eventTap = tap
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            stop()
            return false
        }
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        enable()
        if !isEnabled { stop(); return false }
        return true
    }

    func enable() { if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: true) } }

    func stop() {
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        runLoopSource = nil
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
        }
        eventTap = nil
        callback = nil
    }

    deinit { stop() }
}

final class ScreenshotShortcutInterceptor {
    private let handler: (ShortcutAction) -> Void
    private let driver: ScreenshotEventTapDriver
    private let hasEventAccess: () -> Bool
    private let panelsVisible: () -> Bool
    private let dismissPanels: () -> Void
    private let statusChanged: (String?) -> Void
    private(set) var failureMessage: String?
    private var interceptedShortcuts: [ShortcutAction: KeyboardShortcut] = [:]

    init(driver: ScreenshotEventTapDriver = SystemScreenshotEventTap(),
         hasEventAccess: @escaping () -> Bool, panelsVisible: @escaping () -> Bool,
         dismissPanels: @escaping () -> Void, statusChanged: @escaping (String?) -> Void,
         handler: @escaping (ShortcutAction) -> Void) {
        self.driver = driver
        self.hasEventAccess = hasEventAccess
        self.panelsVisible = panelsVisible
        self.dismissPanels = dismissPanels
        self.statusChanged = statusChanged
        self.handler = handler
    }

    deinit {
        unregister()
    }

    @discardableResult
    func register(configuration: ShortcutConfiguration) -> Set<ShortcutAction> {
        unregister()
        let candidates = ShortcutAction.allCases.filter { action in
            guard action.isScreenshot else { return false }
            return Self.requiresSystemInterception(configuration.shortcut(for: action))
        }
        interceptedShortcuts = Dictionary(uniqueKeysWithValues: candidates.map { ($0, configuration.shortcut(for: $0)) })
        guard hasEventAccess() else {
            report("Screenshot keyboard control is not available yet. Enable Clipboard History in Device Control & Data Access; it will retry automatically.")
            return []
        }
        guard driver.start({ [weak self] type, event in self?.handle(type: type, event: event) ?? false }) else {
            report("Screenshot keyboard control could not start. Return to Clipboard History to retry, or restart the app if this continues.")
            return []
        }
        report(nil)
        return Set(candidates)
    }

    func recover(configuration: ShortcutConfiguration) {
        if !hasEventAccess() || !driver.isEnabled { register(configuration: configuration) }
    }

    // The driver runs on the main run loop. Hide synchronously BEFORE returning
    // an unconfigured native event to macOS, without consuming or reposting it.
    func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            driver.enable()
            report(driver.isEnabled ? nil : "Screenshot keyboard control stopped. Return to Clipboard History to retry.")
            return false
        }
        guard type == .keyDown else { return false }
        guard event.getIntegerValueField(.eventSourceUserData) != ScreenshotCoordinator.generatedEventMarker else { return false }
        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let modifiers = event.flags.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        let native = (keyCode == UInt32(kVK_ANSI_3) || keyCode == UInt32(kVK_ANSI_4))
            && (modifiers == [.maskCommand, .maskShift] || modifiers == [.maskCommand, .maskShift, .maskControl])
        guard native else { return false }
        if panelsVisible() { dismissPanels() }
        guard let action = interceptedShortcuts.first(where: {
            $0.value.keyCode == keyCode && Self.cgModifiers(for: $0.value) == modifiers
        })?.key else { return false }
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            // Configured captures generate a Control-modified native event later.
            // Dispatch after leaving the tap callback; that event passes unchanged.
            DispatchQueue.main.async { [weak self] in self?.handler(action) }
        }
        return true
    }

    private func report(_ message: String?) {
        if message != failureMessage, let message { NSLog("%@", message) }
        failureMessage = message
        statusChanged(message)
    }

    func unregister() {
        driver.stop()
        interceptedShortcuts.removeAll()
    }

    static func requiresSystemInterception(_ shortcut: KeyboardShortcut) -> Bool {
        (shortcut.keyCode == UInt32(kVK_ANSI_3) || shortcut.keyCode == UInt32(kVK_ANSI_4))
            && (shortcut.modifiers == UInt32(cmdKey | shiftKey)
                || shortcut.modifiers == UInt32(cmdKey | shiftKey | controlKey))
    }

    fileprivate static func cgModifiers(for shortcut: KeyboardShortcut) -> CGEventFlags {
        var flags: CGEventFlags = []
        if shortcut.modifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        if shortcut.modifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if shortcut.modifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        if shortcut.modifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        return flags
    }
}

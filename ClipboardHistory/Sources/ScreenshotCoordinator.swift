import ApplicationServices
import AppKit
import Carbon

@MainActor
final class ScreenshotCoordinator {
    // Do not intercept our own native clipboard-capture event as a configured
    // screenshot shortcut (including when that shortcut itself uses Control).
    nonisolated static let generatedEventMarker: Int64 = 0x434C49505353
    enum Mode {
        case fullScreen
        case area

        var keyCode: CGKeyCode {
            switch self {
            case .fullScreen: CGKeyCode(kVK_ANSI_3)
            case .area: CGKeyCode(kVK_ANSI_4)
            }
        }

        var displayName: String {
            switch self {
            case .fullScreen: "full-screen capture"
            case .area: "area capture"
            }
        }
    }

    private let permissionManager: DeviceControlAuthorization
    private let postEvent: (CGEvent) -> Void

    init(permissionManager: DeviceControlAuthorization, postEvent: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.permissionManager = permissionManager
        self.postEvent = postEvent
    }

    func capture(_ mode: Mode) {
        _ = permissionManager.refresh()
        guard permissionManager.canPostEvents else {
            showPermissionMessage(for: mode)
            return
        }

        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: mode.keyCode, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: mode.keyCode, keyDown: false)
        let modifiers: CGEventFlags = [.maskControl, .maskCommand, .maskShift]
        keyDown?.flags = modifiers
        keyUp?.flags = modifiers
        keyDown?.setIntegerValueField(.eventSourceUserData, value: Self.generatedEventMarker)
        keyUp?.setIntegerValueField(.eventSourceUserData, value: Self.generatedEventMarker)
        if let keyDown { postEvent(keyDown) }
        if let keyUp { postEvent(keyUp) }
    }

    private func showPermissionMessage(for mode: Mode) {
        let alert = NSAlert()
        alert.messageText = "Screenshot Shortcut Needs Permission"
        alert.informativeText = "Allow Device Control & Data Access in System Settings to trigger the native \(mode.displayName) shortcut."
        alert.addButton(withTitle: "Open Device Control & Data Access Settings")
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            permissionManager.openSettings()
        }
    }
}

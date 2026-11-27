import AppKit
import Carbon
import SwiftUI

struct SettingsView: View {
    @ObservedObject var environment: AppEnvironment
    @ObservedObject private var permissionManager: DeviceControlAuthorization
    @ObservedObject private var shortcutStore: ShortcutStore
    @ObservedObject private var launchAtLoginController: LaunchAtLoginController
    @ObservedObject private var cutTrackingSettings: CutTrackingSettings
    @State private var recordingAction: ShortcutAction?

    init(environment: AppEnvironment, shortcutStore: ShortcutStore? = nil,
         launchAtLoginController: LaunchAtLoginController? = nil, cutTrackingSettings: CutTrackingSettings? = nil) {
        self.environment = environment
        _permissionManager = ObservedObject(wrappedValue: environment.permissionManager)
        _shortcutStore = ObservedObject(wrappedValue: shortcutStore ?? environment.shortcutStore)
        _launchAtLoginController = ObservedObject(wrappedValue: launchAtLoginController ?? environment.launchAtLoginController)
        _cutTrackingSettings = ObservedObject(wrappedValue: cutTrackingSettings ?? environment.cutTrackingSettings)
    }

    var body: some View {
        Form {
            if let conflictMessage = shortcutStore.conflictMessage {
                Text(conflictMessage)
                    .accessibilityIdentifier("Settings.ShortcutConflict")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Section("Keyboard Shortcuts") {
                ForEach(environment.shortcutRegistrationIssues, id: \.self) { issue in
                    Text(issue).font(.caption).foregroundStyle(.red)
                }
                if !environment.shortcutRegistrationIssues.isEmpty {
                    Button("Retry Shortcuts") { environment.retryShortcuts() }
                }
                shortcutRow("Open clipboard history", action: .clipboardHistory)
                Text("Use at least Option, Command, Control, or Shift with a key.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Quick Paste") {
                Toggle(
                    "Enable Command 1–5 Quick Paste",
                    isOn: Binding(
                        get: { shortcutStore.isQuickPasteEnabled },
                        set: { shortcutStore.setQuickPasteEnabled($0) }
                    )
                )
                .accessibilityIdentifier("Settings.CommandQuickPaste")
                Text("Command 1 pastes the newest item, Command 2 the next item, through Command 5. If that item is not available, Clipboard History opens instead.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle(
                    "Enable Option 1–5 Quick Paste",
                    isOn: Binding(
                        get: { shortcutStore.isOptionQuickPasteEnabled },
                        set: { shortcutStore.setOptionQuickPasteEnabled($0) }
                    )
                )
                .accessibilityIdentifier("Settings.OptionQuickPaste")
                Text("Option 1–5 use the same newest-to-oldest order. Turn either shortcut set off whenever you do not want Clipboard History to reserve it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Screenshots") {
                Text("Both shortcuts use macOS’s built-in capture tool and copy the resulting image to clipboard history.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                shortcutRow("Capture full screen to clipboard", action: .fullScreenScreenshot)
                shortcutRow("Capture area to clipboard", action: .areaScreenshot)
                if let issue = environment.screenshotShortcutIssue {
                    Text(issue).font(.caption).foregroundStyle(.red)
                }
                Button("Reset Shortcuts to Defaults") {
                    ShortcutRecorder.shared.stop()
                    recordingAction = nil
                    shortcutStore.resetToDefaults()
                }
            }

            Section("Cut Tracking") {
                if permissionManager.supportsFinderCut {
                    Toggle("Track Finder Command–X cuts", isOn: $cutTrackingSettings.isEnabled)
                    Text("Saves Finder file and folder cuts. After Command–X, use Command–V in another Finder folder to move the selection.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    switch permissionManager.finderCutAvailability {
                    case .ready:
                        Label("Device Control & Data Access is enabled", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    case .needsDeviceControlAccess:
                        Button("Enable Finder Command–X") {
                            permissionManager.requestFinderCutAccess()
                        }
                        .buttonStyle(.borderedProminent)
                        Text(permissionManager.finderCutAvailability.message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    case .eventTapUnavailable:
                        Text(permissionManager.finderCutAvailability.message)
                            .font(.caption)
                            .foregroundStyle(.red)
                        Button("Try Again") {
                            permissionManager.requestFinderCutAccess()
                        }
                    case .unsupported:
                        Text(permissionManager.finderCutAvailability.message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Finder Command–X is available on macOS versions with Device Control & Data Access. Regular clipboard history continues to work on this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Startup") {
                Toggle(
                    "Launch Clipboard History at login",
                    isOn: Binding(
                        get: { launchAtLoginController.isEnabled },
                        set: { launchAtLoginController.setEnabled($0) }
                    )
                )
                if let errorMessage = launchAtLoginController.errorMessage {
                    Text(errorMessage)
                        .accessibilityIdentifier("Settings.LoginStartupError")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button("Retry Login Startup") {
                        launchAtLoginController.retry()
                    }
                }
            }

            Section("Privacy") {
                Text("Clipboard history stays only on this Mac. Use Clear All in the clipboard panel to permanently remove saved entries.")
                    .foregroundStyle(.secondary)
            }

            Section("Automatic Paste") {
                Text("Choosing an item pastes it into the app you were using. macOS may ask you to allow Device Control & Data Access the first time.")
                    .foregroundStyle(.secondary)
                Button("Open Device Control & Data Access Settings") {
                    environment.pasteCoordinator.openDeviceControlSettings()
                }
            }
        }
        .formStyle(.grouped)
        .padding(20)
        .frame(width: 500)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissionManager.refresh()
            launchAtLoginController.refreshStatus()
        }
        .onAppear {
            launchAtLoginController.refreshStatus()
        }
        .onDisappear {
            ShortcutRecorder.shared.stop()
        }
    }

    private func shortcutRow(_ label: String, action: ShortcutAction) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(shortcutStore.shortcut(for: action).displayString)
                .font(.system(.body, design: .monospaced).weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            Button(recordingAction == action ? "Press shortcut…" : "Record Shortcut") {
                if recordingAction == action {
                    ShortcutRecorder.shared.stop()
                    recordingAction = nil
                } else {
                    recordingAction = action
                    ShortcutRecorder.shared.start { shortcut in
                        defer { recordingAction = nil }
                        guard let shortcut else { return }
                        shortcutStore.update(shortcut, for: action)
                    }
                }
            }
        }
    }

}

@MainActor
final class ShortcutRecorder {
    static let shared = ShortcutRecorder()
    private var monitor: Any?

    func start(onRecord: @escaping (KeyboardShortcut?) -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == UInt16(kVK_Escape) {
                self?.stop()
                onRecord(nil)
                return nil
            }

            let modifiers = Self.carbonModifiers(for: event.modifierFlags)
            guard modifiers != 0 else { return nil }
            let shortcut = KeyboardShortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers)
            self?.stop()
            onRecord(shortcut)
            return nil
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private static func carbonModifiers(for flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }
}

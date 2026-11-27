import AppKit
import Combine
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController {
    init(environment: AppEnvironment) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 560),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Clipboard History Settings"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView(environment: environment))
        window.center()
        window.collectionBehavior = [.moveToActiveSpace]
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class PermissionSetupWindowController: NSWindowController, NSWindowDelegate {
    private let permissionManager: DeviceControlAuthorization
    private let onSetupComplete: () -> Void
    private var activationObserver: NSObjectProtocol?
    private var eventPostingCancellable: AnyCancellable?
    private var permissionCheckTimer: Timer?
    private var didDeliverSetupCompletion = false
    private var didOpenPermissionSettings = false
    private let activateApplication: () -> Void
    private let restartApplication: () throws -> Void
    private let isPermissionRelaunch: Bool

    init(permissionManager: DeviceControlAuthorization, activateApplication: (() -> Void)? = nil,
         restartApplication: (() throws -> Void)? = nil, isPermissionRelaunch: Bool? = nil,
         onSetupComplete: @escaping () -> Void) {
        self.permissionManager = permissionManager
        self.onSetupComplete = onSetupComplete
        self.activateApplication = activateApplication ?? { NSApp.activate(ignoringOtherApps: true) }
        self.restartApplication = restartApplication ?? { try PermissionAppRelauncher.restart() }
        self.isPermissionRelaunch = isPermissionRelaunch ?? ProcessInfo.processInfo.arguments.contains(PermissionAppRelauncher.argument)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 410),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Clipboard History Permission"
        window.isReleasedWhenClosed = false
        window.center()
        window.collectionBehavior = [.moveToActiveSpace]
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(
            rootView: PermissionSetupView(
                permissionManager: permissionManager,
                isPermissionRelaunch: self.isPermissionRelaunch,
                enablePermission: { [weak self] in self?.enablePermission() }
            )
        )
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshAfterReturningFromSettings() }
        }
        eventPostingCancellable = permissionManager.$isEventPostingAllowed
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] granted in
                guard granted else { return }
                // @Published delivers before assignment. Complete on the next
                // turn so the callback sees the current permission state.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.permissionManager.isSetupComplete else { return }
                    self.completeSetup()
                }
            }
    }

    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        permissionCheckTimer?.invalidate()
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    func showIfNeeded() {
        permissionManager.refresh()
        guard !permissionManager.isSetupComplete else {
            hide()
            return
        }
        activateApplication()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        window?.contentView?.layoutSubtreeIfNeeded()
        window?.makeFirstResponder(nil)
        startCheckingPermission()
    }

    func enablePermission() {
        // This capability is granted in System Settings, not by the app. Open
        // the correct Privacy & Security pane directly so the button always
        // takes the user to the switch they need to enable.
        didOpenPermissionSettings = true
        permissionManager.refresh()
        if permissionManager.isSetupComplete { completeSetup(); return }
        if permissionManager.hasPostingPermissionMismatch, !isPermissionRelaunch {
            // The process may retain an event-post denial after the switch is
            // enabled. A fresh LaunchServices launch can refresh that session.
            if permissionManager.requestEventPostingAccess() { completeSetup(); return }
            do { try restartApplication() }
            catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t Restart Clipboard History"
                alert.informativeText = "Quit Clipboard History and reopen it from Applications. \(error.localizedDescription)"
                alert.addButton(withTitle: "OK")
                alert.beginSheetModal(for: window!)
            }
            return
        }
        // Request before opening the pane so macOS associates the capability
        // with this running copy. The Settings link remains explicit.
        if permissionManager.requestEventPostingAccess() { completeSetup() }
        else { permissionManager.openSettings() }
    }

    func refreshAfterReturningFromSettings() {
        if didOpenPermissionSettings { permissionManager.recoverEventPostingAccessAfterSettings() }
        else { permissionManager.refresh() }
        if permissionManager.isSetupComplete { completeSetup() }
    }

    private func startCheckingPermission() {
        guard permissionCheckTimer == nil else { return }
        permissionCheckTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshAfterReturningFromSettings() }
        }
    }

    private func hide() {
        permissionCheckTimer?.invalidate()
        permissionCheckTimer = nil
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        permissionCheckTimer?.invalidate()
        permissionCheckTimer = nil
        didOpenPermissionSettings = false
    }

    private func completeSetup() {
        hide()
        guard !didDeliverSetupCompletion else { return }
        didDeliverSetupCompletion = true
        onSetupComplete()
    }
}

private struct PermissionSetupView: View {
    @ObservedObject var permissionManager: DeviceControlAuthorization
    let isPermissionRelaunch: Bool
    let enablePermission: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 32))
                .foregroundStyle(Color.accentColor)
            Text("Set Up Clipboard History")
                .font(.title2.weight(.semibold))
            Text("Device Control & Data Access enables automatic paste, screenshot shortcuts, and the Finder Command–X move workflow on this Mac.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(setupExplanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Permission Details") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Device control: \(permissionManager.isTrusted ? "Allowed" : "Not granted to this running app")")
                    Text("Sending paste keys: \(permissionManager.canPostEvents ? "Allowed" : "Not granted")")
                    Text("Running app: \(Bundle.main.bundleURL.path)")
                        .textSelection(.enabled)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .modifier(PermissionDetailsFocusStyle())
            Button(permissionManager.hasPostingPermissionMismatch && !isPermissionRelaunch
                   ? "Restart Clipboard History to Refresh Access"
                   : "Open Device Control & Data Access Settings", action: enablePermission)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .padding(24)
        .frame(width: 560, height: 340, alignment: .leading)
    }

    private var setupExplanation: String {
        if permissionManager.hasPostingPermissionMismatch {
            if isPermissionRelaunch {
                return "Device control is enabled, but macOS still reports sending paste keys as denied after restarting. Automatic paste is not ready. The Permission Details below show the status for this running app."
            }
            return "Device control is enabled, but this running app still cannot send paste keys. Restart Clipboard History to refresh its permission session. This does not change your saved history."
        }
        return "Open Device Control & Data Access Settings and turn on ClipboardHistory. This window closes automatically as soon as macOS grants access."
    }
}

@MainActor
enum PermissionAppRelauncher {
    static let argument = "--clipboard-permission-restarted"

    /// Wait for this process to exit, then launch the exact same app bundle via
    /// LaunchServices. Passing paths as arguments keeps spaces and quotes safe.
    static func configuration(bundleURL: URL, processID: Int32) -> (URL, [String]) {
        let script = """
        attempt=0
        while /bin/kill -0 "$1" 2>/dev/null; do
            attempt=$((attempt + 1))
            if [ "$attempt" -ge 100 ]; then exit 1; fi
            /bin/sleep 0.1
        done
        exec /usr/bin/open -n "$2" --args "$3"
        """
        return (URL(fileURLWithPath: "/bin/sh"),
                ["-c", script, "clipboard-permission-relaunch", String(processID), bundleURL.path, argument])
    }

    static func restart() throws {
        let (executable, arguments) = configuration(bundleURL: Bundle.main.bundleURL,
                                                     processID: ProcessInfo.processInfo.processIdentifier)
        let helper = Process()
        helper.executableURL = executable
        helper.arguments = arguments
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
        NSApp.terminate(nil)
    }
}

private struct PermissionDetailsFocusStyle: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            // Remove the outline without disabling keyboard interaction.
            content.focusEffectDisabled()
        } else {
            content
        }
    }
}

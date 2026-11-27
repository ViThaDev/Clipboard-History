import AppKit
import Combine
import ServiceManagement

@MainActor
protocol LoginItemManaging {
    var isEnabled: Bool { get }
    var requiresApproval: Bool { get }
    func register() throws
    func unregister() throws
}

@MainActor
struct SystemLoginItemManager: LoginItemManaging {
    var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    var requiresApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

@MainActor
final class LaunchAtLoginController: ObservableObject {
    @Published private(set) var isEnabled: Bool
    @Published private(set) var errorMessage: String?

    private let service: any LoginItemManaging
    private let defaults: UserDefaults
    private let configuredKey = "didConfigureLaunchAtLogin"

    init(service: (any LoginItemManaging)? = nil, defaults: UserDefaults = .standard) {
        self.service = service ?? SystemLoginItemManager()
        self.defaults = defaults
        isEnabled = self.service.isEnabled
    }

    /// Preserve the app's existing first-launch opt-in behavior. A failure is
    /// left unconfigured so the next launch will retry registration.
    func configureByDefaultIfNeeded() {
        guard !defaults.bool(forKey: configuredKey) else {
            refreshStatus()
            return
        }
        enable()
    }

    func setEnabled(_ enabled: Bool) {
        if enabled { enable() }
        else {
            do {
                try service.unregister()
                defaults.set(true, forKey: configuredKey)
                errorMessage = nil
                refreshStatus()
            } catch {
                refreshStatus()
                errorMessage = "macOS couldn’t turn off login startup: \(error.localizedDescription)"
            }
        }
    }

    func retry() { enable() }

    func refreshStatus() {
        isEnabled = service.isEnabled
        if isEnabled {
            errorMessage = nil
        } else if service.requiresApproval {
            errorMessage = "Clipboard History needs approval in System Settings > General > Login Items. Turn it on there, then return to this app."
        }
    }

    private func enable() {
        do {
            try service.register()
            defaults.set(true, forKey: configuredKey)
            refreshStatus()
            if !isEnabled, errorMessage == nil {
                errorMessage = "macOS did not enable login startup. Install Clipboard History in Applications, then try again."
            }
        } catch {
            refreshStatus()
            if !service.requiresApproval {
                errorMessage = "macOS couldn’t enable login startup: \(error.localizedDescription). Install Clipboard History in Applications, then retry."
            }
        }
    }
}

@MainActor
final class AppEnvironment: ObservableObject {
    static let shared = AppEnvironment()

    let historyStore: ClipboardHistoryStore
    let shortcutStore: ShortcutStore
    var cutTrackingSettings: CutTrackingSettings
    let permissionManager: DeviceControlAuthorization
    let pasteCoordinator: PasteCoordinator
    let screenshotCoordinator: ScreenshotCoordinator
    let launchAtLoginController: LaunchAtLoginController
    private(set) var panelController: ClipboardPanelController!
    private(set) var menuBarPanelController: ClipboardPanelController!
    private(set) var settingsWindowController: SettingsWindowController!
    private(set) var permissionSetupWindowController: PermissionSetupWindowController!
    private var pasteboardMonitor: PasteboardMonitor?
    private var hotkeyManager: HotkeyManager?
    private var statusItem: NSStatusItem?
    private var shortcutCancellable: AnyCancellable?
    private var screenshotRecoveryCancellables: Set<AnyCancellable> = []
    @Published private(set) var screenshotShortcutIssue: String?
    @Published private(set) var shortcutRegistrationIssues: [String] = []

    private init() {
        historyStore = ClipboardHistoryStore()
        shortcutStore = ShortcutStore()
        cutTrackingSettings = CutTrackingSettings()
        permissionManager = DeviceControlAuthorization()
        pasteCoordinator = PasteCoordinator(historyStore: historyStore, permissionManager: permissionManager)
        screenshotCoordinator = ScreenshotCoordinator(permissionManager: permissionManager)
        launchAtLoginController = LaunchAtLoginController()
    }

    func start() {
        let previewController = ClipboardPreviewController(historyStore: historyStore)
        panelController = ClipboardPanelController(
            historyStore: historyStore,
            pasteCoordinator: pasteCoordinator,
            previewController: previewController
        )
        menuBarPanelController = ClipboardPanelController(
            historyStore: historyStore, pasteCoordinator: pasteCoordinator,
            presentation: .menuBar, previewController: previewController
        )
        panelController.onWillShow = { [weak self] in
            self?.menuBarPanelController.hide()
            self?.refreshScreenshotControl()
        }
        menuBarPanelController.onWillShow = { [weak self] in
            self?.panelController.hide()
            self?.refreshScreenshotControl()
        }
        menuBarPanelController.onDidHide = { [weak self] in self?.statusItem?.button?.highlight(false) }
        menuBarPanelController.onMenuAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .history: self.showHistory()
            case .fullScreen: self.captureFullScreen()
            case .area: self.captureArea()
            case .settings: self.showSettings()
            case .quit: self.quit()
            }
        }
        pasteCoordinator.dismissClipboardUI = { [weak self] in self?.dismissClipboardUI() }
        settingsWindowController = SettingsWindowController(environment: self)
        permissionSetupWindowController = PermissionSetupWindowController(
            permissionManager: permissionManager,
            onSetupComplete: { [weak self] in self?.showInitialSettingsIfNeeded() }
        )
        pasteCoordinator.panelController = panelController

        pasteboardMonitor = PasteboardMonitor(
            historyStore: historyStore,
            cutTrackingSettings: cutTrackingSettings,
            permissionManager: permissionManager,
            onFinderCutReady: { [weak self] in self?.panelController.showFinderCutReadyHUD() }
        )
        pasteboardMonitor?.start()

        hotkeyManager = HotkeyManager(
            configuration: shortcutStore.configuration,
            hasEventAccess: { [weak self] in self?.permissionManager.canPostEvents == true },
            panelsVisible: { [weak self] in
                self?.panelController.window.isVisible == true || self?.menuBarPanelController.window.isVisible == true
                    || self?.panelController.isPreviewVisible == true
            },
            dismissPanels: { [weak self] in self?.dismissClipboardUI() },
            screenshotStatus: { [weak self] in self?.screenshotShortcutIssue = $0 },
            registrationStatus: { [weak self] in self?.shortcutRegistrationIssues = $0 }
        ) { [weak self] action in
            self?.perform(action)
        }
        permissionManager.$isTrusted.removeDuplicates().sink { [weak self] _ in
            // Published emits before assignment; recover using the updated value.
            DispatchQueue.main.async { self?.hotkeyManager?.recoverScreenshotInterception() }
        }.store(in: &screenshotRecoveryCancellables)
        permissionManager.$isEventPostingAllowed.removeDuplicates().sink { [weak self] _ in
            // Posting can become available after Accessibility was already
            // enabled. Recover screenshot controls on that change as well.
            DispatchQueue.main.async { self?.hotkeyManager?.recoverScreenshotInterception() }
        }.store(in: &screenshotRecoveryCancellables)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.permissionManager.refresh()
                self?.hotkeyManager?.recoverScreenshotInterception()
            }.store(in: &screenshotRecoveryCancellables)
        menuBarPanelController.menuShortcutConfiguration = shortcutStore.configuration
        shortcutCancellable = shortcutStore.$configuration
            .dropFirst()
            .sink { [weak self] configuration in
                self?.hotkeyManager?.register(configuration: configuration)
                self?.menuBarPanelController.menuShortcutConfiguration = configuration
            }

        configureStatusItem()
        launchAtLoginController.configureByDefaultIfNeeded()
        permissionManager.refresh()
        if permissionManager.isSetupComplete {
            showInitialSettingsIfNeeded()
        } else {
            permissionSetupWindowController.showIfNeeded()
        }
    }

    func stop() {
        pasteCoordinator.cancelPendingPastes()
        screenshotRecoveryCancellables.removeAll()
        dismissClipboardUI()
        pasteboardMonitor?.stop()
        hotkeyManager?.unregister()
        historyStore.save()
    }

    func retryShortcuts() {
        hotkeyManager?.register(configuration: shortcutStore.configuration)
    }

    func showSettingsFromAppIcon() {
        dismissClipboardUI()
        permissionManager.refresh()
        if permissionManager.isSetupComplete {
            settingsWindowController.show()
        } else {
            permissionSetupWindowController.showIfNeeded()
        }
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: "Clipboard History")
        item.button?.image?.isTemplate = true
        item.button?.target = self
        item.button?.action = #selector(toggleMenuBarPanel)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        menuBarPanelController.statusButton = item.button
        statusItem = item
    }

    @objc private func toggleMenuBarPanel() {
        menuBarPanelController.toggle()
        statusItem?.button?.highlight(menuBarPanelController.window.isVisible)
    }

    private func dismissClipboardUI() {
        panelController?.hide()
        menuBarPanelController?.hide()
        NSApp.updateWindows()
    }

    private func refreshScreenshotControl() {
        permissionManager.refresh()
        hotkeyManager?.recoverScreenshotInterception()
    }

    @objc private func showHistory() {
        panelController.show()
    }

    @objc private func showSettings() {
        dismissClipboardUI()
        settingsWindowController.show()
    }

    @objc private func captureFullScreen() {
        dismissClipboardUI()
        screenshotCoordinator.capture(.fullScreen)
    }

    @objc private func captureArea() {
        dismissClipboardUI()
        screenshotCoordinator.capture(.area)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func perform(_ action: ShortcutAction) {
        switch action {
        case .clipboardHistory:
            panelController.toggle()
        case .fullScreenScreenshot:
            captureFullScreen()
        case .areaScreenshot:
            captureArea()
        case .quickPaste1, .quickPaste2, .quickPaste3, .quickPaste4, .quickPaste5,
             .optionQuickPaste1, .optionQuickPaste2, .optionQuickPaste3, .optionQuickPaste4, .optionQuickPaste5:
            guard let slot = action.quickPasteSlot,
                  let entry = historyStore.entryForQuickPaste(slot: slot) else {
                panelController.show()
                return
            }
            pasteCoordinator.pasteFromCurrentApp(entry)
        }
    }

    private func showInitialSettingsIfNeeded() {
        let key = "didShowSettingsAfterFirstLaunch"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        settingsWindowController.show()
    }
}

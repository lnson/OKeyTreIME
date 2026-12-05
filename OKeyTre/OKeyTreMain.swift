// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Combine
import Darwin
import Foundation
import InputMethodKit
import ServiceManagement
import SwiftUI

enum LegacySettingsMigrator {
    nonisolated static let migrationDoneDefaultsKey = "didMigrateFromStandaloneOKeyTre"
    nonisolated static let legacyBundleIdentifier = "com.okeytre.OKeyTre"

    private nonisolated static let migratedKeys: [String] = [
        InputMethodBuffer.inputMethodDefaultsKey,
        InputMethodBuffer.lastActiveStyleDefaultsKey,
        InputMethodBuffer.modernToneDefaultsKey,
        InputMethodBuffer.uoHornDefaultsKey,
        InputMethodBuffer.ngToNghDefaultsKey,
        InputMethodBuffer.nghToNgDefaultsKey,
        InputMethodBuffer.restoreInvalidWordsDefaultsKey,
        InputMethodBuffer.maxBufferSizeDefaultsKey,
        UpdateManager.autoCheckDefaultsKey,
        UpdateManager.skippedVersionDefaultsKey,
        AppLanguage.defaultsKey,
        ShowcaseManager.lastSeenShowcaseVersionDefaultsKey,
        ShowcaseManager.legacyHasSeenShowcaseDefaultsKey,
    ]

    static func migrateIfNeeded(
        target: UserDefaults = .standard,
        legacyDomainProvider: () -> [String: Any]? = {
            UserDefaults(suiteName: legacyBundleIdentifier)?
                .persistentDomain(forName: legacyBundleIdentifier)
        }
    ) {
        guard !target.bool(forKey: migrationDoneDefaultsKey) else { return }
        defer { target.set(true, forKey: migrationDoneDefaultsKey) }

        if let legacyDomain = legacyDomainProvider() {
            for key in migratedKeys where target.object(forKey: key) == nil {
                if let value = legacyDomain[key] {
                    target.set(value, forKey: key)
                }
            }
        }

        // InputMethodKit manages `/Library/Input Methods/OKeyTre.app` automatically;
        // clean up any legacy Login Item registration if present.
        if !ProcessInfo.isAutomatedEnvironment, SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
        }
    }
}

final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    private override init() {
        super.init()
    }

    func showWindow() {
        let targetWindow = ensureWindow()
        DockIconCoordinator.shared.showSettingsWindow {
            if !targetWindow.isVisible {
                targetWindow.center()
            }
            targetWindow.makeKeyAndOrderFront(nil)
        }
    }

    func closeWindow() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow, closing === window {
            window = nil
        }
    }

    private func ensureWindow() -> NSWindow {
        if let window {
            return window
        }

        let hostingController = NSHostingController(rootView: SettingsRootContainerView())
        let created = NSWindow(contentViewController: hostingController)
        created.title = "ÔKêyTre"
        created.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        created.toolbarStyle = .automatic
        created.isReleasedWhenClosed = false
        created.isRestorable = false
        created.setContentSize(NSSize(width: 680, height: 460))
        created.center()
        created.delegate = self

        DockIconCoordinator.shared.registerSettingsWindow(created)
        self.window = created
        return created
    }
}

private struct SettingsRootContainerView: View {
    @AppStorage(AppLanguage.defaultsKey) private var appLanguage: AppLanguage = .system

    var body: some View {
        ContentView()
            .environment(\.locale, appLanguage.locale)
    }
}

final class DockIconCoordinator {
    static let shared = DockIconCoordinator()

    private nonisolated struct TrackedWindow {
        weak var window: NSWindow?
        var observerTokens: [NSObjectProtocol] = []
        var isOpen = false
        var isOpening = false
        var openGeneration: UInt64 = 0

        @MainActor
        var isActive: Bool {
            isOpen || window?.isVisible == true || window?.isMiniaturized == true
        }
    }

    private let currentPolicyProvider: () -> NSApplication.ActivationPolicy
    private let setPolicyHandler: (NSApplication.ActivationPolicy) -> Void
    private let isAppHiddenProvider: () -> Bool
    private let activateAppHandler: () -> Void
    private let onAccessoryRestored: () -> Void

    nonisolated(unsafe) private var settings = TrackedWindow()
    nonisolated(unsafe) private var showcase = TrackedWindow()

    var isSettingsWindowOpen: Bool { settings.isOpen }
    var isShowcaseWindowOpen: Bool { showcase.isOpen }

    init(
        currentPolicyProvider: @escaping () -> NSApplication.ActivationPolicy = {
            NSApplication.shared.activationPolicy()
        },
        setPolicyHandler: @escaping (NSApplication.ActivationPolicy) -> Void = { policy in
            _ = NSApplication.shared.setActivationPolicy(policy)
        },
        isAppHiddenProvider: @escaping () -> Bool = {
            NSApplication.shared.isHidden
        },
        activateAppHandler: @escaping () -> Void = {
            if NSApplication.shared.isHidden {
                NSApplication.shared.unhide(nil)
            }
            NSApplication.shared.activate(ignoringOtherApps: true)
        },
        onAccessoryRestored: @escaping () -> Void = {}
    ) {
        self.currentPolicyProvider = currentPolicyProvider
        self.setPolicyHandler = setPolicyHandler
        self.isAppHiddenProvider = isAppHiddenProvider
        self.activateAppHandler = activateAppHandler
        self.onAccessoryRestored = onAccessoryRestored
    }

    deinit {
        for token in settings.observerTokens + showcase.observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    static func resolvedSettingsOpenState(
        isVisible: Bool,
        isMiniaturized: Bool,
        isAppHidden: Bool,
        wasOpen: Bool,
        isOpening: Bool
    ) -> Bool {
        if isOpening || isVisible || isMiniaturized {
            return true
        }
        return isAppHidden && wasOpen
    }

    func showSettingsWindow(openAction: () -> Void) {
        showWindow(\.settings, retryKeyWindow: true, openAction: openAction)
    }

    func showShowcaseWindow(openAction: () -> Void) {
        showWindow(\.showcase, retryKeyWindow: false, openAction: openAction)
    }

    @discardableResult
    func handleDockReopen() -> Bool {
        let settingsActive = settings.isActive
        let showcaseActive = showcase.isActive
        if settingsActive {
            bringWindowToFront(\.settings)
        }
        if showcaseActive {
            bringWindowToFront(\.showcase)
        }
        return settingsActive || showcaseActive
    }

    func registerSettingsWindow(_ window: NSWindow) {
        registerWindow(window, for: \.settings, asyncSync: true)
    }

    func registerShowcaseWindow(_ window: NSWindow) {
        registerWindow(window, for: \.showcase, asyncSync: false)
    }

    func syncWithWindowState() {
        let appHidden = isAppHiddenProvider()
        settings.isOpen = Self.resolvedSettingsOpenState(
            isVisible: settings.window?.isVisible ?? false,
            isMiniaturized: settings.window?.isMiniaturized ?? false,
            isAppHidden: appHidden,
            wasOpen: settings.isOpen,
            isOpening: settings.isOpening
        )
        showcase.isOpen = Self.resolvedSettingsOpenState(
            isVisible: showcase.window?.isVisible ?? false,
            isMiniaturized: showcase.window?.isMiniaturized ?? false,
            isAppHidden: appHidden,
            wasOpen: showcase.isOpen,
            isOpening: showcase.isOpening
        )
        applyActivationPolicy((settings.isOpen || showcase.isOpen) ? .regular : .accessory)
    }

    private func showWindow(
        _ keyPath: ReferenceWritableKeyPath<DockIconCoordinator, TrackedWindow>,
        retryKeyWindow: Bool,
        openAction: () -> Void
    ) {
        self[keyPath: keyPath].openGeneration &+= 1
        let generation = self[keyPath: keyPath].openGeneration
        self[keyPath: keyPath].isOpening = true
        self[keyPath: keyPath].isOpen = true
        applyActivationPolicy(.regular)
        openAction()
        bringWindowToFront(keyPath)

        DispatchQueue.main.async { [weak self] in
            guard let self, self[keyPath: keyPath].openGeneration == generation else { return }
            self[keyPath: keyPath].isOpening = false
            guard self[keyPath: keyPath].isOpen else {
                self.syncWithWindowState()
                return
            }
            self.bringWindowToFront(keyPath)
            self.syncWithWindowState()
        }

        guard retryKeyWindow else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self,
                  self[keyPath: keyPath].openGeneration == generation,
                  self[keyPath: keyPath].isOpen,
                  self[keyPath: keyPath].window?.isKeyWindow != true else {
                return
            }
            self.bringWindowToFront(keyPath)
        }
    }

    private func registerWindow(
        _ window: NSWindow,
        for keyPath: ReferenceWritableKeyPath<DockIconCoordinator, TrackedWindow>,
        asyncSync: Bool
    ) {
        if self[keyPath: keyPath].window !== window {
            removeObservers(for: keyPath)
            self[keyPath: keyPath].window = window
            window.isRestorable = false
            attachObservers(to: window, for: keyPath)
        }
        syncWithWindowState()
        if asyncSync {
            DispatchQueue.main.async { [weak self] in
                self?.syncWithWindowState()
            }
        }
    }

    private func bringWindowToFront(
        _ keyPath: ReferenceWritableKeyPath<DockIconCoordinator, TrackedWindow>
    ) {
        if let window = self[keyPath: keyPath].window, window.isMiniaturized {
            window.deminiaturize(nil)
        }
        activateAppHandler()
        self[keyPath: keyPath].window?.makeKeyAndOrderFront(nil)
    }

    private func applyActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        guard currentPolicyProvider() != policy else { return }
        setPolicyHandler(policy)
        if policy == .accessory {
            onAccessoryRestored()
        }
    }

    private func attachObservers(
        to window: NSWindow,
        for keyPath: ReferenceWritableKeyPath<DockIconCoordinator, TrackedWindow>
    ) {
        let center = NotificationCenter.default
        let presentedNames: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
        ]
        for name in presentedNames {
            let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?[keyPath: keyPath].isOpen = true
                    self?.applyActivationPolicy(.regular)
                }
            }
            self[keyPath: keyPath].observerTokens.append(token)
        }

        let occlusionToken = center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async {
                self?.syncWithWindowState()
            }
        }
        self[keyPath: keyPath].observerTokens.append(occlusionToken)

        let closeToken = center.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self[keyPath: keyPath].openGeneration &+= 1
                self[keyPath: keyPath].isOpening = false
                self[keyPath: keyPath].isOpen = false
                DispatchQueue.main.async { [weak self] in
                    self?.syncWithWindowState()
                }
            }
        }
        self[keyPath: keyPath].observerTokens.append(closeToken)
    }

    private func removeObservers(
        for keyPath: ReferenceWritableKeyPath<DockIconCoordinator, TrackedWindow>
    ) {
        for token in self[keyPath: keyPath].observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        self[keyPath: keyPath].observerTokens.removeAll()
    }
}

final class OKeyTreAppDelegate: NSObject, NSApplicationDelegate {
    private static let defaultConnectionName = "com.okeytre.inputmethod.OKeyTre_Connection"

    private(set) var imkServer: IMKServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)

        guard !ProcessInfo.isAutomatedEnvironment else {
            return
        }

        let bundleID = Bundle.main.bundleIdentifier ?? InputSourceManager.okeyTreInputSourceID
        let connectionName = (Bundle.main.infoDictionary?["InputMethodConnectionName"] as? String)
            ?? Self.defaultConnectionName
        imkServer = IMKServer(name: connectionName, bundleIdentifier: bundleID)

        InputSourceManager.ensureRegisteredIfInstalled()
        InputSourceManager.schedulePostLaunchRegistrationChecks()
        _ = InputSourceManager.shared
        _ = KeyTapManager.shared

        // Do not check or prompt for Accessibility by default; only verify and start `CGEventTap`
        // if the user previously opted into Deep Integration (`isTapModeEnabled == true`).
        if KeyTapManager.shared.isTapModeEnabled && PermissionManager.shared.verifyPermissionNow() {
            _ = KeyTapManager.shared.start()
        }

        UpdateManager.shared.startAutomaticChecksIfNeeded()

        if CommandLine.arguments.contains(OKeyTreMain.openSettingsFlag) {
            DispatchQueue.main.async {
                SettingsWindowController.shared.showWindow()
            }
        } else if let launchShowcaseMode = ShowcaseManager.shared.resolveLaunchPresentation() {
            ShowcaseManager.shared.markShowcaseSeen()
            DispatchQueue.main.async {
                ShowcaseManager.shared.showWindow(mode: launchShowcaseMode)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !DockIconCoordinator.shared.handleDockReopen() {
            SettingsWindowController.shared.showWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Keep the background IMKServer alive when pressing ⌘Q while Settings or Showcase is open.
        SettingsWindowController.shared.closeWindow()
        ShowcaseManager.shared.closeWindow()
        return .terminateCancel
    }

    @objc private func closeAllWindowsAction() {
        SettingsWindowController.shared.closeWindow()
        ShowcaseManager.shared.closeWindow()
    }

    fileprivate func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let closeWindowsItem = NSMenuItem(
            title: "Close Windows",
            action: #selector(closeAllWindowsAction),
            keyEquivalent: "q"
        )
        closeWindowsItem.target = self
        appMenu.addItem(closeWindowsItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApplication.shared.mainMenu = mainMenu
    }
}

@main
enum OKeyTreMain {
    nonisolated static let registerAccessibilityFlag = "--register-accessibility"
    nonisolated static let registerInputSourceFlag = "--register-input-source"
    nonisolated static let selectInputSourceFlag = "--select-input-source"
    nonisolated static let postinstallDelayFlag = "--postinstall-delay"
    nonisolated static let prepareForUpgradeFlag = "--prepare-for-upgrade"
    nonisolated static let openSettingsFlag = "--open-settings"

    static func main() {
        let args = CommandLine.arguments
        if args.contains(registerAccessibilityFlag) {
            PermissionManager.runAccessibilityRegistrationHelperAndExit()
        }
        if args.contains(prepareForUpgradeFlag) {
            InputSourceManager.runPrepareForUpgradeHelperAndExit()
        }
        if args.contains(registerInputSourceFlag) {
            InputSourceManager.runInputSourceRegistrationHelperAndExit(
                select: args.contains(selectInputSourceFlag),
                postinstallDelay: args.contains(postinstallDelayFlag)
            )
        }

        LegacySettingsMigrator.migrateIfNeeded()

        UserDefaults.standard.register(defaults: [
            InputMethodBuffer.modernToneDefaultsKey: InputMethodBuffer.defaultModernTone,
            InputMethodBuffer.restoreInvalidWordsDefaultsKey: InputMethodBuffer.defaultRestoreInvalidWords,
            KeyTapManager.tapModeDefaultsKey: KeyTapManager.defaultTapModeEnabled,
            UpdateManager.autoCheckDefaultsKey: UpdateManager.defaultAutoCheck,
        ])

        let app = NSApplication.shared
        let delegate = OKeyTreAppDelegate()
        app.delegate = delegate
        delegate.installMainMenu()
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

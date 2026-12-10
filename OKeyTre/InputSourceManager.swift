// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import Carbon
import Combine
import CoreFoundation
import Darwin
import Foundation

final class InputSourceManager: ObservableObject {
    static let shared = InputSourceManager()

    nonisolated static let okeyTreInputSourceID = "com.okeytre.inputmethod.OKeyTre"

    @Published var isOKeyTreSelected: Bool = false
    @Published var isEnglish: Bool = true
    @Published var currentSourceID: String = ""
    @Published var currentSourceName: String = "U.S."

    private var lastCheckedSource: TISInputSource?
    private var activeControllerIDs: Set<ObjectIdentifier> = []
    private var activeControllerClientBundleIDs: [ObjectIdentifier: String] = [:]
    private(set) var isTapModeBypassedForActiveClient: Bool = false
    private var cocoaSelectionObserver: NSObjectProtocol?
    private var workspaceLaunchObserver: NSObjectProtocol?
    private var lastSelfHealAttemptAt: Date = .distantPast
    private var screenLockObservers: [NSObjectProtocol] = []
    /// When ÔKêyTre most recently stopped being the selected input source (so a lock screen that
    /// forces an ASCII layout just before `com.apple.screenIsLocked` arrives is still attributed).
    private var lastDeselectedAt: Date = .distantPast
    /// Set when the screen locks while ÔKêyTre was the active input source; consumed on unlock.
    private var shouldReselectAfterUnlock = false

    /// Clients whose custom search-field `deleteBackward:` completion handlers intercept synthetic
    /// `CGEvent` Backspaces after async completions load (e.g. `SpotlightUIInternal.SearchField`),
    /// and therefore must always use atomic `IMKTextInput.insertText(_:replacementRange:)` even
    /// when Deep Integration (`CGEventTap`) is enabled.
    nonisolated static let tapModeBypassClientBundleIDs: Set<String> = [
        "com.apple.Spotlight",
        "com.apple.campo",
    ]

    nonisolated static func shouldBypassTapMode(forClientBundleID bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return tapModeBypassClientBundleIDs.contains(bundleID)
    }

    private nonisolated static let settingsAppBundleIDs: Set<String> = [
        "com.apple.systempreferences",
        "com.apple.Settings",
        "com.apple.Keyboard-Settings.extension",
    ]

    private init() {
        updateCurrentSource()
        observeSourceChanges()
    }

    deinit {
        if let cocoaSelectionObserver {
            NotificationCenter.default.removeObserver(cocoaSelectionObserver)
        }
        if let workspaceLaunchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceLaunchObserver)
        }
        for observer in screenLockObservers {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    /// Returns `true` when the active macOS text input source belongs to ÔKêyTre's InputMethodKit bundle.
    nonisolated static func isOKeyTreInputSource(
        sourceID: String,
        bundleID: String? = nil
    ) -> Bool {
        if sourceID == okeyTreInputSourceID || sourceID.hasPrefix(okeyTreInputSourceID + ".") {
            return true
        }
        if let bundleID, bundleID == okeyTreInputSourceID {
            return true
        }
        return false
    }

    /// Returns `true` only when the active macOS text input source is a plain English keyboard
    /// layout (such as U.S. or ABC) rather than a system input method / IME or non-English layout.
    nonisolated static func isCompatibleEnglishKeyboard(
        sourceID: String,
        sourceType: String? = nil
    ) -> Bool {
        if let sourceType, sourceType != (kTISTypeKeyboardLayout as String) {
            return false
        }
        let lower = sourceID.lowercased()
        return sourceID.hasPrefix("com.apple.keylayout.US")
            || sourceID.hasPrefix("com.apple.keylayout.ABC")
            || sourceID == "com.apple.keylayout.British"
            || sourceID == "com.apple.keylayout.British-PC"
            || sourceID == "com.apple.keylayout.Australian"
            || sourceID == "com.apple.keylayout.Canadian"
            || lower.contains("english")
    }

    func noteIMKControllerActivated(
        _ controller: AnyObject,
        clientBundleIdentifier: String? = nil
    ) {
        let id = ObjectIdentifier(controller)
        activeControllerIDs.insert(id)
        recordActiveIMKClient(controllerID: id, clientBundleIdentifier: clientBundleIdentifier)
        lastCheckedSource = nil
        updateCurrentSource()
        // Check asynchronously on the next run-loop turn so `activateServer(_:)` returns
        // immediately without blocking the client app's `IMKInputSession` RPC.
        DispatchQueue.main.async { [weak self] in
            self?.healEnabledInputSourceIfOrphaned()
        }
    }

    func noteIMKClientEvent(controller: AnyObject, clientBundleIdentifier: String?) {
        let id = ObjectIdentifier(controller)
        let bypass = Self.shouldBypassTapMode(forClientBundleID: clientBundleIdentifier)
        if activeControllerClientBundleIDs[id] == clientBundleIdentifier,
           isTapModeBypassedForActiveClient == bypass {
            return
        }
        activeControllerIDs.insert(id)
        recordActiveIMKClient(controllerID: id, clientBundleIdentifier: clientBundleIdentifier)
    }

    func noteWorkspaceApplicationStateChanged(bundleIdentifier: String?, terminated: Bool = false) {
        if terminated {
            guard Self.shouldBypassTapMode(forClientBundleID: bundleIdentifier) else { return }
        } else if Self.shouldBypassTapMode(forClientBundleID: bundleIdentifier) {
            return
        }
        if isTapModeBypassedForActiveClient || !activeControllerClientBundleIDs.isEmpty {
            activeControllerClientBundleIDs = activeControllerClientBundleIDs.filter {
                !Self.shouldBypassTapMode(forClientBundleID: $0.value)
            }
            isTapModeBypassedForActiveClient = false
        }
    }

    private func recordActiveIMKClient(
        controllerID: ObjectIdentifier,
        clientBundleIdentifier: String?
    ) {
        if let clientBundleIdentifier {
            if Self.shouldBypassTapMode(forClientBundleID: clientBundleIdentifier) {
                activeControllerClientBundleIDs[controllerID] = clientBundleIdentifier
                isTapModeBypassedForActiveClient = true
            } else {
                activeControllerClientBundleIDs = activeControllerClientBundleIDs.filter {
                    !Self.shouldBypassTapMode(forClientBundleID: $0.value)
                }
                activeControllerClientBundleIDs[controllerID] = clientBundleIdentifier
                isTapModeBypassedForActiveClient = false
            }
        } else {
            activeControllerClientBundleIDs.removeValue(forKey: controllerID)
            isTapModeBypassedForActiveClient = activeControllerClientBundleIDs.values.contains {
                Self.shouldBypassTapMode(forClientBundleID: $0)
            }
        }
    }

    func noteIMKControllerDeactivated(_ controller: AnyObject) {
        let id = ObjectIdentifier(controller)
        activeControllerIDs.remove(id)
        activeControllerClientBundleIDs.removeValue(forKey: id)
        isTapModeBypassedForActiveClient = activeControllerClientBundleIDs.values.contains {
            Self.shouldBypassTapMode(forClientBundleID: $0)
        }
        lastCheckedSource = nil
        updateCurrentSource()
    }

    /// Fast path called on the main thread from `KeyTapManager` so switching away from ÔKêyTre
    /// (via `⌃Space`, Globe/Fn, Caps Lock, or menu bar) suspends Tap Mode before the very first
    /// keystroke in the other input source is processed.
    @discardableResult
    func refreshIfOKeyTreSelected() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return isOKeyTreSelected || !activeControllerIDs.isEmpty
        }
        if Thread.isMainThread,
           let lastCheckedSource,
           CFEqual(source, lastCheckedSource) {
            return isOKeyTreSelected
        }
        return applySource(source).isOKeyTre
    }

    @discardableResult
    func refreshIfCurrentSourceChanged() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return isEnglish
        }
        if Thread.isMainThread,
           let lastCheckedSource,
           CFEqual(source, lastCheckedSource) {
            return isEnglish
        }
        return applySource(source).isEnglish
    }

    func updateCurrentSource() {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
        _ = applySource(source)
    }

    private nonisolated static func stringProperty(_ key: CFString, of source: TISInputSource) -> String? {
        guard let ptr = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    @discardableResult
    private func applySource(_ source: TISInputSource) -> (isOKeyTre: Bool, isEnglish: Bool) {
        let id = Self.stringProperty(kTISPropertyInputSourceID, of: source) ?? ""
        let bundleID = Self.stringProperty(kTISPropertyBundleID, of: source)
        let sourceType = Self.stringProperty(kTISPropertyInputSourceType, of: source)
        let name = Self.stringProperty(kTISPropertyLocalizedName, of: source)
            ?? AppLanguage.current.localized("input_source.unknown")
        let okeyTre = Self.isOKeyTreInputSource(sourceID: id, bundleID: bundleID)
        let english = Self.isCompatibleEnglishKeyboard(sourceID: id, sourceType: sourceType)

        let applyState = {
            self.lastCheckedSource = source
            if self.currentSourceID != id {
                self.currentSourceID = id
            }
            if self.currentSourceName != name {
                self.currentSourceName = name
            }
            if self.isOKeyTreSelected != okeyTre {
                if self.isOKeyTreSelected && !okeyTre {
                    self.lastDeselectedAt = Date()
                }
                self.isOKeyTreSelected = okeyTre
            }
            if self.isEnglish != english {
                self.isEnglish = english
            }
        }

        if Thread.isMainThread {
            applyState()
        } else {
            DispatchQueue.main.async(execute: applyState)
        }
        return (okeyTre, english)
    }

    private func observeSourceChanges() {
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDistributedCenter(),
            observer,
            { (_, observer, _, _, _) in
                guard let observer = observer else { return }
                let manager = Unmanaged<InputSourceManager>.fromOpaque(observer).takeUnretainedValue()
                manager.updateCurrentSource()
                DispatchQueue.main.async {
                    manager.updateCurrentSource()
                }
            },
            kTISNotifySelectedKeyboardInputSourceChanged,
            nil,
            .deliverImmediately
        )

        cocoaSelectionObserver = NotificationCenter.default.addObserver(
            forName: NSTextInputContext.keyboardSelectionDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateCurrentSource()
        }

        guard !ProcessInfo.isAutomatedEnvironment else { return }
        observeScreenLock()
        workspaceLaunchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = app.bundleIdentifier,
                  Self.settingsAppBundleIDs.contains(bundleID) else {
                return
            }
            // Clear `KeyboardSettings.appex`'s sandboxed `IntlDataCache` copy before the user
            // edits Input Sources so saving other keyboards never omits `/Library/Input Methods/OKeyTre.app`.
            Self.clearKeyboardSettingsExtensionIntlDataCache()
            Self.ensureRegisteredIfInstalled()
        }
    }

    /// Seconds before `com.apple.screenIsLocked` during which losing ÔKêyTre's selection is
    /// attributed to the lock screen forcing an ASCII keyboard layout for its password field.
    nonisolated static let lockDeselectGraceInterval: TimeInterval = 3.0

    /// Delays after unlock at which ÔKêyTre re-checks the selected source, since `loginwindow`
    /// restores (or fails to restore) the pre-lock input source asynchronously.
    nonisolated static let unlockReselectDelays: [TimeInterval] = [0.3, 1.0, 2.5]

    /// Returns `true` when ÔKêyTre should reselect itself after unlock: it was active when the
    /// screen locked (or was deselected within `lockDeselectGraceInterval` before the lock
    /// notification arrived).
    nonisolated static func wasSelectedAtScreenLock(
        isSelectedNow: Bool,
        lastDeselectedAt: Date,
        lockedAt: Date
    ) -> Bool {
        isSelectedNow || lockedAt.timeIntervalSince(lastDeselectedAt) <= lockDeselectGraceInterval
    }

    /// Only reclaim the selection from a plain keyboard layout (the lock screen's ASCII fallback),
    /// never from another input method the user explicitly switched to after unlocking.
    nonisolated static func shouldReselectAfterUnlock(
        pending: Bool,
        isOKeyTreSelected: Bool,
        currentSourceType: String?
    ) -> Bool {
        pending && !isOKeyTreSelected && currentSourceType == (kTISTypeKeyboardLayout as String)
    }

    /// macOS forces an ASCII keyboard layout (e.g. `U.S.`) for the lock screen's secure password
    /// field and does not reliably restore third-party input methods on unlock, so ÔKêyTre
    /// remembers it was active at lock time and reselects itself once the session is unlocked.
    private func observeScreenLock() {
        let distributed = DistributedNotificationCenter.default()
        screenLockObservers.append(distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.updateCurrentSource()
            self.shouldReselectAfterUnlock = Self.wasSelectedAtScreenLock(
                isSelectedNow: self.isOKeyTreSelected,
                lastDeselectedAt: self.lastDeselectedAt,
                lockedAt: Date()
            )
        })
        screenLockObservers.append(distributed.addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleReselectAfterUnlock()
        })
    }

    private func scheduleReselectAfterUnlock() {
        guard shouldReselectAfterUnlock else { return }
        for (index, delay) in Self.unlockReselectDelays.enumerated() {
            let isLast = index == Self.unlockReselectDelays.count - 1
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.reselectAfterUnlockIfNeeded(isFinalAttempt: isLast)
            }
        }
    }

    private func reselectAfterUnlockIfNeeded(isFinalAttempt: Bool) {
        defer {
            if isFinalAttempt {
                shouldReselectAfterUnlock = false
            }
        }
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
        _ = applySource(current)
        guard Self.shouldReselectAfterUnlock(
            pending: shouldReselectAfterUnlock,
            isOKeyTreSelected: isOKeyTreSelected,
            currentSourceType: Self.stringProperty(kTISPropertyInputSourceType, of: current)
        ) else {
            if isOKeyTreSelected {
                shouldReselectAfterUnlock = false
            }
            return
        }
        let filter: CFDictionary = [
            kTISPropertyInputSourceID as String: Self.okeyTreInputSourceID,
        ] as CFDictionary
        guard let source = Self.findEnabledInputSource(filter: filter) else {
            shouldReselectAfterUnlock = false
            return
        }
        _ = TISSelectInputSource(source)
        lastCheckedSource = nil
        updateCurrentSource()
        if isOKeyTreSelected {
            shouldReselectAfterUnlock = false
        }
    }

    /// Determines whether an active `IMKInputController` activation requires re-enabling
    /// `com.okeytre.inputmethod.OKeyTre` in `com.apple.HIToolbox` (`AppleEnabledInputSources`),
    /// healing torn state where `TextInputMenuAgent` shows `ÔKT` but `AppleEnabledInputSources`
    /// dropped it (which otherwise flips the keyboard back to `U.S.` on every window switch).
    nonisolated static func shouldSelfHealOrphanedActivation(
        hasActiveControllers: Bool,
        isEnabledInHIToolbox: Bool,
        now: Date,
        lastAttemptAt: Date,
        cooldown: TimeInterval = 2.0
    ) -> Bool {
        guard hasActiveControllers, !isEnabledInHIToolbox else {
            return false
        }
        return now.timeIntervalSince(lastAttemptAt) >= cooldown
    }

    /// Re-enables `/Library/Input Methods/OKeyTre.app` in `com.apple.HIToolbox` when the user
    /// actively selected `ÔKT` (`activeControllerIDs` non-empty) while `AppleEnabledInputSources`
    /// is missing `OKeyTre`. Never fires if the user intentionally removed `ÔKT` and is not using it.
    func healEnabledInputSourceIfOrphaned() {
        guard !ProcessInfo.isAutomatedEnvironment, !activeControllerIDs.isEmpty else {
            return
        }
        let filter: CFDictionary = [
            kTISPropertyInputSourceID as String: Self.okeyTreInputSourceID,
        ] as CFDictionary
        Self.invalidateLocalHIToolboxInputSourceState()
        let isEnabled = Self.findEnabledInputSource(filter: filter) != nil
        let now = Date()
        guard Self.shouldSelfHealOrphanedActivation(
            hasActiveControllers: !activeControllerIDs.isEmpty,
            isEnabledInHIToolbox: isEnabled,
            now: now,
            lastAttemptAt: lastSelfHealAttemptAt
        ) else {
            return
        }
        lastSelfHealAttemptAt = now

        let systemInstalledURL = URL(fileURLWithPath: "/Library/Input Methods/OKeyTre.app")
        let bundleURL = FileManager.default.fileExists(atPath: systemInstalledURL.path)
            ? systemInstalledURL
            : Bundle.main.bundleURL

        Self.clearKeyboardSettingsExtensionIntlDataCache()
        Self.clearInputSourcePasteboardCaches()
        Self.invalidateLocalHIToolboxInputSourceState()
        _ = TISRegisterInputSource(bundleURL as CFURL)
        Self.invalidateLocalHIToolboxInputSourceState()

        let matchedSources = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
        for source in matchedSources {
            _ = TISEnableInputSource(source)
        }
        if let enabled = Self.findEnabledInputSource(filter: filter) ?? matchedSources.first {
            _ = TISSelectInputSource(enabled)
        }
        CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
        CFPreferencesAppSynchronize("com.apple.inputsources" as CFString)
        Self.repopulateSelectableInputSourcesInUIOrderPasteboard()
        Self.postInputSourceChangedNotifications(didSelect: true)
        lastCheckedSource = nil
        updateCurrentSource()
    }

    private static var didFinishLaunchingForHelper = false

    private nonisolated static func isSourceEnabledPropertyTrue(_ source: TISInputSource) -> Bool {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsEnabled) else {
            return false
        }
        return Unmanaged<CFBoolean>.fromOpaque(ptr).takeUnretainedValue() == kCFBooleanTrue
    }

    private static func findEnabledInputSource(filter: CFDictionary) -> TISInputSource? {
        if let enabled = (TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource])?.first {
            return enabled
        }
        if let candidate = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource])?.first,
           isSourceEnabledPropertyTrue(candidate) {
            return candidate
        }
        return nil
    }

    /// Pumps the current RunLoop / AppKit event queue for the full `duration` even before
    /// `NSApplication.run()` starts (when `RunLoop.current` would otherwise have zero sources and
    /// return immediately in `0.000s`).
    static func pumpEventLoop(for duration: TimeInterval) {
        guard duration > 0 else { return }
        let keepAliveTimer = Timer(fire: .distantFuture, interval: 86_400, repeats: false) { _ in }
        RunLoop.current.add(keepAliveTimer, forMode: .default)
        defer { keepAliveTimer.invalidate() }

        let deadline = Date(timeIntervalSinceNow: duration)
        if Thread.isMainThread && (didFinishLaunchingForHelper || NSApplication.shared.isRunning) {
            let app = NSApplication.shared
            while true {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 { break }
                if let event = app.nextEvent(
                    matching: .any,
                    until: deadline,
                    inMode: .default,
                    dequeue: true
                ) {
                    app.sendEvent(event)
                    app.updateWindows()
                } else if deadline.timeIntervalSinceNow > 0 {
                    _ = RunLoop.current.run(
                        mode: .default,
                        before: min(deadline, Date(timeIntervalSinceNow: 0.02))
                    )
                }
            }
        } else {
            while Date() < deadline {
                _ = RunLoop.current.run(mode: .default, before: deadline)
            }
        }
    }

    /// Returns the elapsed wall-clock uptime (in seconds) of `pid` via `sysctl` (`KERN_PROC_PID`),
    /// since `NSRunningApplication.launchDate` is `nil` for system agents like `TextInputMenuAgent`.
    nonisolated static func processUptimeSeconds(pid: pid_t) -> TimeInterval? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        let status = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard status == 0, size > 0 else {
            return nil
        }
        let startTime = info.kp_proc.p_starttime
        guard startTime.tv_sec > 0 else {
            return nil
        }
        let startSeconds = TimeInterval(startTime.tv_sec) + TimeInterval(startTime.tv_usec) / 1_000_000.0
        return max(0, Date().timeIntervalSince1970 - startSeconds)
    }

    /// Ensures `/Library/Input Methods/OKeyTre.app` is present in the user's `IntlDataCache` when
    /// the background `IMKServer` process launches, updating the cache in-place via
    /// `TISRegisterInputSource` without ever unlinking `com.apple.IntlDataCache*`.
    static func ensureRegisteredIfInstalled() {
        let systemInstalledURL = URL(fileURLWithPath: "/Library/Input Methods/OKeyTre.app")
        guard FileManager.default.fileExists(atPath: systemInstalledURL.path) else {
            return
        }
        let filter: CFDictionary = [
            kTISPropertyInputSourceID as String: okeyTreInputSourceID,
        ] as CFDictionary
        invalidateLocalHIToolboxInputSourceState()
        let existing = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
        guard existing.isEmpty else {
            return
        }
        clearInputSourcePasteboardCaches()
        invalidateLocalHIToolboxInputSourceState()
        _ = TISRegisterInputSource(systemInstalledURL as CFURL)
        invalidateLocalHIToolboxInputSourceState()
        repopulateSelectableInputSourcesInUIOrderPasteboard()
        postInputSourceChangedNotifications(didSelect: false)
    }

    /// Re-verifies `IntlDataCache` registration after LaunchServices finishes its asynchronous
    /// post-install database update (which can otherwise race and drop the newly installed bundle).
    static func schedulePostLaunchRegistrationChecks() {
        guard !ProcessInfo.isAutomatedEnvironment else { return }
        for delay in [5.0, 12.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                ensureRegisteredIfInstalled()
            }
        }
    }

    /// Registers `/Library/Input Methods/OKeyTre.app` with Carbon TIS (updating
    /// `com.apple.IntlDataCache.le.kbdx` in-place via `kIntlFCForceUpdate`), requests macOS's
    /// native Input Source enablement when not yet consented, ensures the canonical `IMKServer`
    /// process is running, invalidates stale cross-process HIToolbox enabled-source caches so
    /// already-running apps keep `ÔKT` clickable, and — when `select` is `true` — activates `ÔKT`.
    @discardableResult
    static func registerAndEnableInputSource(
        bundleURL: URL? = nil,
        select: Bool = false,
        initialDelay: TimeInterval = 0,
        waitForUserApprovalTimeout: TimeInterval = 0
    ) -> Bool {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.accessory)
        if !app.isRunning && !didFinishLaunchingForHelper {
            didFinishLaunchingForHelper = true
            app.finishLaunching()
            pumpEventLoop(for: 0.05)
        }

        if initialDelay > 0 {
            pumpEventLoop(for: initialDelay)
        }

        let systemInstalledURL = URL(fileURLWithPath: "/Library/Input Methods/OKeyTre.app")
        let resolvedBundleURL = bundleURL ?? (
            FileManager.default.fileExists(atPath: systemInstalledURL.path)
                ? systemInstalledURL
                : Bundle.main.bundleURL
        )

        clearInputSourcePasteboardCaches()
        invalidateLocalHIToolboxInputSourceState()
        _ = TISRegisterInputSource(resolvedBundleURL as CFURL)
        invalidateLocalHIToolboxInputSourceState()
        repopulateSelectableInputSourcesInUIOrderPasteboard()
        postInputSourceChangedNotifications(didSelect: false)
        pumpEventLoop(for: 0.20)

        let filter: CFDictionary = [
            kTISPropertyInputSourceID as String: okeyTreInputSourceID,
        ] as CFDictionary

        var matchedSources = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
        if matchedSources.isEmpty {
            pumpEventLoop(for: 0.50)
            clearInputSourcePasteboardCaches()
            invalidateLocalHIToolboxInputSourceState()
            _ = TISRegisterInputSource(resolvedBundleURL as CFURL)
            invalidateLocalHIToolboxInputSourceState()
            repopulateSelectableInputSourcesInUIOrderPasteboard()
            postInputSourceChangedNotifications(didSelect: false)
            pumpEventLoop(for: 0.20)
            matchedSources = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
        }
        guard !matchedSources.isEmpty else {
            return false
        }

        var enabledSource = findEnabledInputSource(filter: filter)
        if enabledSource == nil {
            // On macOS 15+/26+, `System Settings` silently drops CoreServicesUIAgent's Input Source
            // consent sheet if `System Settings` is already open (`aevt,rapp` vs `aevt,oapp`).
            closeRunningSystemSettingsForCleanConsentPrompt()

            // Re-verify `IntlDataCache` still contains our bundle right before requesting consent
            // (in case a sandboxed process rebuilt it during the directory-mtime notification).
            invalidateLocalHIToolboxInputSourceState()
            matchedSources = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
            if matchedSources.isEmpty {
                _ = TISRegisterInputSource(resolvedBundleURL as CFURL)
                invalidateLocalHIToolboxInputSourceState()
                matchedSources = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
            }

            for source in matchedSources {
                _ = TISEnableInputSource(source)
            }
            repopulateSelectableInputSourcesInUIOrderPasteboard()
            postInputSourceChangedNotifications(didSelect: false)
            pumpEventLoop(for: 0.25)
            enabledSource = findEnabledInputSource(filter: filter)
        }

        if enabledSource == nil && waitForUserApprovalTimeout > 0 {
            let deadline = Date(timeIntervalSinceNow: waitForUserApprovalTimeout)
            while enabledSource == nil && Date() < deadline {
                pumpEventLoop(for: 0.25)
                invalidateLocalHIToolboxInputSourceState()
                let installed = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
                if installed.isEmpty {
                    _ = TISRegisterInputSource(resolvedBundleURL as CFURL)
                    invalidateLocalHIToolboxInputSourceState()
                }
                enabledSource = findEnabledInputSource(filter: filter)
            }
        }

        guard let enabledSource else {
            return false
        }

        // Launch the canonical background `IMKServer` process before notifying running apps and
        // `TextInputMenuAgent` so its Mach connection port is ready immediately.
        ensureServerProcessRunning(bundleURL: resolvedBundleURL)

        clearInputSourcePasteboardCaches()
        invalidateLocalHIToolboxInputSourceState()
        CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
        CFPreferencesAppSynchronize("com.apple.inputsources" as CFString)
        repopulateSelectableInputSourcesInUIOrderPasteboard()
        postInputSourceChangedNotifications(didSelect: false)
        pumpEventLoop(for: 0.25)

        if refreshMenuAgentIfSafe() {
            pumpEventLoop(for: 0.50)
            repopulateSelectableInputSourcesInUIOrderPasteboard()
            postInputSourceChangedNotifications(didSelect: false)
            pumpEventLoop(for: 0.15)
        }

        if select {
            invalidateLocalHIToolboxInputSourceState()
            let refreshedSource = findEnabledInputSource(filter: filter) ?? enabledSource
            selectInputSourceReliably(refreshedSource)
            CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
            postInputSourceChangedNotifications(didSelect: true)
            pumpEventLoop(for: 0.45)

            if !isCurrentlySelectedInTIS() {
                invalidateLocalHIToolboxInputSourceState()
                repopulateSelectableInputSourcesInUIOrderPasteboard()
                postInputSourceChangedNotifications(didSelect: false)
                pumpEventLoop(for: 0.10)
                let retrySource = findEnabledInputSource(filter: filter) ?? refreshedSource
                selectInputSourceReliably(retrySource)
                CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
                postInputSourceChangedNotifications(didSelect: true)
                pumpEventLoop(for: 0.25)
            }
        }

        return true
    }

    static func runInputSourceRegistrationHelperAndExit(
        select: Bool,
        postinstallDelay: Bool = false
    ) -> Never {
        let ok = registerAndEnableInputSource(
            select: select,
            initialDelay: postinstallDelay ? 1.50 : 0,
            waitForUserApprovalTimeout: select ? 60.0 : 2.0
        )
        pumpEventLoop(for: 0.25)
        CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
        Darwin._exit(ok ? 0 : 1)
    }

    /// Switches macOS away from `ÔKêyTre` to the user's preferred ASCII keyboard layout before
    /// `preinstall` stops the running `IMKServer` binary, allowing open AppKit apps (such as Xcode)
    /// to cleanly run `deactivateServer:` instead of caching a dead `IMKInputSession` Mach port.
    static func runPrepareForUpgradeHelperAndExit() -> Never {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.accessory)
        if !app.isRunning && !didFinishLaunchingForHelper {
            didFinishLaunchingForHelper = true
            app.finishLaunching()
            pumpEventLoop(for: 0.05)
        }

        invalidateLocalHIToolboxInputSourceState()
        if isCurrentlySelectedInTIS(),
           let asciiSource = preferredFallbackKeyboardLayout() {
            selectInputSourceReliably(asciiSource)
            CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
            postInputSourceChangedNotifications(didSelect: true)
            pumpEventLoop(for: 0.30)
        }
        Darwin._exit(0)
    }

    private static func preferredFallbackKeyboardLayout() -> TISInputSource? {
        if let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            let id = stringProperty(kTISPropertyInputSourceID, of: ascii) ?? ""
            if !isOKeyTreInputSource(sourceID: id, bundleID: stringProperty(kTISPropertyBundleID, of: ascii)) {
                return ascii
            }
        }
        for fallbackID in ["com.apple.keylayout.US", "com.apple.keylayout.ABC"] {
            let filter = [kTISPropertyInputSourceID as String: fallbackID] as CFDictionary
            if let source = findEnabledInputSource(filter: filter) {
                return source
            }
        }
        return nil
    }

    private static func hasOtherRunningOKeyTreInstance() -> Bool {
        let myPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: okeyTreInputSourceID)
            .contains { !$0.isTerminated && $0.processIdentifier != myPID }
    }

    /// Ensures the canonical background `IMKServer` instance of `OKeyTre.app` (separate from this
    /// short-lived CLI registration helper) is running before `TISSelectInputSource` connects to it.
    private static func ensureServerProcessRunning(bundleURL: URL) {
        guard !ProcessInfo.isAutomatedEnvironment,
              FileManager.default.fileExists(atPath: bundleURL.path) else {
            return
        }
        if hasOtherRunningOKeyTreInstance() {
            return
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.createsNewApplicationInstance = true

        var didComplete = false
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async {
                didComplete = true
            }
        }

        let launchDeadline = Date(timeIntervalSinceNow: 2.0)
        while !didComplete && !hasOtherRunningOKeyTreInstance() && Date() < launchDeadline {
            pumpEventLoop(for: 0.05)
        }

        if !hasOtherRunningOKeyTreInstance() {
            let openProcess = Process()
            openProcess.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            openProcess.arguments = ["-n", "-g", "-a", bundleURL.path]
            try? openProcess.run()
            openProcess.waitUntilExit()
        }

        // Give the background `OKeyTre` process a moment to register its `IMKServer` Mach port.
        pumpEventLoop(for: 0.35)
    }

    private static func selectInputSourceReliably(_ source: TISInputSource) {
        let app = NSApplication.shared
        if app.isActive {
            _ = TISSelectInputSource(source)
            pumpEventLoop(for: 0.25)
            if isCurrentlySelectedInTIS() {
                return
            }
        }

        // `TSMSetInputSourceSelected` from a non-key-focus process delegates asynchronously to the
        // frontmost app (`SendInputSourceSelectedMessageToKeyFocusTSM`), which ignores newly
        // upgraded input methods until switched away/back. Focusing an offscreen 1x1 `.titled`
        // `NSTextView` makes this helper the key-focus TSM process so `TSM` commits `ÔKT` directly
        // without flashing a Dock icon.
        let previousFrontApp = NSWorkspace.shared.frontmostApplication
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 1, height: 1),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        window.contentView = textView

        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        pumpEventLoop(for: 0.25)

        if !app.isActive || !window.isKeyWindow {
            _ = app.setActivationPolicy(.regular)
            app.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(textView)
            pumpEventLoop(for: 0.25)
        }

        _ = TISSelectInputSource(source)
        pumpEventLoop(for: 0.30)

        window.orderOut(nil)
        _ = app.setActivationPolicy(.accessory)
        if let previousFrontApp,
           previousFrontApp.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousFrontApp.activate()
            pumpEventLoop(for: 0.15)
        }
    }

    private nonisolated static func isCurrentlySelectedInTIS() -> Bool {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = stringProperty(kTISPropertyInputSourceID, of: current) else {
            return false
        }
        return isOKeyTreInputSource(
            sourceID: id,
            bundleID: stringProperty(kTISPropertyBundleID, of: current)
        )
    }

    private static func closeRunningSystemSettingsForCleanConsentPrompt() {
        let settingsBundleIDs = [
            "com.apple.systempreferences",
            "com.apple.Settings",
            "com.apple.Keyboard-Settings.extension",
        ]
        var terminatedAny = false
        for id in settingsBundleIDs {
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: id)
            where !running.isTerminated {
                _ = running.terminate()
                terminatedAny = true
            }
        }
        if terminatedAny {
            let deadline = Date(timeIntervalSinceNow: 1.5)
            while Date() < deadline {
                let stillOpen = settingsBundleIDs.contains { id in
                    NSRunningApplication.runningApplications(withBundleIdentifier: id)
                        .contains { !$0.isTerminated }
                }
                if !stillOpen { break }
                pumpEventLoop(for: 0.05)
            }
            // Wait for `launchservicesd` / `CoreServicesUIAgent` to evict the terminated System
            // Settings ASN; otherwise `TISEnableInputSource` immediately fails with `procNotFound (-600)`.
            pumpEventLoop(for: 0.50)
        }
        clearKeyboardSettingsExtensionIntlDataCache()
    }

    /// Removes only `KeyboardSettings.appex`'s per-extension `IntlDataCache` copy inside
    /// `$DARWIN_USER_CACHE_DIR/com.apple.Keyboard-Settings.extension/` (never the user's top-level
    /// `IntlDataCache`). Without this, `KeyboardSettings` can stay pinned to a pre-install cache
    /// that lacks `OKeyTre`, dropping `inputSourceToBeEnabled` and hiding `ÔKêyTre` from `+`.
    private nonisolated static func clearKeyboardSettingsExtensionIntlDataCache() {
        let fm = FileManager.default
        var candidateDirs: [URL] = []

        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let len = confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count)
        if len > 0, len <= buffer.count {
            let cacheRoot = String(cString: buffer)
            candidateDirs.append(
                URL(fileURLWithPath: cacheRoot, isDirectory: true)
                    .appendingPathComponent("com.apple.Keyboard-Settings.extension", isDirectory: true)
            )
        }

        let containerCachesDir = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.apple.Keyboard-Settings.extension/Data/Library/Caches", isDirectory: true)
        candidateDirs.append(containerCachesDir)

        for dir in candidateDirs {
            guard let entries = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil
            ) else {
                continue
            }
            for url in entries where url.lastPathComponent.hasPrefix("com.apple.IntlDataCache") {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// HIToolbox pasteboard caches that mirror enabled input source descriptors and selectable UI
    /// order across processes.
    /// Never include `AppleKeyboardInputMethodsPasteboard` (tracks active IMK sessions), never
    /// include `AppleIntlFileCacheModificationDatePasteboard` (clearing it causes sandboxed
    /// processes — which cannot read `/Library/Input Methods` — to rebuild `IntlDataCache`
    /// without third-party input methods), and never delete `$DARWIN_USER_CACHE_DIR/com.apple.IntlDataCache*`.
    nonisolated static let inputSourceCachePasteboardNames: [String] = [
        "AppleEnabledInputSourcesPasteboard",
        "AppleInputSourcesInUIOrderPasteboard",
    ]

    /// Ordered distributed notifications required to refresh both HIToolbox and AppKit across
    /// already-running apps:
    /// 1. `AppleInstalledInputSourcesChangedNotification` (`'isin'`) & `AppleEnabledInputSourcesChangedNotification`
    ///    (`'isen'`) MUST arrive before `kTISNotifyEnabledKeyboardInputSourcesChanged` (`'iekc'`) so
    ///    each app's HIToolbox sets its enabled-cache invalidation flag (`islInvalidateEnabledInputSourceState`)
    ///    before AppKit's `__NSEnabledInputSourcesChangedNotification` recomputes allowed sources
    ///    and sends `SendRestrictEnabledInputSourcesMessageToUIServer` to `TextInputMenuAgent`.
    /// 2. `AppleKeyboardMenuPreferencesChangedNotification` (`'kbdm'`) and
    ///    `AppleKeyboardPreferencesSelectedItemsChangedNotification` (`'kslc'`) refresh menu state
    ///    and active TSM document input method bindings.
    nonisolated static func inputSourceChangedNotificationNames(didSelect: Bool) -> [String] {
        var names: [String] = [
            "AppleInstalledInputSourcesChangedNotification",
            "com.apple.Carbon.TISNotifyInstalledInputSourcesChanged",
            "AppleEnabledInputSourcesChangedNotification",
        ]
        if didSelect {
            names.append("AppleSelectedInputMethodPasteboardInvalidNotification")
            names.append("AppleSelectedInputSourcesChangedNotification")
        }
        names.append("AppleKeyboardMenuPreferencesChangedNotification")
        names.append(kTISNotifyEnabledKeyboardInputSourcesChanged as String)
        names.append("AppleKeyboardPreferencesSelectedItemsChangedNotification")
        if didSelect {
            names.append(kTISNotifySelectedKeyboardInputSourceChanged as String)
        }
        return names
    }

    private nonisolated static func clearInputSourcePasteboardCaches() {
        for name in inputSourceCachePasteboardNames {
            NSPasteboard(name: NSPasteboard.Name(name)).clearContents()
        }
    }

    private nonisolated static func invalidateLocalHIToolboxInputSourceState() {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        if let sym = dlsym(rtldDefault, "_InvalidateAllInputSourceState") {
            typealias InvalidateFn = @convention(c) () -> Void
            let fn = unsafeBitCast(sym, to: InvalidateFn.self)
            fn()
        }
    }

    private nonisolated static func repopulateSelectableInputSourcesInUIOrderPasteboard() {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        if let sym = dlsym(rtldDefault, "_TSMCopySelectableInputSourcesInUIOrder") {
            typealias CopyUIOrderFn = @convention(c) () -> Unmanaged<CFArray>?
            let fn = unsafeBitCast(sym, to: CopyUIOrderFn.self)
            _ = fn()?.takeRetainedValue()
        }
    }

    private nonisolated static func postInputSourceChangedNotifications(didSelect: Bool) {
        let center = CFNotificationCenterGetDistributedCenter()
        for name in inputSourceChangedNotificationNames(didSelect: didSelect) {
            CFNotificationCenterPostNotification(
                center,
                CFNotificationName(name as CFString),
                nil,
                nil,
                true
            )
        }
    }

    /// Restarts `TextInputMenuAgent` at most once when its uptime exceeds `launchd`'s 10-second
    /// `ThrottleInterval`, ensuring the menu bar reloads updated bundle metadata without triggering
    /// a 10-second menu bar disappearance.
    @discardableResult
    private static func refreshMenuAgentIfSafe() -> Bool {
        var restartedAny = false
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextInputMenuAgent")
        where !running.isTerminated {
            if let uptime = processUptimeSeconds(pid: running.processIdentifier), uptime > 11.0 {
                if running.forceTerminate() {
                    restartedAny = true
                }
            }
        }
        return restartedAny
    }
}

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
    private var cocoaSelectionObserver: NSObjectProtocol?

    private init() {
        updateCurrentSource()
        observeSourceChanges()
    }

    deinit {
        if let cocoaSelectionObserver {
            NotificationCenter.default.removeObserver(cocoaSelectionObserver)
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

    func noteIMKControllerActivated(_ controller: AnyObject) {
        activeControllerIDs.insert(ObjectIdentifier(controller))
        lastCheckedSource = nil
        updateCurrentSource()
    }

    func noteIMKControllerDeactivated(_ controller: AnyObject) {
        activeControllerIDs.remove(ObjectIdentifier(controller))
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
    }

    /// Checks whether `com.okeytre.inputmethod.OKeyTre` is actually present in `com.apple.HIToolbox`'s
    /// `AppleEnabledInputSources` array (ground truth for `TextInputMenuAgent` selectability).
    nonisolated static func isPresentInAppleEnabledInputSources() -> Bool {
        CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
        guard let entries = CFPreferencesCopyAppValue(
            "AppleEnabledInputSources" as CFString,
            "com.apple.HIToolbox" as CFString
        ) as? [[String: Any]] else {
            return false
        }
        return entries.contains { entry in
            (entry["Bundle ID"] as? String) == okeyTreInputSourceID
        }
    }

    private nonisolated static func isSourceEnabledPropertyTrue(_ source: TISInputSource) -> Bool {
        guard let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsEnabled) else {
            return false
        }
        return Unmanaged<CFBoolean>.fromOpaque(ptr).takeUnretainedValue() == kCFBooleanTrue
    }

    /// When macOS's `com.apple.inputsources` (`AppleEnabledThirdPartyInputSources`) already holds
    /// user consent (`kTISPropertyInputSourceIsEnabled == true`), `TISEnableInputSource` returns
    /// `noErr` without re-inserting the entry into `com.apple.HIToolbox` -> `AppleEnabledInputSources`
    /// if it was previously removed, causing `[OKT]` to appear grayed out in the Input Menu.
    @discardableResult
    private nonisolated static func syncHIToolboxEnabledEntryIfConsented(_ source: TISInputSource) -> Bool {
        guard isSourceEnabledPropertyTrue(source) else {
            return false
        }
        let domain = "com.apple.HIToolbox" as CFString
        let key = "AppleEnabledInputSources" as CFString
        CFPreferencesAppSynchronize(domain)
        var entries = (CFPreferencesCopyAppValue(key, domain) as? [[String: Any]]) ?? []
        if !entries.contains(where: { ($0["Bundle ID"] as? String) == okeyTreInputSourceID }) {
            entries.append([
                "Bundle ID": okeyTreInputSourceID,
                "InputSourceKind": "Keyboard Input Method",
            ])
            CFPreferencesSetAppValue(key, entries as CFArray, domain)
            CFPreferencesAppSynchronize(domain)
            NSPasteboard(name: NSPasteboard.Name("AppleEnabledInputSourcesPasteboard")).clearContents()
        }
        return true
    }

    /// Registers `/Library/Input Methods/OKeyTre.app` with Carbon TIS, rebuilds the user's
    /// `com.apple.IntlDataCache.le.kbdx` system input source cache, requests macOS's native
    /// Input Source enablement (`TISEnableInputSource`), and — once enabled — selects `OKT`.
    @discardableResult
    static func registerAndEnableInputSource(
        bundleURL: URL? = nil,
        select: Bool = false,
        initialDelay: TimeInterval = 0,
        waitForUserApprovalTimeout: TimeInterval = 0
    ) -> Bool {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.accessory)

        if initialDelay > 0 {
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: initialDelay))
        }

        let systemInstalledURL = URL(fileURLWithPath: "/Library/Input Methods/OKeyTre.app")
        let resolvedBundleURL = bundleURL ?? (
            FileManager.default.fileExists(atPath: systemInstalledURL.path)
                ? systemInstalledURL
                : Bundle.main.bundleURL
        )

        invalidateDiscoveryCaches()
        _ = TISRegisterInputSource(resolvedBundleURL as CFURL)

        let filter: CFDictionary = [
            kTISPropertyInputSourceID as String: okeyTreInputSourceID,
        ] as CFDictionary

        var matchedSources = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
        if matchedSources.isEmpty {
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.45))
            invalidateDiscoveryCaches()
            _ = TISRegisterInputSource(resolvedBundleURL as CFURL)
            matchedSources = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]) ?? []
        }
        guard let primarySource = matchedSources.first else {
            return false
        }

        postInstalledInputSourcesNotifications()
        _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.15))

        // Always call `TISEnableInputSource` whenever `kTISPropertyInputSourceIsEnabled` is false,
        // even if `AppleEnabledInputSources` still contains an entry from a previous install:
        // upgrading an ad-hoc signed bundle changes its CDHash and resets TIS third-party consent,
        // hiding `[ÔKT]` from the Input Menu until `TISEnableInputSource` re-enables it.
        if !syncHIToolboxEnabledEntryIfConsented(primarySource) {
            // On macOS 15+/26+, `System Settings` silently drops CoreServicesUIAgent's Input Source
            // consent sheet if `System Settings` is already open (`aevt,rapp` vs `aevt,oapp`).
            closeRunningSystemSettingsForCleanConsentPrompt()

            for source in matchedSources {
                _ = TISEnableInputSource(source)
            }
            _ = syncHIToolboxEnabledEntryIfConsented(primarySource)
        }

        func refreshEnabledSource() -> TISInputSource? {
            guard let refreshed = (TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource])?.first else {
                return nil
            }
            if syncHIToolboxEnabledEntryIfConsented(refreshed), isPresentInAppleEnabledInputSources() {
                return refreshed
            }
            return nil
        }

        var enabledSource = refreshEnabledSource()
        if enabledSource == nil && waitForUserApprovalTimeout > 0 {
            let deadline = Date(timeIntervalSinceNow: waitForUserApprovalTimeout)
            while enabledSource == nil && Date() < deadline {
                _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.25))
                enabledSource = refreshEnabledSource()
            }
        }

        if let enabledSource {
            NSPasteboard(name: NSPasteboard.Name("AppleInputSourcesInUIOrderPasteboard")).clearContents()
            CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
            postInputSourceChangedNotifications(didSelect: false)
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.15))

            if select {
                selectInputSourceReliably(enabledSource)
                CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
                postInputSourceChangedNotifications(didSelect: true)
            }
            refreshMenuAgents()
        } else {
            refreshMenuAgents()
        }

        return enabledSource != nil
    }

    static func runInputSourceRegistrationHelperAndExit(
        select: Bool,
        postinstallDelay: Bool = false
    ) -> Never {
        let ok = registerAndEnableInputSource(
            select: select,
            initialDelay: postinstallDelay ? 0.65 : 0,
            waitForUserApprovalTimeout: select ? 60.0 : 2.0
        )
        _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.30))
        CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
        Darwin._exit(ok ? 0 : 1)
    }

    private static func selectInputSourceReliably(_ source: TISInputSource) {
        let previousFrontApp = NSWorkspace.shared.frontmostApplication
        _ = TISSelectInputSource(source)
        _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.15))
        if isCurrentlySelectedInTIS() {
            return
        }

        // If the frontmost app was launched before `/Library/Input Methods/OKeyTre.app` existed,
        // delegating selection via `AmKeyFocusProcess() == 0` falls back to U.S.; briefly focus an
        // invisible 1x1 `NSTextView` in this fresh process so `TSM` commits `OKT` directly.
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 1, height: 1),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.alphaValue = 0
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        window.contentView = textView

        _ = NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.12))

        _ = TISSelectInputSource(source)
        _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.15))

        window.orderOut(nil)
        _ = NSApplication.shared.setActivationPolicy(.accessory)
        if let previousFrontApp,
           previousFrontApp.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousFrontApp.activate()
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
        let settingsBundleIDs = ["com.apple.systempreferences", "com.apple.Settings"]
        var terminatedAny = false
        for id in settingsBundleIDs {
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: id)
            where !running.isTerminated {
                _ = running.terminate()
                terminatedAny = true
            }
        }
        guard terminatedAny else { return }
        let deadline = Date(timeIntervalSinceNow: 1.5)
        while Date() < deadline {
            let stillOpen = settingsBundleIDs.contains { id in
                NSRunningApplication.runningApplications(withBundleIdentifier: id)
                    .contains { !$0.isTerminated }
            }
            if !stillOpen { break }
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
    }

    private nonisolated static func invalidateDiscoveryCaches() {
        // Delete stale `$DARWIN_USER_CACHE_DIR/com.apple.IntlDataCache*` files so `HIToolbox`'s
        // `TISFileInterrogator` immediately rescans `/Library/Input Methods` without requiring logout.
        var cacheDirBuf = [CChar](repeating: 0, count: Int(PATH_MAX))
        if confstr(_CS_DARWIN_USER_CACHE_DIR, &cacheDirBuf, cacheDirBuf.count) > 0 {
            let cacheDir = String(cString: cacheDirBuf)
            let fm = FileManager.default
            if let items = try? fm.contentsOfDirectory(atPath: cacheDir) {
                for item in items where item.hasPrefix("com.apple.IntlDataCache") {
                    try? fm.removeItem(atPath: (cacheDir as NSString).appendingPathComponent(item))
                }
            }
        }

        let pasteboardNames = [
            "AppleIntlFileCacheModificationDatePasteboard",
            "AppleInputSourcesInUIOrderPasteboard",
        ]
        for name in pasteboardNames {
            NSPasteboard(name: NSPasteboard.Name(name)).clearContents()
        }
    }

    private nonisolated static func postInstalledInputSourcesNotifications() {
        let center = CFNotificationCenterGetDistributedCenter()
        for name in [
            "com.apple.Carbon.TISNotifyInstalledInputSourcesChanged",
            "AppleInstalledInputSourcesChangedNotification",
        ] {
            CFNotificationCenterPostNotification(
                center,
                CFNotificationName(name as CFString),
                nil,
                nil,
                true
            )
        }
    }

    private nonisolated static func postInputSourceChangedNotifications(didSelect: Bool) {
        let center = CFNotificationCenterGetDistributedCenter()
        postInstalledInputSourcesNotifications()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(kTISNotifyEnabledKeyboardInputSourcesChanged),
            nil,
            nil,
            true
        )
        if didSelect {
            CFNotificationCenterPostNotification(
                center,
                CFNotificationName(kTISNotifySelectedKeyboardInputSourceChanged),
                nil,
                nil,
                true
            )
        }
    }

    private static func refreshMenuAgents() {
        for id in ["com.apple.TextInputMenuAgent", "com.apple.TextInputSwitcher"] {
            for running in NSRunningApplication.runningApplications(withBundleIdentifier: id)
            where !running.isTerminated {
                _ = running.forceTerminate()
            }
        }
    }
}

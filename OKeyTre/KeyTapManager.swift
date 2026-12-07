// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import ApplicationServices
import Carbon
import Combine
import CoreFoundation
import CoreGraphics
import Foundation
import SwiftUI
import os

private nonisolated final class TapPortBox: @unchecked Sendable {
    private struct State {
        var eventTap: CFMachPort?
        var runLoopSource: CFRunLoopSource?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var isInstalled: Bool {
        lock.withLock { state in
            guard let tap = state.eventTap else { return false }
            return CFMachPortIsValid(tap)
        }
    }

    func install(tap: CFMachPort, source: CFRunLoopSource) {
        lock.withLock { state in
            state.eventTap = tap
            state.runLoopSource = source
        }
    }

    func reenableIfPresent() {
        lock.withLock { state in
            if let tap = state.eventTap, CFMachPortIsValid(tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
    }

    @discardableResult
    func tearDown() -> Bool {
        let (tap, source) = lock.withLock { state -> (CFMachPort?, CFMachPortSourceAlias?) in
            let current = (state.eventTap, state.runLoopSource)
            state.eventTap = nil
            state.runLoopSource = nil
            return current
        }
        guard tap != nil || source != nil else { return false }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source {
            CFRunLoopSourceInvalidate(source)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CFMachPortInvalidate(tap)
        }
        return true
    }
}

private typealias CFMachPortSourceAlias = CFRunLoopSource

struct DualShiftDetector {
    private(set) var isLeftShiftPressed = false
    private(set) var isRightShiftPressed = false

    mutating func reset() {
        isLeftShiftPressed = false
        isRightShiftPressed = false
    }

    mutating func shouldTriggerRestore(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        guard flags.contains(.maskShift) else {
            reset()
            return false
        }

        switch keyCode {
        case KeyCodes.leftShiftKeyCode:
            isLeftShiftPressed.toggle()
        case KeyCodes.rightShiftKeyCode:
            isRightShiftPressed.toggle()
        default:
            return false
        }

        guard flags.intersection(.disruptingModifiers).isEmpty else {
            return false
        }

        return isLeftShiftPressed && isRightShiftPressed
    }
}

final class KeyTapManager: ObservableObject {
    static let shared = KeyTapManager()

    nonisolated static let tapModeDefaultsKey = "tapModeEnabled"
    nonisolated static let defaultTapModeEnabled = false

    private nonisolated static let sharedPortBox = TapPortBox()

    @Published private(set) var inputMethodStyle: InputMethodStyle
    @Published private(set) var restoreInvalidWords: Bool
    @Published private(set) var isTapModeEnabled: Bool

    /// True when the `CGEventTap` port is installed, Tap Mode is enabled, macOS Secure Event
    /// Input is NOT active, and the active `InputMethodKit` client does not require direct
    /// `IMKTextInput` replacement (such as Spotlight).
    var isHandlingEventsInTapMode: Bool {
        shouldHandleEventsInTapMode()
    }

    func shouldHandleEventsInTapMode(clientBundleIdentifier: String? = nil) -> Bool {
        guard isTapModeEnabled,
              portBox.isInstalled,
              !IsSecureEventInputEnabled() else {
            return false
        }
        if let clientBundleIdentifier {
            return !InputSourceManager.shouldBypassTapMode(forClientBundleID: clientBundleIdentifier)
        }
        return !InputSourceManager.shared.isTapModeBypassedForActiveClient
    }

    /// True only when ÔKêyTre is the active macOS Input Source.
    var isEffectivelyActive: Bool {
        isActiveInputSource()
    }

    private let magicTag: Int64 = 0xCAFE_BABE
    private nonisolated var portBox: TapPortBox { Self.sharedPortBox }
    private var mouseMonitor: Any?
    private var inputSourceCancellable: AnyCancellable?
    private let isActiveInputSource: () -> Bool
    private var dualShiftDetector = DualShiftDetector()
    private var inputMethodBuffer: InputMethodBuffer

    var styleBinding: Binding<InputMethodStyle> {
        Binding(
            get: { self.inputMethodStyle },
            set: { self.setInputMethodStyle($0) }
        )
    }

    var tapModeBinding: Binding<Bool> {
        Binding(
            get: { self.isTapModeEnabled },
            set: { self.setTapModeEnabled($0) }
        )
    }

    var isDeepIntegrationActive: Bool {
        isTapModeEnabled && PermissionManager.shared.isAccessibilityGranted
    }

    var deepIntegrationBinding: Binding<Bool> {
        Binding(
            get: { self.isDeepIntegrationActive },
            set: { self.requestDeepIntegration($0) }
        )
    }

    func requestDeepIntegration(_ enabled: Bool) {
        if enabled {
            setTapModeEnabled(true)
            PermissionManager.shared.setMonitoringEnabled(true)
            if !PermissionManager.shared.verifyPermissionNow() {
                PermissionManager.shared.openAccessibilitySettings()
            }
        } else {
            setTapModeEnabled(false)
            PermissionManager.shared.setMonitoringEnabled(false)
        }
    }

    static func resolvedTapModeEnabled(from defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: tapModeDefaultsKey) as? Bool ?? defaultTapModeEnabled
    }

    func setTapModeEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        if isTapModeEnabled != enabled {
            isTapModeEnabled = enabled
        }
        defaults.set(enabled, forKey: Self.tapModeDefaultsKey)
        resetTypingState()

        guard defaults === UserDefaults.standard, !ProcessInfo.isAutomatedEnvironment else {
            return
        }
        if enabled {
            PermissionManager.shared.setMonitoringEnabled(true)
            if PermissionManager.shared.verifyPermissionNow() {
                _ = start()
            }
        } else {
            stop()
            PermissionManager.shared.setMonitoringEnabled(false)
        }
    }

    func setInputMethodStyle(_ style: InputMethodStyle, defaults: UserDefaults = .standard) {
        if inputMethodStyle != style {
            inputMethodStyle = style
        }
        inputMethodBuffer.style = style
        defaults.set(style.rawValue, forKey: InputMethodBuffer.inputMethodDefaultsKey)
        dualShiftDetector.reset()
    }

    static func resolvedStyle(from defaults: UserDefaults = .standard) -> InputMethodStyle {
        defaults.string(forKey: InputMethodBuffer.inputMethodDefaultsKey)
            .flatMap(InputMethodStyle.init(rawValue:)) ?? .telex
    }

    var modernTone: Bool {
        get { inputMethodBuffer.modernTone }
        set { inputMethodBuffer.modernTone = newValue }
    }

    var uoHorn: Bool {
        get { inputMethodBuffer.uoHorn }
        set { inputMethodBuffer.uoHorn = newValue }
    }

    var ngToNgh: Bool {
        get { inputMethodBuffer.ngToNgh }
        set { inputMethodBuffer.ngToNgh = newValue }
    }

    var nghToNg: Bool {
        get { inputMethodBuffer.nghToNg }
        set { inputMethodBuffer.nghToNg = newValue }
    }

    var restoreInvalidWordsBinding: Binding<Bool> {
        Binding(
            get: { self.restoreInvalidWords },
            set: { self.setRestoreInvalidWords($0) }
        )
    }

    func setRestoreInvalidWords(_ enabled: Bool, defaults: UserDefaults = .standard) {
        if restoreInvalidWords != enabled {
            restoreInvalidWords = enabled
        }
        inputMethodBuffer.restoreInvalidWords = enabled
        defaults.set(enabled, forKey: InputMethodBuffer.restoreInvalidWordsDefaultsKey)
    }

    var maxBufferSize: Int {
        get { inputMethodBuffer.maxBufferSize }
        set { inputMethodBuffer.maxBufferSize = newValue }
    }

    init(
        defaults: UserDefaults = .standard,
        observeWorkspace: Bool = true,
        isActiveInputSource: (() -> Bool)? = nil
    ) {
        let selected = Self.resolvedStyle(from: defaults)
        let resolvedRestoreInvalid = InputMethodBuffer.resolvedRestoreInvalidWords(from: defaults)
        let resolvedTapMode = Self.resolvedTapModeEnabled(from: defaults)
        let storedMaxSize = defaults.integer(forKey: InputMethodBuffer.maxBufferSizeDefaultsKey)
        self.inputMethodStyle = selected
        self.restoreInvalidWords = resolvedRestoreInvalid
        self.isTapModeEnabled = resolvedTapMode
        if let isActiveInputSource {
            self.isActiveInputSource = isActiveInputSource
        } else if observeWorkspace {
            self.isActiveInputSource = {
                InputSourceManager.shared.refreshIfOKeyTreSelected()
            }
        } else {
            self.isActiveInputSource = { true }
        }
        self.inputMethodBuffer = InputMethodBuffer(
            style: selected,
            modernTone: InputMethodBuffer.resolvedModernTone(from: defaults),
            uoHorn: defaults.bool(forKey: InputMethodBuffer.uoHornDefaultsKey),
            ngToNgh: defaults.bool(forKey: InputMethodBuffer.ngToNghDefaultsKey),
            nghToNg: defaults.bool(forKey: InputMethodBuffer.nghToNgDefaultsKey),
            restoreInvalidWords: resolvedRestoreInvalid,
            maxBufferSize: storedMaxSize > 0 ? storedMaxSize : InputMethodBuffer.defaultMaxBufferSize
        )

        guard observeWorkspace else { return }
        inputSourceCancellable = InputSourceManager.shared.$isOKeyTreSelected
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.resetTypingState()
            }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            InputSourceManager.shared.noteWorkspaceApplicationStateChanged(
                bundleIdentifier: app?.bundleIdentifier,
                terminated: false
            )
            self?.resetTypingState()
            InputSourceManager.shared.updateCurrentSource()
            guard self?.isTapModeEnabled == true,
                  PermissionManager.shared.isAccessibilityGranted else { return }
            if let app {
                CaretTextReader.enableEnhancedUserInterfaceAsync(for: app.processIdentifier)
            }
        }
        workspaceCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                InputSourceManager.shared.noteWorkspaceApplicationStateChanged(
                    bundleIdentifier: app.bundleIdentifier,
                    terminated: true
                )
                CaretTextReader.handleAppTerminated(pid: app.processIdentifier)
            }
        }
    }

    @discardableResult
    nonisolated static func tearDownSharedTapPortImmediately() -> Bool {
        sharedPortBox.tearDown()
    }

    @discardableResult
    nonisolated func tearDownTapPortImmediately() -> Bool {
        portBox.tearDown()
    }

    @discardableResult
    func start() -> Bool {
        guard isTapModeEnabled else {
            stop()
            return false
        }
        if portBox.isInstalled {
            return true
        }

        let eventMask = (1 << CGEventType.keyDown.rawValue) |
                        (1 << CGEventType.flagsChanged.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { (proxy, type, event, _) -> Unmanaged<CGEvent>? in
                MainActor.assumeIsolated {
                    KeyTapManager.shared.handleEvent(proxy: proxy, type: type, event: event)
                }
            },
            userInfo: nil
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            return false
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        portBox.install(tap: tap, source: source)

        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] _ in
                self?.resetTypingState()
            }
        }

        if let frontApp = NSWorkspace.shared.frontmostApplication {
            CaretTextReader.enableEnhancedUserInterfaceAsync(for: frontApp.processIdentifier)
        }
        return true
    }

    func stop() {
        _ = portBox.tearDown()
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
        resetTypingState()
    }

    func resetTypingState() {
        dualShiftDetector.reset()
        inputMethodBuffer.reset()
    }

    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByUserInput || type == .tapDisabledByTimeout {
            resetTypingState()
            if isTapModeEnabled && PermissionManager.shared.verifyPermissionNow() {
                portBox.reenableIfPresent()
            }
            return nil
        }

        guard isTapModeEnabled, portBox.isInstalled, type == .keyDown || type == .flagsChanged else {
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == magicTag {
            return Unmanaged.passUnretained(event)
        }

        if InputSourceManager.shared.isTapModeBypassedForActiveClient {
            resetTypingState()
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags

        if type == .flagsChanged {
            let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            if let action = processFlagsChanged(keyCode: keyCode, flags: flags) {
                postAction(action, proxy: proxy)
            }
            return Unmanaged.passUnretained(event)
        }

        let action = withUnsafeTemporaryAllocation(of: UniChar.self, capacity: 4) { buf in
            var actualLength = 0
            event.keyboardGetUnicodeString(
                maxStringLength: buf.count,
                actualStringLength: &actualLength,
                unicodeString: buf.baseAddress
            )
            let count = min(max(0, actualLength), buf.count)
            return processKeyDown(
                UnsafeBufferPointer(start: buf.baseAddress, count: count),
                flags: flags
            )
        }
        if let action {
            postAction(action, proxy: proxy)
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    func processFlagsChanged(keyCode: CGKeyCode, flags: CGEventFlags) -> InputMethodBuffer.Action? {
        guard isActiveInputSource() else {
            resetTypingState()
            return nil
        }
        if dualShiftDetector.shouldTriggerRestore(keyCode: keyCode, flags: flags) {
            return inputMethodBuffer.restoreCurrentWord()
        }
        return nil
    }

    func processKeyDown(
        _ characters: UnsafeBufferPointer<UniChar>,
        flags: CGEventFlags = []
    ) -> InputMethodBuffer.Action? {
        guard isEffectivelyActive else {
            resetTypingState()
            return nil
        }

        if !flags.contains(.maskShift) {
            dualShiftDetector.reset()
        }

        // Strip `.maskAlternate` when Option-typing curly quotes or punctuation boundaries
        // (e.g. `⌥]` / `⌥[` -> `‘`, `’`, `“`, `”`) so they trigger word-end auto-restoration
        // in `InputMethodBuffer` rather than resetting typing state like `⌥←` or `⌥⌫`.
        let effectiveFlags = IMKSessionEngine.normalizedInputFlags(flags, units: characters)

        // If Command (⌘), Control (⌃), or non-punctuation Option (⌥) is held down (e.g. Cmd+A,
        // Cmd+C, Cmd+V, Ctrl+A, Option+Left), reset the buffer and pass the event through untouched
        // without querying AXUIElement or combining with the existing buffer.
        if !effectiveFlags.intersection(.disruptingModifiers).isEmpty {
            resetTypingState()
            return nil
        }

        return inputMethodBuffer.handleInput(characters, flags: effectiveFlags)
    }

    private func postAction(_ action: InputMethodBuffer.Action, proxy: CGEventTapProxy) {
        let source = CGEventSource(stateID: .combinedSessionState)
        // If text is currently selected (e.g. browser URL bar inline auto-completion), an extra
        // Backspace clears the selected range before deleting `action.backspaceCount` code units.
        let totalBackspaces = action.backspaceCount + (CaretTextReader.getSelectedRangeLength() > 0 ? 1 : 0)
        for _ in 0..<totalBackspaces {
            sendTaggedVirtualKey(keyCode: KeyCodes.backspaceKeyCode, source: source, proxy: proxy)
        }
        if !action.text.isEmpty {
            sendTaggedUnicodeString(action.text, source: source, proxy: proxy)
        }
    }

    private func sendTaggedVirtualKey(
        keyCode: CGKeyCode,
        source: CGEventSource?,
        proxy: CGEventTapProxy
    ) {
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return }

        keyDown.setIntegerValueField(.eventSourceUserData, value: magicTag)
        keyUp.setIntegerValueField(.eventSourceUserData, value: magicTag)

        keyDown.tapPostEvent(proxy)
        keyUp.tapPostEvent(proxy)
    }

    private func sendTaggedUnicodeString(
        _ string: String,
        source: CGEventSource?,
        proxy: CGEventTapProxy
    ) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) else { return }

        event.setIntegerValueField(.eventSourceUserData, value: magicTag)
        let chars = Array(string.utf16)
        event.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: chars)

        event.tapPostEvent(proxy)
    }
}

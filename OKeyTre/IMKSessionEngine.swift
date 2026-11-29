// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import CoreGraphics
import Foundation
import InputMethodKit

protocol IMKTextClientAdapter: AnyObject {
    var bundleIdentifier: String? { get }
    func selectedRange() -> NSRange
    func markedRange() -> NSRange
    func attributedSubstring(from range: NSRange) -> NSAttributedString?
    func insertText(_ string: String, replacementRange: NSRange)
    func setMarkedText(_ string: String, selectionRange: NSRange, replacementRange: NSRange)
    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String)
}

final class LiveIMKTextClient: IMKTextClientAdapter {
    private let client: any IMKTextInput & NSObjectProtocol

    init(_ client: any IMKTextInput & NSObjectProtocol) {
        self.client = client
    }

    var bundleIdentifier: String? {
        client.bundleIdentifier()
    }

    func selectedRange() -> NSRange {
        client.selectedRange()
    }

    func markedRange() -> NSRange {
        client.markedRange()
    }

    func attributedSubstring(from range: NSRange) -> NSAttributedString? {
        client.attributedSubstring(from: range)
    }

    func insertText(_ string: String, replacementRange: NSRange) {
        client.insertText(string as NSString, replacementRange: replacementRange)
    }

    func setMarkedText(_ string: String, selectionRange: NSRange, replacementRange: NSRange) {
        client.setMarkedText(
            string as NSString,
            selectionRange: selectionRange,
            replacementRange: replacementRange
        )
    }

    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String) {
        client.overrideKeyboard(withKeyboardNamed: keyboardUniqueName)
    }
}

/// Pure `InputMethodKit` typing session used whenever Tap Mode (`CGEventTap`) is unavailable
/// (e.g. Accessibility not granted, Tap Mode toggled off, or `Secure Event Input` active).
final class IMKSessionEngine {
    struct Configuration: Equatable {
        var style: InputMethodStyle
        var modernTone: Bool
        var uoHorn: Bool
        var ngToNgh: Bool
        var nghToNg: Bool
        var restoreInvalidWords: Bool
        var maxBufferSize: Int
    }

    nonisolated static let notFoundRange = NSRange(location: NSNotFound, length: NSNotFound)

    private nonisolated static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "dev.warp.Warp",
        "org.alacritty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "com.mitchellh.ghostty",
        "co.zeit.hyper",
    ]

    private let buffer: InputMethodBuffer
    private let configurationProvider: () -> Configuration
    private let onToggleVietnamese: () -> Void
    private var dualShiftDetector = DualShiftDetector()
    private var dualCommandDetector = DualCommandDetector()

    /// Holds ONLY the single active word when typing in Terminal fallback mode, committing
    /// immediately on every word boundary (Space, Return, Tab, punctuation).
    private var markedWordUTF16: [UniChar] = []

    /// Tracks recent printable characters returned as `false` (unhandled) so rapid keystrokes in
    /// async IPC clients (Chromium / Electron) still compute an exact `replacementRange` even if
    /// `selectedRange()` lags behind in-flight key events.
    private var inFlightPassThroughUTF16: [UniChar] = []

    var hasMarkedWord: Bool {
        !markedWordUTF16.isEmpty
    }

    init(
        configurationProvider: @escaping () -> Configuration = {
            let manager = KeyTapManager.shared
            return Configuration(
                style: manager.inputMethodStyle,
                modernTone: manager.modernTone,
                uoHorn: manager.uoHorn,
                ngToNgh: manager.ngToNgh,
                nghToNg: manager.nghToNg,
                restoreInvalidWords: manager.restoreInvalidWords,
                maxBufferSize: manager.maxBufferSize
            )
        },
        onToggleVietnamese: @escaping () -> Void = {
            KeyTapManager.shared.toggleVietnameseEnabled()
        }
    ) {
        self.configurationProvider = configurationProvider
        self.onToggleVietnamese = onToggleVietnamese
        let initial = configurationProvider()
        self.buffer = InputMethodBuffer(
            style: initial.style,
            modernTone: initial.modernTone,
            uoHorn: initial.uoHorn,
            ngToNgh: initial.ngToNgh,
            nghToNg: initial.nghToNg,
            restoreInvalidWords: initial.restoreInvalidWords,
            maxBufferSize: initial.maxBufferSize,
            useAccessibilityCaretReader: false
        )
    }

    nonisolated static func isTerminalClient(
        bundleIdentifier: String?,
        selectedRange: NSRange
    ) -> Bool {
        if let bundleIdentifier, terminalBundleIDs.contains(bundleIdentifier) {
            return true
        }
        return selectedRange.location == NSNotFound
    }

    nonisolated static func cgFlags(from modifierFlags: NSEvent.ModifierFlags) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifierFlags.contains(.shift) {
            flags.insert(.maskShift)
        }
        if modifierFlags.contains(.control) {
            flags.insert(.maskControl)
        }
        if modifierFlags.contains(.option) {
            flags.insert(.maskAlternate)
        }
        if modifierFlags.contains(.command) {
            flags.insert(.maskCommand)
        }
        return flags
    }

    func reset(committingTo client: IMKTextClientAdapter? = nil, includeCommand: Bool = false) {
        if let client {
            commitMarkedWordIfNeeded(to: client)
        } else {
            markedWordUTF16.removeAll()
        }
        inFlightPassThroughUTF16.removeAll()
        dualShiftDetector.reset()
        if includeCommand {
            dualCommandDetector.reset()
        }
        buffer.reset()
    }

    func commitMarkedWordIfNeeded(to client: IMKTextClientAdapter) {
        guard !markedWordUTF16.isEmpty else { return }
        let text = String(utf16CodeUnits: markedWordUTF16, count: markedWordUTF16.count)
        markedWordUTF16.removeAll()
        client.insertText(text, replacementRange: Self.notFoundRange)
    }

    @discardableResult
    func handleFlagsChanged(
        keyCode: CGKeyCode,
        flags: CGEventFlags,
        client: IMKTextClientAdapter
    ) -> Bool {
        if dualCommandDetector.shouldTriggerToggle(keyCode: keyCode, flags: flags) {
            reset(committingTo: client)
            onToggleVietnamese()
            return false
        }

        let config = syncConfiguration()
        guard config.style.isVietnameseEnabled else {
            reset(committingTo: client)
            return false
        }

        if dualShiftDetector.shouldTriggerRestore(keyCode: keyCode, flags: flags) {
            let sel = client.selectedRange()
            if Self.isTerminalClient(bundleIdentifier: client.bundleIdentifier, selectedRange: sel) {
                if !markedWordUTF16.isEmpty, let action = buffer.restoreCurrentWord() {
                    applyActionToMarkedWord(action)
                    presentMarkedWord(in: client)
                }
            } else {
                if buffer.consumeCaretReadRequest() {
                    seedSurroundingText(from: client, caretRange: sel)
                }
                if let action = buffer.restoreCurrentWord(),
                   let replaceRange = utf16ReplacementRange(
                       in: client,
                       caretRange: sel,
                       nfcBackspaceCount: action.backspaceCount
                   ) {
                    inFlightPassThroughUTF16.removeAll()
                    client.insertText(action.text, replacementRange: replaceRange)
                }
            }
        }
        return false
    }

    @discardableResult
    func handleKeyDown(
        characters: String,
        keyCode: CGKeyCode = 0,
        flags: CGEventFlags = [],
        client: IMKTextClientAdapter
    ) -> Bool {
        _ = keyCode
        dualCommandDetector.noteNonModifierKeyDown()

        let config = syncConfiguration()
        guard config.style.isVietnameseEnabled else {
            reset(committingTo: client)
            return false
        }

        if !flags.contains(.maskShift) {
            dualShiftDetector.reset()
        }

        if !flags.intersection(.disruptingModifiers).isEmpty {
            reset(committingTo: client)
            return false
        }

        let units = Array(characters.utf16)
        guard let firstUnit = units.first else {
            return false
        }

        if Self.isNavigationOrEscapeKey(firstUnit) {
            reset(committingTo: client)
            return false
        }

        let selectedRange = client.selectedRange()
        if Self.isTerminalClient(bundleIdentifier: client.bundleIdentifier, selectedRange: selectedRange) {
            inFlightPassThroughUTF16.removeAll()
            return handleTerminalKeyDown(units: units, flags: flags, client: client)
        }
        return handleStandardClientKeyDown(
            units: units,
            selectedRange: selectedRange,
            flags: flags,
            client: client
        )
    }

    private func handleTerminalKeyDown(
        units: [UniChar],
        flags: CGEventFlags,
        client: IMKTextClientAdapter
    ) -> Bool {
        let ch = units[0]

        if markedWordUTF16.isEmpty {
            if ch == 0x007F || ch < 0x0020 || (units.count == 1 && okeytre_is_word_boundary(ch)) {
                buffer.reset()
                return false
            }
        }

        if ch == 0x007F {
            let action = units.withUnsafeBufferPointer { ptr in
                buffer.handleInput(ptr, flags: flags)
            }
            if let action {
                applyActionToMarkedWord(action)
            } else if !markedWordUTF16.isEmpty {
                markedWordUTF16.removeLast()
            }

            if markedWordUTF16.isEmpty {
                client.setMarkedText(
                    "",
                    selectionRange: NSRange(location: 0, length: 0),
                    replacementRange: Self.notFoundRange
                )
                buffer.reset()
            } else {
                presentMarkedWord(in: client)
            }
            return true
        }

        let action = units.withUnsafeBufferPointer { ptr in
            buffer.handleInput(ptr, flags: flags)
        }
        if let action {
            applyActionToMarkedWord(action)
        } else {
            markedWordUTF16.append(contentsOf: units)
        }

        // Return / Enter / Tab: commit the word immediately without consuming the control key
        // so command execution and shell Tab-completion trigger natively.
        if units.count == 1 && Self.isPassThroughCommitKey(ch) {
            if markedWordUTF16.last == ch {
                markedWordUTF16.removeLast()
            }
            commitMarkedWordIfNeeded(to: client)
            buffer.reset()
            return false
        }

        // Space or punctuation: commit word + boundary immediately so Terminal never holds an
        // entire command line in `setMarkedText`.
        if units.count == 1 && okeytre_is_word_boundary(ch) {
            commitMarkedWordIfNeeded(to: client)
            buffer.reset()
            return true
        }

        presentMarkedWord(in: client)
        return true
    }

    private func handleStandardClientKeyDown(
        units: [UniChar],
        selectedRange: NSRange,
        flags: CGEventFlags,
        client: IMKTextClientAdapter
    ) -> Bool {
        if !markedWordUTF16.isEmpty {
            commitMarkedWordIfNeeded(to: client)
        }

        if buffer.consumeCaretReadRequest() {
            seedSurroundingText(from: client, caretRange: selectedRange)
        }

        let action = units.withUnsafeBufferPointer { ptr in
            buffer.handleInput(ptr, flags: flags)
        }

        let firstUnit = units[0]
        guard let action else {
            recordPassThroughUnits(units)
            return false
        }

        // If Return/Enter/Tab triggered auto-restore (e.g. "úer" + Return -> "user\r"), replace
        // only the word before the caret and return `false` so the client still handles Return/Tab.
        if units.count == 1 && Self.isPassThroughCommitKey(firstUnit) {
            var restoredUnits = Array(action.text.utf16)
            if restoredUnits.last == firstUnit {
                restoredUnits.removeLast()
            }
            let restoredWord = String(utf16CodeUnits: restoredUnits, count: restoredUnits.count)
            if let replaceRange = utf16ReplacementRange(
                in: client,
                caretRange: selectedRange,
                nfcBackspaceCount: action.backspaceCount
            ) {
                inFlightPassThroughUTF16.removeAll()
                client.insertText(restoredWord, replacementRange: replaceRange)
            }
            buffer.reset()
            return false
        }

        guard let replaceRange = utf16ReplacementRange(
            in: client,
            caretRange: selectedRange,
            nfcBackspaceCount: action.backspaceCount
        ) else {
            inFlightPassThroughUTF16.removeAll()
            return false
        }

        inFlightPassThroughUTF16.removeAll()
        client.insertText(action.text, replacementRange: replaceRange)
        return true
    }

    private func applyActionToMarkedWord(_ action: InputMethodBuffer.Action) {
        if action.backspaceCount > 0 {
            let removeCount = min(action.backspaceCount, markedWordUTF16.count)
            markedWordUTF16.removeLast(removeCount)
        }
        markedWordUTF16.append(contentsOf: action.text.utf16)
    }

    private func presentMarkedWord(in client: IMKTextClientAdapter) {
        let word = String(utf16CodeUnits: markedWordUTF16, count: markedWordUTF16.count)
        client.setMarkedText(
            word,
            selectionRange: NSRange(location: word.utf16.count, length: 0),
            replacementRange: Self.notFoundRange
        )
    }

    private func recordPassThroughUnits(_ units: [UniChar]) {
        guard units.count == 1 else {
            inFlightPassThroughUTF16.removeAll()
            return
        }
        let ch = units[0]
        if ch == 0x007F {
            if !inFlightPassThroughUTF16.isEmpty {
                inFlightPassThroughUTF16.removeLast()
            }
            return
        }
        if ch >= 0x0020 && !okeytre_is_word_boundary(ch) {
            inFlightPassThroughUTF16.append(ch)
            if inFlightPassThroughUTF16.count > 16 {
                inFlightPassThroughUTF16.removeFirst(inFlightPassThroughUTF16.count - 16)
            }
        } else {
            inFlightPassThroughUTF16.removeAll()
        }
    }

    private func seedSurroundingText(from client: IMKTextClientAdapter, caretRange: NSRange) {
        guard caretRange.location != NSNotFound,
              caretRange.location > 0,
              caretRange.length == 0 else {
            return
        }
        let lookbackLen = min(caretRange.location, 32)
        let queryRange = NSRange(location: caretRange.location - lookbackLen, length: lookbackLen)
        guard let rawSubstring = client.attributedSubstring(from: queryRange)?.string,
              !rawSubstring.isEmpty else {
            return
        }

        let normalized = rawSubstring.precomposedStringWithCanonicalMapping
        let utf16Units = Array(normalized.utf16)
        var wordStart = utf16Units.count
        while wordStart > 0 && !okeytre_is_word_boundary(utf16Units[wordStart - 1]) {
            wordStart -= 1
        }
        let wordSlice = Array(utf16Units[wordStart..<utf16Units.count])
        guard !wordSlice.isEmpty else { return }
        buffer.seedWithSurroundingText(wordSlice, caretOffset: wordSlice.count)
    }

    private func utf16ReplacementRange(
        in client: IMKTextClientAdapter,
        caretRange: NSRange,
        nfcBackspaceCount: Int
    ) -> NSRange? {
        guard caretRange.location != NSNotFound else {
            return nil
        }
        if nfcBackspaceCount <= 0 {
            return caretRange
        }

        let maxLookback = min(caretRange.location, nfcBackspaceCount * 3 + 8)
        let clientBeforeCaret: String? = if maxLookback > 0 {
            client.attributedSubstring(
                from: NSRange(location: caretRange.location - maxLookback, length: maxLookback)
            )?.string
        } else {
            ""
        }

        let lagUTF16 = Self.unseenInFlightTailUTF16Count(
            clientPrefix: clientBeforeCaret,
            inFlightUTF16: inFlightPassThroughUTF16
        )
        let effectiveCaret = caretRange.location + lagUTF16

        if let clientBeforeCaret, lagUTF16 == 0, !clientBeforeCaret.isEmpty {
            var nfcAccumulated = 0
            var rawUTF16Delete = 0
            for cluster in clientBeforeCaret.reversed() {
                let clusterStr = String(cluster)
                rawUTF16Delete += clusterStr.utf16.count
                nfcAccumulated += clusterStr.precomposedStringWithCanonicalMapping.utf16.count
                if nfcAccumulated >= nfcBackspaceCount {
                    let start = max(0, caretRange.location - rawUTF16Delete)
                    let length = (caretRange.location - start) + caretRange.length
                    return NSRange(location: start, length: length)
                }
            }
        }

        guard effectiveCaret >= nfcBackspaceCount else {
            return nil
        }
        let start = effectiveCaret - nfcBackspaceCount
        return NSRange(location: start, length: nfcBackspaceCount + caretRange.length)
    }

    /// Computes how many UTF-16 code units at the tail of `inFlightUTF16` have not yet appeared
    /// at the end of `clientPrefix` (handling async Mojo/IPC keystroke lag in Chromium/Electron).
    nonisolated static func unseenInFlightTailUTF16Count(
        clientPrefix: String?,
        inFlightUTF16: [UniChar]
    ) -> Int {
        guard let clientPrefix, !inFlightUTF16.isEmpty else {
            return 0
        }
        let prefixUnits = Array(clientPrefix.precomposedStringWithCanonicalMapping.utf16)
        if prefixUnits.suffix(inFlightUTF16.count).elementsEqual(inFlightUTF16) {
            return 0
        }
        let maxLag = min(4, inFlightUTF16.count)
        for lag in 1...maxLag {
            let reflectedCount = inFlightUTF16.count - lag
            let reflectedPrefix = inFlightUTF16.prefix(reflectedCount)
            if prefixUnits.suffix(reflectedCount).elementsEqual(reflectedPrefix) {
                return lag
            }
        }
        return 0
    }

    @discardableResult
    private func syncConfiguration() -> Configuration {
        let config = configurationProvider()
        if buffer.style != config.style {
            buffer.style = config.style
        }
        if buffer.modernTone != config.modernTone {
            buffer.modernTone = config.modernTone
        }
        if buffer.uoHorn != config.uoHorn {
            buffer.uoHorn = config.uoHorn
        }
        if buffer.ngToNgh != config.ngToNgh {
            buffer.ngToNgh = config.ngToNgh
        }
        if buffer.nghToNg != config.nghToNg {
            buffer.nghToNg = config.nghToNg
        }
        if buffer.restoreInvalidWords != config.restoreInvalidWords {
            buffer.restoreInvalidWords = config.restoreInvalidWords
        }
        if buffer.maxBufferSize != config.maxBufferSize {
            buffer.maxBufferSize = config.maxBufferSize
        }
        return config
    }

    private nonisolated static func isNavigationOrEscapeKey(_ ch: UniChar) -> Bool {
        ch == 0x001B || (0xF700...0xF8FF).contains(ch)
    }

    private nonisolated static func isPassThroughCommitKey(_ ch: UniChar) -> Bool {
        ch == 0x000D || ch == 0x000A || ch == 0x0003 || ch == 0x0009
    }
}

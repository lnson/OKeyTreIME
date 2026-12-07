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
    private var dualShiftDetector = DualShiftDetector()

    /// Holds ONLY the single active word when typing in Terminal fallback mode, committing
    /// immediately on every word boundary (Space, Return, Tab, punctuation).
    private var markedWordUTF16: [UniChar] = []

    /// Tracks recent printable characters returned as `false` (unhandled) so rapid keystrokes in
    /// async IPC clients (Chromium / Electron) still compute an exact `replacementRange` even if
    /// `selectedRange()` lags behind in-flight key events.
    private var inFlightPassThroughUTF16: [UniChar] = []

    /// Up to 4 NFC UTF-16 code units immediately preceding `inFlightPassThroughUTF16` (from the
    /// most recent `insertText` or caret seed) so lag detection still matches when all in-flight
    /// keystrokes are still queued behind an earlier commit.
    private var anchorTailUTF16: [UniChar] = []

    /// Expected UTF-16 caret location in standard `IMKTextInput` clients after our latest
    /// pass-through keystroke or `insertText` commit, allowing spurious `commitComposition` calls
    /// (e.g. Spotlight refreshing completions after a pause) to preserve active word history.
    private var lastKnownClientCaretLocation: Int?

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
        }
    ) {
        self.configurationProvider = configurationProvider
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

    func reset(committingTo client: IMKTextClientAdapter? = nil) {
        if let client {
            commitMarkedWordIfNeeded(to: client)
        } else {
            markedWordUTF16.removeAll()
        }
        clearInFlightTracking()
        dualShiftDetector.reset()
        buffer.reset()
    }

    /// Handles `IMKInputController.commitComposition(_:)`. Commits and resets any Terminal marked
    /// word, or resets standard clients when the caret/prefix diverged (such as a mouse click into
    /// another word), while preserving the active word buffer if the client merely refreshed inline
    /// autocomplete suggestions at the same caret location (e.g. Spotlight after a 1-second pause).
    func handleCommitComposition(client: IMKTextClientAdapter) {
        if hasMarkedWord {
            reset(committingTo: client)
            return
        }
        let sel = client.selectedRange()
        if let expectedCaret = lastKnownClientCaretLocation,
           sel.location != NSNotFound,
           sel.location == expectedCaret,
           clientPrefixStillMatchesExpectedTail(in: client, caretLocation: sel.location) {
            return
        }
        reset(committingTo: client)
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
        _ = syncConfiguration()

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
                    commitClientInsert(action.text, replacementRange: replaceRange, in: client)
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
        _ = syncConfiguration()

        if !flags.contains(.maskShift) {
            dualShiftDetector.reset()
        }

        let units = Array(characters.utf16)
        // Allow Option-typed punctuation boundaries (e.g. `⌥]` / `⌥[` -> `‘`, `’`, `“`, `”`)
        // to reach `InputMethodBuffer` and trigger word-end auto-restoration, while still treating
        // navigation/editing chords like `⌥←`, `⌥⌫`, `⌘C`, and `⌃A` as disrupting modifiers.
        let effectiveFlags = Self.normalizedInputFlags(flags, units: units)

        if !effectiveFlags.intersection(.disruptingModifiers).isEmpty {
            reset(committingTo: client)
            return false
        }

        guard let firstUnit = units.first else {
            return false
        }

        if Self.isNavigationOrEscapeKey(firstUnit) {
            reset(committingTo: client)
            return false
        }

        let selectedRange = client.selectedRange()
        if Self.isTerminalClient(bundleIdentifier: client.bundleIdentifier, selectedRange: selectedRange) {
            clearInFlightTracking()
            return handleTerminalKeyDown(units: units, flags: effectiveFlags, client: client)
        }
        return handleStandardClientKeyDown(
            units: units,
            selectedRange: selectedRange,
            flags: effectiveFlags,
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
            recordPassThroughUnits(units, caretRange: selectedRange)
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
                commitClientInsert(restoredWord, replacementRange: replaceRange, in: client)
            }
            buffer.reset()
            clearInFlightTracking()
            return false
        }

        guard let replaceRange = utf16ReplacementRange(
            in: client,
            caretRange: selectedRange,
            nfcBackspaceCount: action.backspaceCount
        ) else {
            clearInFlightTracking()
            return false
        }

        commitClientInsert(action.text, replacementRange: replaceRange, in: client)
        return true
    }

    private func clearInFlightTracking() {
        inFlightPassThroughUTF16.removeAll()
        anchorTailUTF16.removeAll()
        lastKnownClientCaretLocation = nil
    }

    private func commitClientInsert(
        _ text: String,
        replacementRange: NSRange,
        in client: IMKTextClientAdapter
    ) {
        inFlightPassThroughUTF16.removeAll()
        let committedUnits = Array(text.precomposedStringWithCanonicalMapping.utf16)
        anchorTailUTF16 = Array(committedUnits.suffix(4))
        if replacementRange.location != NSNotFound {
            lastKnownClientCaretLocation = replacementRange.location + committedUnits.count
        } else {
            lastKnownClientCaretLocation = nil
        }
        client.insertText(text, replacementRange: replacementRange)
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

    private func recordPassThroughUnits(_ units: [UniChar], caretRange: NSRange) {
        guard units.count == 1 else {
            clearInFlightTracking()
            return
        }
        let ch = units[0]
        if ch == 0x007F {
            if !inFlightPassThroughUTF16.isEmpty {
                inFlightPassThroughUTF16.removeLast()
            } else {
                anchorTailUTF16.removeAll()
            }
            if caretRange.length > 0 {
                lastKnownClientCaretLocation = caretRange.location
            } else if let loc = lastKnownClientCaretLocation, loc > 0 {
                lastKnownClientCaretLocation = loc - 1
            } else if caretRange.location != NSNotFound, caretRange.location > 0 {
                lastKnownClientCaretLocation = caretRange.location - 1
            }
            return
        }
        // Track all printable pass-through characters (including `'`, `"`, Space, and punctuation)
        // because they travel over the same async client IPC pipe before `selectedRange()` updates.
        // Any oldest units evicted past the 16-unit cap have already landed and roll into `anchorTailUTF16`.
        if ch >= 0x0020 && !Self.isNavigationOrEscapeKey(ch) {
            inFlightPassThroughUTF16.append(ch)
            if inFlightPassThroughUTF16.count > 16 {
                let overflow = inFlightPassThroughUTF16.count - 16
                anchorTailUTF16.append(contentsOf: inFlightPassThroughUTF16.prefix(overflow))
                if anchorTailUTF16.count > 4 {
                    anchorTailUTF16.removeFirst(anchorTailUTF16.count - 4)
                }
                inFlightPassThroughUTF16.removeFirst(overflow)
            }
            if let loc = lastKnownClientCaretLocation {
                lastKnownClientCaretLocation = loc + 1
            } else if caretRange.location != NSNotFound {
                lastKnownClientCaretLocation = caretRange.location + 1
            }
        } else {
            clearInFlightTracking()
        }
    }

    private func clientPrefixStillMatchesExpectedTail(
        in client: IMKTextClientAdapter,
        caretLocation: Int
    ) -> Bool {
        let expectedTail = anchorTailUTF16 + inFlightPassThroughUTF16
        guard !expectedTail.isEmpty, caretLocation >= expectedTail.count else {
            return false
        }
        let lookback = min(caretLocation, expectedTail.count * 3 + 4)
        guard let rawPrefix = client.attributedSubstring(
            from: NSRange(location: caretLocation - lookback, length: lookback)
        )?.string else {
            return false
        }
        let prefixUnits = Array(rawPrefix.precomposedStringWithCanonicalMapping.utf16)
        return Self.suffixMatches(prefixUnits: prefixUnits, expectedPrefix: expectedTail[...])
    }

    private func seedSurroundingText(from client: IMKTextClientAdapter, caretRange: NSRange) {
        // Allow `caretRange.length > 0` as well so inline-autocomplete suffix selections
        // (e.g. Spotlight or browser address bars highlighting `tho[mas]` at `{location: 3, length: 3}`)
        // still seed the typed prefix `"tho"` immediately before `caretRange.location`.
        // Whole-field selections (`location == 0`) and whole-word selections after a boundary
        // (`"hello [world]"`, where a space precedes `location`) naturally yield an empty prefix.
        guard caretRange.location != NSNotFound,
              caretRange.location > 0 else {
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
        anchorTailUTF16 = Array(utf16Units.suffix(4))
        lastKnownClientCaretLocation = caretRange.location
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
        // Pure insertions (`nfcBackspaceCount == 0`) use `notFoundRange` so async IPC clients
        // insert at the live renderer caret *after* any in-flight pass-through quote or space
        // rather than jumping back to a stale browser-side `caretRange`.
        if nfcBackspaceCount <= 0 {
            return Self.notFoundRange
        }

        let maxLookback = min(
            caretRange.location,
            max(
                nfcBackspaceCount * 3 + 8,
                anchorTailUTF16.count + inFlightPassThroughUTF16.count + 4
            )
        )
        let clientBeforeCaret: String? = if maxLookback > 0 {
            client.attributedSubstring(
                from: NSRange(location: caretRange.location - maxLookback, length: maxLookback)
            )?.string
        } else {
            ""
        }

        let lagUTF16 = Self.unseenInFlightTailUTF16Count(
            clientPrefix: clientBeforeCaret,
            inFlightUTF16: inFlightPassThroughUTF16,
            anchorTailUTF16: anchorTailUTF16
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
        inFlightUTF16: [UniChar],
        anchorTailUTF16: [UniChar] = []
    ) -> Int {
        guard let clientPrefix, !inFlightUTF16.isEmpty else {
            return 0
        }
        let prefixUnits = Array(clientPrefix.precomposedStringWithCanonicalMapping.utf16)
        let fullExpected = anchorTailUTF16 + inFlightUTF16
        if suffixMatches(prefixUnits: prefixUnits, expectedPrefix: fullExpected[...]) {
            return 0
        }
        let maxLag = min(4, inFlightUTF16.count)
        for lag in 1...maxLag {
            let reflectedCount = inFlightUTF16.count - lag
            let expected = anchorTailUTF16 + inFlightUTF16.prefix(reflectedCount)
            if expected.isEmpty {
                if prefixUnits.isEmpty {
                    return lag
                }
                continue
            }
            if suffixMatches(prefixUnits: prefixUnits, expectedPrefix: expected[...]) {
                return lag
            }
        }
        // Fallback if the client mutated text behind `anchorTailUTF16` without resetting IMK.
        if !anchorTailUTF16.isEmpty {
            for lag in 1...maxLag {
                let reflectedCount = inFlightUTF16.count - lag
                if reflectedCount >= 2,
                   suffixMatches(prefixUnits: prefixUnits, expectedPrefix: inFlightUTF16.prefix(reflectedCount)) {
                    return lag
                }
            }
        }
        return 0
    }

    /// Strips `.maskAlternate` when Option-typing a non-ASCII word-boundary punctuation mark
    /// (such as `‘`, `’`, `“`, `”`, `–`, `—`, `…`) so it triggers word-end restoration rather
    /// than resetting the composition buffer.
    nonisolated static func normalizedInputFlags<C: RandomAccessCollection>(
        _ flags: CGEventFlags,
        units: C
    ) -> CGEventFlags where C.Element == UniChar {
        guard flags.contains(.maskAlternate),
              flags.intersection([.maskCommand, .maskControl]).isEmpty,
              units.count == 1,
              let ch = units.first,
              ch >= 0x0080,
              okeytre_is_word_boundary(ch) else {
            return flags
        }
        return flags.subtracting(.maskAlternate)
    }

    private nonisolated static func suffixMatches(
        prefixUnits: [UniChar],
        expectedPrefix: ArraySlice<UniChar>
    ) -> Bool {
        guard prefixUnits.count >= expectedPrefix.count else {
            return false
        }
        let tail = prefixUnits.suffix(expectedPrefix.count)
        return zip(tail, expectedPrefix).allSatisfy(areEquivalentPassThroughUnits)
    }

    /// Matches pass-through characters even if macOS transformed the landed text via
    /// Auto-Capitalization (`t` -> `T`) or Smart Quotes (`'` -> `‘`/`’`, `"` -> `“`/`”`).
    private nonisolated static func areEquivalentPassThroughUnits(_ a: UniChar, _ b: UniChar) -> Bool {
        if a == b {
            return true
        }
        if Self.asciiLower(a) == Self.asciiLower(b) {
            return true
        }
        if Self.isSingleQuoteVariant(a) && Self.isSingleQuoteVariant(b) {
            return true
        }
        if Self.isDoubleQuoteVariant(a) && Self.isDoubleQuoteVariant(b) {
            return true
        }
        return false
    }

    private nonisolated static func asciiLower(_ ch: UniChar) -> UniChar {
        (ch >= 0x0041 && ch <= 0x005A) ? (ch + 0x0020) : ch
    }

    private nonisolated static func isSingleQuoteVariant(_ ch: UniChar) -> Bool {
        ch == 0x0027 || (0x2018...0x201B).contains(ch) || ch == 0x02B9 || ch == 0x02BC
    }

    private nonisolated static func isDoubleQuoteVariant(_ ch: UniChar) -> Bool {
        ch == 0x0022 || (0x201C...0x201F).contains(ch) || ch == 0x00AB || ch == 0x00BB || ch == 0x02BA || ch == 0x02EE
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

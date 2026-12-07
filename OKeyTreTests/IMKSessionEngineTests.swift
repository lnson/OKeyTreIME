// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import OKeyTre

@MainActor
private final class MockIMKTextClient: IMKTextClientAdapter {
    var bundleIdentifier: String?
    var storeAsNFD: Bool = false

    private(set) var committedUTF16: [UniChar] = []
    private(set) var markedUTF16: [UniChar] = []
    private(set) var caretLocation: Int = 0
    private(set) var selectedLength: Int = 0
    private(set) var overriddenKeyboard: String?
    var reportNotFoundSelection: Bool = false

    /// Simulates async Chromium/Electron IPC lag by holding pass-through keystrokes in a FIFO
    /// queue before reflecting them in `selectedRange()` / `attributedSubstring(from:)`.
    var simulatedPassThroughLagCount: Int = 0
    private var pendingPassThroughQueue: [String] = []

    init(
        bundleIdentifier: String? = "com.apple.TextEdit",
        initialText: String = "",
        storeAsNFD: Bool = false,
        reportNotFoundSelection: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.storeAsNFD = storeAsNFD
        self.reportNotFoundSelection = reportNotFoundSelection
        let normalized = storeAsNFD
            ? initialText.decomposedStringWithCanonicalMapping
            : initialText.precomposedStringWithCanonicalMapping
        self.committedUTF16 = Array(normalized.utf16)
        self.caretLocation = self.committedUTF16.count
    }

    var text: String {
        flushPendingPassThrough()
        let base = String(utf16CodeUnits: committedUTF16, count: committedUTF16.count)
        return base.precomposedStringWithCanonicalMapping
    }

    var rawStoredUTF16Count: Int {
        committedUTF16.count
    }

    var markedString: String {
        String(utf16CodeUnits: markedUTF16, count: markedUTF16.count)
    }

    func moveCaret(to utf16Offset: Int) {
        flushPendingPassThrough()
        caretLocation = max(0, min(utf16Offset, committedUTF16.count))
        selectedLength = 0
    }

    /// Simulates an async inline autocomplete suffix appended after the user-typed prefix
    /// (such as Spotlight or browser address bar completing `"tho"` -> `"tho[mas]"`).
    func attachInlineCompletionSuffix(_ suffix: String) {
        flushPendingPassThrough()
        let formatted = storeAsNFD
            ? suffix.decomposedStringWithCanonicalMapping
            : suffix.precomposedStringWithCanonicalMapping
        let units = Array(formatted.utf16)
        let start = max(0, min(caretLocation, committedUTF16.count))
        let end = max(start, min(caretLocation + selectedLength, committedUTF16.count))
        committedUTF16.replaceSubrange(start..<end, with: units)
        caretLocation = start
        selectedLength = units.count
    }

    func selectedRange() -> NSRange {
        if reportNotFoundSelection {
            return IMKSessionEngine.notFoundRange
        }
        return NSRange(location: caretLocation, length: selectedLength)
    }

    func markedRange() -> NSRange {
        guard !markedUTF16.isEmpty else {
            return IMKSessionEngine.notFoundRange
        }
        return NSRange(location: caretLocation, length: markedUTF16.count)
    }

    func attributedSubstring(from range: NSRange) -> NSAttributedString? {
        guard range.location != NSNotFound,
              range.location >= 0,
              range.location + range.length <= committedUTF16.count else {
            return nil
        }
        let slice = Array(committedUTF16[range.location..<(range.location + range.length)])
        return NSAttributedString(string: String(utf16CodeUnits: slice, count: slice.count))
    }

    func insertText(_ string: String, replacementRange: NSRange) {
        // In real Chromium/Electron, `ImeCommitText` executes on the FIFO input pipe AFTER
        // any earlier pass-through `RawKeyDown` events have already been applied in the renderer.
        flushPendingPassThrough()

        markedUTF16.removeAll()
        let formatted = storeAsNFD
            ? string.decomposedStringWithCanonicalMapping
            : string.precomposedStringWithCanonicalMapping
        let newUnits = Array(formatted.utf16)

        if replacementRange.location != NSNotFound {
            let start = max(0, min(replacementRange.location, committedUTF16.count))
            let end = max(start, min(replacementRange.location + replacementRange.length, committedUTF16.count))
            committedUTF16.replaceSubrange(start..<end, with: newUnits)
            caretLocation = start + newUnits.count
            selectedLength = 0
        } else {
            let start = max(0, min(caretLocation, committedUTF16.count))
            let end = max(start, min(caretLocation + selectedLength, committedUTF16.count))
            committedUTF16.replaceSubrange(start..<end, with: newUnits)
            caretLocation = start + newUnits.count
            selectedLength = 0
        }
    }

    func setMarkedText(_ string: String, selectionRange: NSRange, replacementRange: NSRange) {
        _ = selectionRange
        _ = replacementRange
        markedUTF16 = Array(string.utf16)
    }

    func overrideKeyboard(withKeyboardNamed keyboardUniqueName: String) {
        overriddenKeyboard = keyboardUniqueName
    }

    func applyUnhandledKeyDown(_ characters: String) {
        if characters == "\u{007F}" {
            flushPendingPassThrough()
            if caretLocation > 0 {
                committedUTF16.remove(at: caretLocation - 1)
                caretLocation -= 1
            }
            return
        }
        if simulatedPassThroughLagCount > 0 {
            pendingPassThroughQueue.append(characters)
            while pendingPassThroughQueue.count > simulatedPassThroughLagCount {
                let oldest = pendingPassThroughQueue.removeFirst()
                insertLiteral(oldest)
            }
        } else {
            insertLiteral(characters)
        }
    }

    func flushPendingPassThrough() {
        while !pendingPassThroughQueue.isEmpty {
            let next = pendingPassThroughQueue.removeFirst()
            insertLiteral(next)
        }
    }

    private func insertLiteral(_ characters: String) {
        let formatted = storeAsNFD
            ? characters.decomposedStringWithCanonicalMapping
            : characters.precomposedStringWithCanonicalMapping
        let units = Array(formatted.utf16)
        let start = max(0, min(caretLocation, committedUTF16.count))
        let end = max(start, min(caretLocation + selectedLength, committedUTF16.count))
        committedUTF16.replaceSubrange(start..<end, with: units)
        caretLocation = start + units.count
        selectedLength = 0
    }
}

@MainActor
struct IMKSessionEngineTests {

    private func makeDefaultConfig(style: InputMethodStyle = .telex) -> IMKSessionEngine.Configuration {
        IMKSessionEngine.Configuration(
            style: style,
            modernTone: true,
            uoHorn: true,
            ngToNgh: false,
            nghToNg: false,
            restoreInvalidWords: true,
            maxBufferSize: InputMethodBuffer.defaultMaxBufferSize
        )
    }

    private func typeString(
        _ input: String,
        into client: MockIMKTextClient,
        using engine: IMKSessionEngine
    ) {
        for scalar in input.unicodeScalars {
            let str = String(scalar)
            let handled = engine.handleKeyDown(characters: str, client: client)
            if !handled {
                client.applyUnhandledKeyDown(str)
            }
        }
    }

    @Test("IMKSessionEngine transforms Vietnamese, auto-restores English words, and preserves Return/Tab in standard clients")
    func standardClientTypingAndPassThroughReturnTab() {
        let config = makeDefaultConfig(style: .telex)
        let engine = IMKSessionEngine(configurationProvider: { config })
        let client = MockIMKTextClient(bundleIdentifier: "com.apple.Notes")

        typeString("moojt window mowis cho user, tieengs vieetj! ", into: client, using: engine)
        #expect(client.text == "một window mới cho user, tiếng việt! ")
        #expect(!engine.hasMarkedWord)

        let quoteClient = MockIMKTextClient(bundleIdentifier: "com.apple.Notes")
        engine.reset(committingTo: quoteClient)
        typeString("'user' \"house\" 'lexi' \"boot\" 'tieengs' \"vieetj\"", into: quoteClient, using: engine)
        #expect(quoteClient.text == "'user' \"house\" 'lexi' \"boot\" 'tiếng' \"việt\"")

        // Option-typed curly quotes (`Option+]` / `Option+[`) also restore non-Vietnamese words.
        let curlyClient = MockIMKTextClient(bundleIdentifier: "com.apple.Notes")
        typeString("lexi", into: curlyClient, using: engine)
        #expect(curlyClient.text == "lẽi")
        let closeSingleHandled = engine.handleKeyDown(
            characters: "’",
            flags: [.maskAlternate, .maskShift],
            client: curlyClient
        )
        #expect(closeSingleHandled)
        #expect(curlyClient.text == "lexi’")

        // Return and Tab pass through (`return false`) so native Send / Submit / Autocomplete
        // handlers in chat apps and IDEs fire without consuming the keystroke.
        let chatClient = MockIMKTextClient(bundleIdentifier: "com.tinyspeck.slackmacgap")
        typeString("tieengs", into: chatClient, using: engine)
        #expect(chatClient.text == "tiếng")

        let returnConsumed = engine.handleKeyDown(characters: "\r", client: chatClient)
        #expect(!returnConsumed)
        #expect(chatClient.text == "tiếng")

        let tabConsumed = engine.handleKeyDown(characters: "\t", client: chatClient)
        #expect(!tabConsumed)
        #expect(chatClient.text == "tiếng")
    }

    @Test("IMKSessionEngine handles NFD-decomposed client buffers and seeds surrounding text after caret movement")
    func nfdClientAndSurroundingTextSeeding() {
        let config = makeDefaultConfig(style: .telex)
        let engine = IMKSessionEngine(configurationProvider: { config })
        let nfdClient = MockIMKTextClient(
            bundleIdentifier: "org.mozilla.firefox",
            storeAsNFD: true
        )

        typeString("tieengs", into: nfdClient, using: engine)
        #expect(nfdClient.text == "tiếng")
        // Verify NFD storage actually expanded "ế" into 3 UTF-16 code units ("tiếng" -> 7 UTF-16 units).
        #expect(nfdClient.rawStoredUTF16Count == 7)

        // Simulate clicking at the end of an existing word ("tiêng") and typing 's' -> "tiếng".
        let seededClient = MockIMKTextClient(
            bundleIdentifier: "com.apple.TextEdit",
            initialText: "xin chào tiêng",
            storeAsNFD: true
        )
        engine.reset(committingTo: seededClient)
        typeString("s", into: seededClient, using: engine)
        #expect(seededClient.text == "xin chào tiếng")
    }

    @Test("IMKSessionEngine compensates for async Chromium/Electron selectedRange IPC lag during rapid typing")
    func asyncElectronIPCLagCompensation() {
        let config = makeDefaultConfig(style: .telex)
        let engine = IMKSessionEngine(configurationProvider: { config })
        let electronClient = MockIMKTextClient(bundleIdentifier: "com.google.Chrome")
        electronClient.simulatedPassThroughLagCount = 2

        typeString("tieengs vieetj", into: electronClient, using: engine)
        #expect(electronClient.text == "tiếng việt")

        let quotedElectronClient = MockIMKTextClient(bundleIdentifier: "com.google.Chrome")
        quotedElectronClient.simulatedPassThroughLagCount = 3
        engine.reset(committingTo: quotedElectronClient)
        typeString("'user' \"lexi\" 'house' \"tieengs\"", into: quotedElectronClient, using: engine)
        #expect(quotedElectronClient.text == "'user' \"lexi\" 'house' \"tiếng\"")

        // Smart quotes (`"` -> `“`) and auto-capitalization (`t` -> `T`) do not cause false lag shifts.
        #expect(
            IMKSessionEngine.unseenInFlightTailUTF16Count(
                clientPrefix: "“ti",
                inFlightUTF16: Array("\"tie".utf16)
            ) == 1
        )
        #expect(
            IMKSessionEngine.unseenInFlightTailUTF16Count(
                clientPrefix: "Tie",
                inFlightUTF16: Array("tie".utf16)
            ) == 0
        )
    }

    @Test("IMKSessionEngine supports Dual-Shift raw-word restore without Accessibility")
    func dualShiftInIMKMode() {
        let config = makeDefaultConfig(style: .telex)
        let engine = IMKSessionEngine(configurationProvider: { config })
        let client = MockIMKTextClient(bundleIdentifier: "com.apple.Safari")

        typeString("tieengs", into: client, using: engine)
        #expect(client.text == "tiếng")

        // Left Shift + Right Shift restores "tiếng" -> "tieengs".
        _ = engine.handleFlagsChanged(keyCode: KeyCodes.leftShiftKeyCode, flags: .maskShift, client: client)
        _ = engine.handleFlagsChanged(keyCode: KeyCodes.rightShiftKeyCode, flags: .maskShift, client: client)
        _ = engine.handleFlagsChanged(keyCode: KeyCodes.rightShiftKeyCode, flags: .maskShift, client: client)
        _ = engine.handleFlagsChanged(keyCode: KeyCodes.leftShiftKeyCode, flags: [], client: client)
        #expect(client.text == "tieengs")
    }

    @Test("IMKSessionEngine Terminal fallback commits immediately on word boundaries and never holds whole lines in marked text")
    func terminalImmediateWordBoundaryCommit() {
        let config = makeDefaultConfig(style: .telex)
        let engine = IMKSessionEngine(configurationProvider: { config })
        let terminal = MockIMKTextClient(
            bundleIdentifier: "com.apple.Terminal",
            reportNotFoundSelection: true
        )

        // When marked buffer is empty, Space, Return, Tab, Backspace, and flags pass straight through.
        #expect(!engine.handleKeyDown(characters: " ", client: terminal))
        #expect(!engine.handleKeyDown(characters: "\r", client: terminal))
        #expect(!engine.handleKeyDown(characters: "\t", client: terminal))
        #expect(!engine.handleKeyDown(characters: "\u{007F}", client: terminal))
        #expect(!engine.handleKeyDown(characters: "-", client: terminal))

        // Typing a word composes in `markedString`, then commits IMMEDIATELY on Space.
        for ch in "tieengs" {
            let handled = engine.handleKeyDown(characters: String(ch), client: terminal)
            #expect(handled)
        }
        #expect(terminal.markedString == "tiếng")
        #expect(terminal.text == "")
        #expect(engine.hasMarkedWord)

        let spaceHandled = engine.handleKeyDown(characters: " ", client: terminal)
        #expect(spaceHandled)
        #expect(!engine.hasMarkedWord)
        #expect(terminal.markedString == "")
        #expect(terminal.text == "tiếng ")

        // Tab commits the current word and returns `false` so shell Tab-completion runs.
        for ch in "vieetj" {
            _ = engine.handleKeyDown(characters: String(ch), client: terminal)
        }
        #expect(terminal.markedString == "việt")
        let tabConsumed = engine.handleKeyDown(characters: "\t", client: terminal)
        #expect(!tabConsumed)
        #expect(!engine.hasMarkedWord)
        #expect(terminal.text == "tiếng việt")
    }

    @Test("OKeyTreIMKController builds localized [OKT] menu with style checkmarks and Deep Integration option")
    func buildOKTInputMenu() throws {
        let suiteName = "com.okeytre.tests.menu.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keyTap = KeyTapManager(defaults: defaults, observeWorkspace: false)
        keyTap.setInputMethodStyle(.vni, defaults: defaults)

        let menu = OKeyTreIMKController.buildInputMenu(
            target: nil,
            language: .english,
            keyTapManager: keyTap
        )
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles.contains("Telex"))
        #expect(titles.contains("VNI"))
        #expect(titles.contains("VIQR"))
        #expect(!titles.contains("Off"))
        #expect(titles.contains("Auto-Restore Non-Vietnamese Words"))
        #expect(titles.contains("Enable Deep Integration"))
        #expect(titles.contains("Language"))
        #expect(titles.contains("Feature Showcase..."))
        #expect(titles.contains("Settings..."))

        let vniItem = try #require(menu.items.first(where: { $0.title == "VNI" }))
        let telexItem = try #require(menu.items.first(where: { $0.title == "Telex" }))
        let deepItem = try #require(menu.items.first(where: { $0.title == "Enable Deep Integration" }))
        let languageItem = try #require(menu.items.first(where: { $0.title == "Language" }))
        let languageSubmenu = try #require(languageItem.submenu)
        #expect(vniItem.state == .on)
        #expect(telexItem.state == .off)
        #expect(deepItem.state == .off)

        let languageTitles = languageSubmenu.items.map(\.title)
        #expect(languageTitles == ["System Default", "Tiếng Việt", "English"])
        let systemLangItem = try #require(languageSubmenu.items.first(where: { $0.title == "System Default" }))
        let viLangItem = try #require(languageSubmenu.items.first(where: { $0.title == "Tiếng Việt" }))
        let enLangItem = try #require(languageSubmenu.items.first(where: { $0.title == "English" }))
        #expect(systemLangItem.state == .off)
        #expect(viLangItem.state == .off)
        #expect(enLangItem.state == .on)

        // Top-level and submenu items MUST share `#selector(handleMenuCommand(_:))` so
        // `_IMKServerModern`'s shallow `[actions containsObject:]` check passes on submenu clicks.
        let sharedSelector = #selector(OKeyTreIMKController.handleMenuCommand(_:))
        #expect(telexItem.action == sharedSelector)
        #expect(systemLangItem.action == sharedSelector)
        #expect(viLangItem.action == sharedSelector)
        #expect(enLangItem.action == sharedSelector)

        let viCommand = try #require(viLangItem.representedObject as? OKeyTreIMKController.MenuCommand)
        #expect(viCommand == .selectLanguage(.vietnamese))
        OKeyTreIMKController.performMenuCommand(viCommand, defaults: defaults, keyTapManager: keyTap)
        #expect(AppLanguage.resolved(from: defaults) == .vietnamese)

        let viMenu = OKeyTreIMKController.buildInputMenu(
            target: nil,
            language: .vietnamese,
            keyTapManager: keyTap
        )
        let viTitles = viMenu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(viTitles.contains("Bật tích hợp sâu"))
        #expect(viTitles.contains("Ngôn ngữ"))
        let viLanguageSubmenu = try #require(viMenu.items.first(where: { $0.title == "Ngôn ngữ" })?.submenu)
        #expect(viLanguageSubmenu.items.map(\.title) == ["Theo hệ thống", "Tiếng Việt", "English"])
        let viSelectedItem = try #require(viLanguageSubmenu.items.first(where: { $0.title == "Tiếng Việt" }))
        #expect(viSelectedItem.state == .on)
    }

    @Test("Spotlight bypasses CGEventTap and transforms delayed 'tho' -> 'thô' -> 'thố' across async inline completions")
    func spotlightTapBypassAndDelayedInlineCompletion() {
        let spotlightController = NSObject()
        let terminalController = NSObject()
        defer {
            InputSourceManager.shared.noteIMKControllerDeactivated(spotlightController)
            InputSourceManager.shared.noteIMKControllerDeactivated(terminalController)
        }

        #expect(InputSourceManager.shouldBypassTapMode(forClientBundleID: "com.apple.Spotlight"))
        #expect(InputSourceManager.shouldBypassTapMode(forClientBundleID: "com.apple.campo"))
        #expect(!InputSourceManager.shouldBypassTapMode(forClientBundleID: "com.apple.Terminal"))

        InputSourceManager.shared.noteIMKControllerActivated(
            spotlightController,
            clientBundleIdentifier: "com.apple.Spotlight"
        )
        #expect(InputSourceManager.shared.isTapModeBypassedForActiveClient)

        // Switching to another IMK client or workspace app clears the Spotlight Tap-Mode bypass.
        InputSourceManager.shared.noteIMKControllerActivated(
            terminalController,
            clientBundleIdentifier: "com.apple.Terminal"
        )
        #expect(!InputSourceManager.shared.isTapModeBypassedForActiveClient)

        InputSourceManager.shared.noteIMKClientEvent(
            controller: spotlightController,
            clientBundleIdentifier: "com.apple.Spotlight"
        )
        #expect(InputSourceManager.shared.isTapModeBypassedForActiveClient)
        InputSourceManager.shared.noteWorkspaceApplicationStateChanged(
            bundleIdentifier: "com.google.Chrome",
            terminated: false
        )
        #expect(!InputSourceManager.shared.isTapModeBypassedForActiveClient)

        // 1. Reproduce user scenario: type "tho", wait ~1s (Spotlight attaches completion + calls
        //    commitComposition), type "o" -> "thô", wait ~1s, type "s" -> "thố".
        let config = makeDefaultConfig(style: .telex)
        let engine = IMKSessionEngine(configurationProvider: { config })
        let spotlight = MockIMKTextClient(bundleIdentifier: "com.apple.Spotlight")

        typeString("tho", into: spotlight, using: engine)
        #expect(spotlight.text == "tho")

        spotlight.attachInlineCompletionSuffix("mas")
        engine.handleCommitComposition(client: spotlight)
        #expect(spotlight.selectedRange() == NSRange(location: 3, length: 3))

        typeString("o", into: spotlight, using: engine)
        #expect(spotlight.text == "thô")
        #expect(spotlight.selectedRange() == NSRange(location: 3, length: 0))

        spotlight.attachInlineCompletionSuffix("ng báo")
        engine.handleCommitComposition(client: spotlight)
        #expect(spotlight.selectedRange() == NSRange(location: 3, length: 6))

        typeString("s", into: spotlight, using: engine)
        #expect(spotlight.text == "thố")
        #expect(spotlight.selectedRange() == NSRange(location: 3, length: 0))

        // 2. Even after a hard `reset()`, `seedSurroundingText` still seeds `"tho"` before a
        //    non-empty inline-completion selection (`tho[mas]`) while ignoring whole-word selection.
        engine.reset()
        spotlight.attachInlineCompletionSuffix("ng")
        #expect(spotlight.selectedRange() == NSRange(location: 3, length: 2))
        typeString("f", into: spotlight, using: engine)
        #expect(spotlight.text == "thồ")

        // 3. Raw keystroke restoration survives spurious `commitComposition` after a pause
        //    (`"lẽi"` -> completion `"lẽi[con]"` + `commitComposition` -> Space -> `"lexi "`),
        //    while genuine caret movement on `commitComposition` resets and re-seeds the buffer.
        let englishSpotlight = MockIMKTextClient(bundleIdentifier: "com.apple.Spotlight")
        engine.reset(committingTo: englishSpotlight)
        typeString("lexi", into: englishSpotlight, using: engine)
        #expect(englishSpotlight.text == "lẽi")

        englishSpotlight.attachInlineCompletionSuffix("con")
        engine.handleCommitComposition(client: englishSpotlight)
        typeString(" ", into: englishSpotlight, using: engine)
        #expect(englishSpotlight.text == "lexi ")

        englishSpotlight.moveCaret(to: 2)
        engine.handleCommitComposition(client: englishSpotlight)
        typeString("s", into: englishSpotlight, using: engine)
        #expect(englishSpotlight.text == "léxi ")
    }
}

// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import CoreGraphics
import Foundation
import InputMethodKit

@objc(OKeyTreIMKController)
final class OKeyTreIMKController: IMKInputController {
    private static let usKeyboardLayoutID = "com.apple.keylayout.US"

    private let sessionEngine = IMKSessionEngine()

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        if let textClient = Self.wrapClient(sender) {
            textClient.overrideKeyboard(withKeyboardNamed: Self.usKeyboardLayoutID)
        }
        InputSourceManager.shared.noteIMKControllerActivated(self)
        KeyTapManager.shared.resetTypingState(includeCommand: true)
        sessionEngine.reset(includeCommand: true)
    }

    override func deactivateServer(_ sender: Any!) {
        if let textClient = Self.wrapClient(sender) {
            sessionEngine.reset(committingTo: textClient, includeCommand: true)
        } else {
            sessionEngine.reset(includeCommand: true)
        }
        KeyTapManager.shared.resetTypingState(includeCommand: true)
        InputSourceManager.shared.noteIMKControllerDeactivated(self)
        super.deactivateServer(sender)
    }

    override func commitComposition(_ sender: Any!) {
        if let textClient = Self.wrapClient(sender) {
            sessionEngine.reset(committingTo: textClient)
        } else {
            sessionEngine.reset()
        }
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        let mask: NSEvent.EventTypeMask = [
            .keyDown,
            .flagsChanged,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown,
        ]
        return Int(mask.rawValue)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }

        // When Tap Mode (`CGEventTap`) is actively handling keystrokes upstream in `WindowServer`
        // (Accessibility granted, Tap Mode enabled, and `Secure Event Input` off), flush any
        // leftover IMK marked text and pass events straight through with zero underline.
        if KeyTapManager.shared.isHandlingEventsInTapMode {
            if sessionEngine.hasMarkedWord, let textClient = Self.wrapClient(sender) {
                sessionEngine.reset(committingTo: textClient, includeCommand: true)
            }
            return false
        }

        guard let textClient = Self.wrapClient(sender) else {
            return false
        }

        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            sessionEngine.reset(committingTo: textClient)
            return false

        case .flagsChanged:
            let flags = IMKSessionEngine.cgFlags(from: event.modifierFlags)
            return sessionEngine.handleFlagsChanged(
                keyCode: CGKeyCode(event.keyCode),
                flags: flags,
                client: textClient
            )

        case .keyDown:
            let flags = IMKSessionEngine.cgFlags(from: event.modifierFlags)
            return sessionEngine.handleKeyDown(
                characters: event.characters ?? "",
                keyCode: CGKeyCode(event.keyCode),
                flags: flags,
                client: textClient
            )

        default:
            return false
        }
    }

    override func menu() -> NSMenu! {
        Self.buildInputMenu(target: self)
    }

    static func buildInputMenu(
        target: AnyObject?,
        language: AppLanguage = .current,
        keyTapManager: KeyTapManager = .shared,
        permissionManager: PermissionManager = .shared,
        updateManager: UpdateManager = .shared
    ) -> NSMenu {
        let menu = NSMenu(title: "ÔKêyTre")
        menu.autoenablesItems = false

        if let release = updateManager.visibleAvailableRelease {
            let noticeItem = NSMenuItem(
                title: language.localized("menu.update_available.title", release.displayVersion),
                action: nil,
                keyEquivalent: ""
            )
            noticeItem.isEnabled = false
            menu.addItem(noticeItem)

            let downloadItem = NSMenuItem(
                title: language.localized("action.download_update"),
                action: #selector(OKeyTreIMKController.downloadUpdateFromMenu(_:)),
                keyEquivalent: ""
            )
            downloadItem.target = target
            menu.addItem(downloadItem)

            let skipItem = NSMenuItem(
                title: language.localized("action.skip_version"),
                action: #selector(OKeyTreIMKController.skipUpdateFromMenu(_:)),
                keyEquivalent: ""
            )
            skipItem.target = target
            menu.addItem(skipItem)

            menu.addItem(.separator())
        }

        let styleSpecs: [(InputMethodStyle, Selector)] = [
            (.telex, #selector(OKeyTreIMKController.selectTelexMode(_:))),
            (.vni, #selector(OKeyTreIMKController.selectVNIMode(_:))),
            (.viqr, #selector(OKeyTreIMKController.selectVIQRMode(_:))),
            (.off, #selector(OKeyTreIMKController.selectOffMode(_:))),
        ]
        for (style, selector) in styleSpecs {
            let item = NSMenuItem(
                title: style.displayName(in: language),
                action: selector,
                keyEquivalent: ""
            )
            item.target = target
            item.state = (keyTapManager.inputMethodStyle == style) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let restoreItem = NSMenuItem(
            title: language.localized("menu.restore_invalid_words"),
            action: #selector(OKeyTreIMKController.toggleRestoreInvalidWordsFromMenu(_:)),
            keyEquivalent: ""
        )
        restoreItem.target = target
        restoreItem.state = keyTapManager.restoreInvalidWords ? .on : .off
        menu.addItem(restoreItem)

        if permissionManager.isAccessibilityGranted {
            let tapModeItem = NSMenuItem(
                title: language.localized("menu.tap_mode"),
                action: #selector(OKeyTreIMKController.toggleTapModeFromMenu(_:)),
                keyEquivalent: ""
            )
            tapModeItem.target = target
            tapModeItem.state = keyTapManager.isTapModeEnabled ? .on : .off
            menu.addItem(tapModeItem)
        } else {
            let grantTapItem = NSMenuItem(
                title: language.localized("menu.enable_tap_mode"),
                action: #selector(OKeyTreIMKController.enableTapModeAccessibilityFromMenu(_:)),
                keyEquivalent: ""
            )
            grantTapItem.target = target
            menu.addItem(grantTapItem)
        }

        menu.addItem(.separator())

        let showcaseItem = NSMenuItem(
            title: language.localized("menu.showcase"),
            action: #selector(OKeyTreIMKController.openShowcaseFromMenu(_:)),
            keyEquivalent: ""
        )
        showcaseItem.target = target
        menu.addItem(showcaseItem)

        let settingsItem = NSMenuItem(
            title: language.localized("menu.settings"),
            action: #selector(OKeyTreIMKController.openSettingsFromMenu(_:)),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = target
        menu.addItem(settingsItem)

        return menu
    }

    @objc func selectTelexMode(_ sender: Any?) {
        KeyTapManager.shared.setInputMethodStyle(.telex)
    }

    @objc func selectVNIMode(_ sender: Any?) {
        KeyTapManager.shared.setInputMethodStyle(.vni)
    }

    @objc func selectVIQRMode(_ sender: Any?) {
        KeyTapManager.shared.setInputMethodStyle(.viqr)
    }

    @objc func selectOffMode(_ sender: Any?) {
        KeyTapManager.shared.setInputMethodStyle(.off)
    }

    @objc func toggleRestoreInvalidWordsFromMenu(_ sender: Any?) {
        let next = !KeyTapManager.shared.restoreInvalidWords
        KeyTapManager.shared.setRestoreInvalidWords(next)
    }

    @objc func toggleTapModeFromMenu(_ sender: Any?) {
        let next = !KeyTapManager.shared.isTapModeEnabled
        KeyTapManager.shared.setTapModeEnabled(next)
    }

    @objc func enableTapModeAccessibilityFromMenu(_ sender: Any?) {
        PermissionManager.shared.openAccessibilitySettings()
    }

    @objc func downloadUpdateFromMenu(_ sender: Any?) {
        UpdateManager.shared.openReleasePage(UpdateManager.shared.visibleAvailableRelease)
    }

    @objc func skipUpdateFromMenu(_ sender: Any?) {
        if let release = UpdateManager.shared.visibleAvailableRelease {
            UpdateManager.shared.skipRelease(release)
        }
    }

    @objc func openShowcaseFromMenu(_ sender: Any?) {
        ShowcaseManager.shared.showWindow()
    }

    @objc func openSettingsFromMenu(_ sender: Any?) {
        SettingsWindowController.shared.showWindow()
    }

    private static func wrapClient(_ sender: Any?) -> LiveIMKTextClient? {
        guard let obj = sender as? (any IMKTextInput & NSObjectProtocol) else {
            return nil
        }
        return LiveIMKTextClient(obj)
    }
}

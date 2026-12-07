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
        let textClient = Self.wrapClient(sender)
        if let textClient {
            textClient.overrideKeyboard(withKeyboardNamed: Self.usKeyboardLayoutID)
        }
        InputSourceManager.shared.noteIMKControllerActivated(
            self,
            clientBundleIdentifier: textClient?.bundleIdentifier
        )
        KeyTapManager.shared.resetTypingState()
        sessionEngine.reset()
    }

    override func deactivateServer(_ sender: Any!) {
        if let textClient = Self.wrapClient(sender) {
            sessionEngine.reset(committingTo: textClient)
        } else {
            sessionEngine.reset()
        }
        KeyTapManager.shared.resetTypingState()
        InputSourceManager.shared.noteIMKControllerDeactivated(self)
        super.deactivateServer(sender)
    }

    override func commitComposition(_ sender: Any!) {
        if let textClient = Self.wrapClient(sender) {
            sessionEngine.handleCommitComposition(client: textClient)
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
        guard let event, let textClient = Self.wrapClient(sender) else {
            return false
        }

        let clientBundleID = textClient.bundleIdentifier
        InputSourceManager.shared.noteIMKClientEvent(
            controller: self,
            clientBundleIdentifier: clientBundleID
        )

        // When Tap Mode (`CGEventTap`) is actively handling keystrokes upstream in `WindowServer`
        // (Accessibility granted, Tap Mode enabled, `Secure Event Input` off, and client not
        // bypassing Tap Mode such as Spotlight), flush any leftover IMK marked text and pass
        // events straight through with zero underline.
        if KeyTapManager.shared.shouldHandleEventsInTapMode(clientBundleIdentifier: clientBundleID) {
            if sessionEngine.hasMarkedWord {
                sessionEngine.reset(committingTo: textClient)
            }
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

    enum MenuCommand: Equatable {
        case selectStyle(InputMethodStyle)
        case toggleRestoreInvalidWords
        case toggleDeepIntegration
        case selectLanguage(AppLanguage)
        case downloadUpdate
        case skipUpdate
        case openShowcase
        case openSettings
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

        // All interactive items — both top-level and inside the `Language` submenu — intentionally
        // share `#selector(handleMenuCommand(_:))` and store their `MenuCommand` in `representedObject`:
        // `InputMethodKit` (`_IMKServerModern`) wraps submenu selectors in a nested `NSArray` inside
        // `_actionsFromMenu:`, so its shallow `[actions containsObject:]` check in `doCommandBySelector`
        // only passes for submenu clicks when the selector also appears on a top-level menu item,
        // after which `_searchSubMenus:forTitle:` resolves the exact clicked `NSMenuItem`.
        func makeCommandItem(
            title: String,
            command: MenuCommand,
            keyEquivalent: String = "",
            state: NSControl.StateValue = .off
        ) -> NSMenuItem {
            let item = NSMenuItem(
                title: title,
                action: #selector(OKeyTreIMKController.handleMenuCommand(_:)),
                keyEquivalent: keyEquivalent
            )
            item.target = target
            item.state = state
            item.representedObject = command
            return item
        }

        if let release = updateManager.visibleAvailableRelease {
            let noticeItem = NSMenuItem(
                title: language.localized("menu.update_available.title", release.displayVersion),
                action: nil,
                keyEquivalent: ""
            )
            noticeItem.isEnabled = false
            menu.addItem(noticeItem)

            menu.addItem(
                makeCommandItem(
                    title: language.localized("action.download_update"),
                    command: .downloadUpdate
                )
            )
            menu.addItem(
                makeCommandItem(
                    title: language.localized("action.skip_version"),
                    command: .skipUpdate
                )
            )
            menu.addItem(.separator())
        }

        for style in InputMethodStyle.allCases {
            menu.addItem(
                makeCommandItem(
                    title: style.displayName(in: language),
                    command: .selectStyle(style),
                    state: (keyTapManager.inputMethodStyle == style) ? .on : .off
                )
            )
        }

        menu.addItem(.separator())

        menu.addItem(
            makeCommandItem(
                title: language.localized("menu.restore_invalid_words"),
                command: .toggleRestoreInvalidWords,
                state: keyTapManager.restoreInvalidWords ? .on : .off
            )
        )

        let isDeepActive = keyTapManager.isTapModeEnabled && permissionManager.isAccessibilityGranted
        menu.addItem(
            makeCommandItem(
                title: language.localized("menu.deep_integration"),
                command: .toggleDeepIntegration,
                state: isDeepActive ? .on : .off
            )
        )

        let languageTitle = language.localized("menu.language")
        let languageMenuItem = NSMenuItem(
            title: languageTitle,
            action: nil,
            keyEquivalent: ""
        )
        let languageSubmenu = NSMenu(title: languageTitle)
        languageSubmenu.autoenablesItems = false
        for option in AppLanguage.allCases {
            languageSubmenu.addItem(
                makeCommandItem(
                    title: option.displayName(in: language),
                    command: .selectLanguage(option),
                    state: (language == option) ? .on : .off
                )
            )
        }
        languageMenuItem.submenu = languageSubmenu
        menu.addItem(languageMenuItem)

        menu.addItem(.separator())

        menu.addItem(
            makeCommandItem(
                title: language.localized("menu.showcase"),
                command: .openShowcase
            )
        )

        let settingsItem = makeCommandItem(
            title: language.localized("menu.settings"),
            command: .openSettings,
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = [.command]
        menu.addItem(settingsItem)

        return menu
    }

    @objc func handleMenuCommand(_ sender: Any?) {
        let menuItem: NSMenuItem? = if let info = sender as? [AnyHashable: Any] {
            info[kIMKCommandMenuItemName] as? NSMenuItem
        } else {
            sender as? NSMenuItem
        }
        guard let command = menuItem?.representedObject as? MenuCommand else {
            return
        }
        Self.performMenuCommand(command)
    }

    static func performMenuCommand(
        _ command: MenuCommand,
        defaults: UserDefaults = .standard,
        keyTapManager: KeyTapManager = .shared,
        updateManager: UpdateManager = .shared
    ) {
        switch command {
        case let .selectStyle(style):
            keyTapManager.setInputMethodStyle(style, defaults: defaults)
        case .toggleRestoreInvalidWords:
            keyTapManager.setRestoreInvalidWords(!keyTapManager.restoreInvalidWords, defaults: defaults)
        case .toggleDeepIntegration:
            keyTapManager.requestDeepIntegration(!keyTapManager.isDeepIntegrationActive)
        case let .selectLanguage(language):
            AppLanguage.setCurrent(language, defaults: defaults)
            ShowcaseManager.shared.refreshWindowTitleIfLoaded()
        case .downloadUpdate:
            updateManager.openReleasePage(updateManager.visibleAvailableRelease)
        case .skipUpdate:
            if let release = updateManager.visibleAvailableRelease {
                updateManager.skipRelease(release)
            }
        case .openShowcase:
            ShowcaseManager.shared.showWindow()
        case .openSettings:
            SettingsWindowController.shared.showWindow()
        }
    }

    private static func wrapClient(_ sender: Any?) -> LiveIMKTextClient? {
        guard let obj = sender as? (any IMKTextInput & NSObjectProtocol) else {
            return nil
        }
        return LiveIMKTextClient(obj)
    }
}

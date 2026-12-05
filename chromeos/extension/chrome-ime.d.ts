// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

// Ambient TypeScript declarations for Chrome Extension Manifest V3 APIs
// (`chrome.input.ime`, `chrome.storage`, `chrome.action`, `chrome.runtime`)
// used by the ÔKêyTre ChromeOS input method extension.

declare namespace chrome {
  namespace events {
    interface Event<T extends (...args: never[]) => unknown> {
      addListener(callback: T): void;
      removeListener(callback: T): void;
      hasListener(callback: T): boolean;
    }
  }

  namespace runtime {
    interface LastError {
      readonly message?: string;
    }

    const lastError: LastError | undefined;
    function getURL(path: string): string;
    function openOptionsPage(callback?: () => void): void;
  }

  namespace i18n {
    function getMessage(
      messageName: string,
      substitutions?: string | string[]
    ): string;
    function getUILanguage(): string;
    function getAcceptLanguages(
      callback?: (languages: string[]) => void
    ): Promise<string[]>;
  }

  namespace action {
    interface BadgeTextDetails {
      text: string;
      tabId?: number;
    }

    interface BadgeBackgroundColorDetails {
      color: string | [number, number, number, number];
      tabId?: number;
    }

    function setBadgeText(
      details: BadgeTextDetails,
      callback?: () => void
    ): Promise<void>;
    function setBadgeBackgroundColor(
      details: BadgeBackgroundColorDetails,
      callback?: () => void
    ): Promise<void>;
  }

  namespace storage {
    interface StorageChange<T = unknown> {
      oldValue?: T;
      newValue?: T;
    }

    interface StorageArea {
      get(keys?: string | string[] | Record<string, unknown> | null): Promise<Record<string, unknown>>;
      set(items: Record<string, unknown>): Promise<void>;
    }

    const local: StorageArea;
    const onChanged: events.Event<
      (changes: Record<string, StorageChange>, areaName: string) => void
    >;
  }

  namespace input {
    namespace ime {
      type InputContextType =
        | "text"
        | "search"
        | "tel"
        | "url"
        | "email"
        | "number"
        | "password"
        | "none";

      interface InputContext {
        contextID: number;
        type: InputContextType;
        autoCorrect?: boolean;
        autoComplete?: boolean;
        autoCapitalize?: string;
        spellCheck?: boolean;
        shouldDoLearning?: boolean;
      }

      type KeyboardEventType = "keyup" | "keydown";

      interface KeyboardEvent {
        type: KeyboardEventType;
        requestId?: string;
        extensionId?: string;
        key: string;
        code: string;
        keyCode?: number;
        altKey?: boolean;
        altgrKey?: boolean;
        ctrlKey?: boolean;
        shiftKey?: boolean;
        metaKey?: boolean;
        capsLock?: boolean;
      }

      interface SurroundingTextInfo {
        text: string;
        focus: number;
        anchor: number;
        offset?: number;
      }

      type MenuItemStyle = "check" | "radio" | "separator";

      interface MenuItemParameters {
        id: string;
        label?: string;
        style?: MenuItemStyle;
        visible?: boolean;
        checked?: boolean;
        enabled?: boolean;
      }

      interface MenuParameters {
        engineID: string;
        items: MenuItemParameters[];
      }

      interface DeleteSurroundingTextParameters {
        engineID: string;
        contextID: number;
        offset: number;
        length: number;
      }

      interface CommitTextParameters {
        contextID: number;
        text: string;
      }

      interface SetCompositionParameters {
        contextID: number;
        text: string;
        selectionStart?: number;
        selectionEnd?: number;
        cursor: number;
      }

      interface ClearCompositionParameters {
        contextID: number;
      }

      function setMenuItems(
        parameters: MenuParameters,
        callback?: () => void
      ): void;
      function setComposition(
        parameters: SetCompositionParameters,
        callback?: (success: boolean) => void
      ): void;
      function clearComposition(
        parameters: ClearCompositionParameters,
        callback?: (success: boolean) => void
      ): void;
      function deleteSurroundingText(
        parameters: DeleteSurroundingTextParameters,
        callback?: () => void
      ): void;
      function commitText(
        parameters: CommitTextParameters,
        callback?: () => void
      ): void;
      function keyEventHandled(requestId: string, response: boolean): void;

      const onActivate: events.Event<
        (engineID: string, screen?: string) => void
      >;
      const onDeactivated: events.Event<(engineID: string) => void>;
      const onFocus: events.Event<(context: InputContext) => void>;
      const onBlur: events.Event<(contextID: number) => void>;
      const onReset: events.Event<(engineID: string) => void>;
      const onSurroundingTextChanged: events.Event<
        (engineID: string, surroundingInfo: SurroundingTextInfo) => void
      >;
      const onMenuItemActivated: events.Event<
        (engineID: string, name: string) => void
      >;
      const onKeyEvent: events.Event<
        (engineID: string, keyData: KeyboardEvent) => boolean | undefined
      >;
    }
  }
}

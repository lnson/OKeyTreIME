// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import {
  detectBrowserUiLang,
  loadLocaleCatalog,
  translateMessage,
  type MessageCatalog,
} from "./i18n.js";
import {
  ChromeOsImeController,
  DEFAULT_SETTINGS,
  InputStyle,
  type ImeSettings,
} from "./ime-controller.js";
import { OKeyTreWasmEngine, type ImeEditAction } from "./wasm-engine.js";

const STORAGE_KEY = "okeytre_settings_v1";
const ENGINE_ID = "okeytre_vi";

let controller: ChromeOsImeController | null = null;
let activeEngineId: string = ENGINE_ID;
let activeContextId = -1;
let editChain: Promise<void> = Promise.resolve();
let pendingEditsCount = 0;
let suppressSurroundingUpdates = false;

async function loadStoredSettings(): Promise<ImeSettings> {
  const defaultWithLocale: ImeSettings = {
    ...DEFAULT_SETTINGS,
    uiLang: detectBrowserUiLang(),
  };
  try {
    const data = await chrome.storage.local.get(STORAGE_KEY);
    const stored = data[STORAGE_KEY] as Partial<ImeSettings> | undefined;
    return { ...defaultWithLocale, ...(stored ?? {}) };
  } catch {
    return defaultWithLocale;
  }
}

async function saveStoredSettings(settings: ImeSettings): Promise<void> {
  try {
    await chrome.storage.local.set({ [STORAGE_KEY]: settings });
  } catch (err) {
    console.warn("Failed to persist ÔKêyTre settings:", err);
  }
}

function buildMenuItems(
  settings: ImeSettings,
  catalog: MessageCatalog | null
): chrome.input.ime.MenuItemParameters[] {
  return [
    {
      id: "style_telex",
      label: "Telex",
      style: "radio",
      checked: settings.style === InputStyle.TELEX,
      enabled: true,
      visible: true,
    },
    {
      id: "style_vni",
      label: "VNI",
      style: "radio",
      checked: settings.style === InputStyle.VNI,
      enabled: true,
      visible: true,
    },
    {
      id: "style_viqr",
      label: "VIQR",
      style: "radio",
      checked: settings.style === InputStyle.VIQR,
      enabled: true,
      visible: true,
    },
    {
      id: "style_off",
      label: translateMessage("menuOff", catalog),
      style: "radio",
      checked: settings.style === InputStyle.OFF,
      enabled: true,
      visible: true,
    },
    {
      id: "sep_1",
      label: "",
      style: "separator",
      enabled: true,
      visible: true,
    },
    {
      id: "toggle_restore_invalid",
      label: translateMessage("menuAutoRestore", catalog),
      style: "check",
      checked: Boolean(settings.restoreInvalidWords),
      enabled: true,
      visible: true,
    },
    {
      id: "toggle_modern_tone",
      label: translateMessage("menuModernTone", catalog),
      style: "check",
      checked: Boolean(settings.modernTone),
      enabled: true,
      visible: true,
    },
    {
      id: "open_settings",
      label: translateMessage("menuOpenSettings", catalog),
      style: "check",
      checked: false,
      enabled: true,
      visible: true,
    },
  ];
}

async function refreshBadgeAndMenu(settings: ImeSettings): Promise<void> {
  const chromeGlobal = chrome as Partial<typeof chrome>;
  if (chromeGlobal.action) {
    const isOff = settings.style === InputStyle.OFF;
    void chrome.action.setBadgeText({ text: isOff ? "OFF" : "VI" });
    void chrome.action.setBadgeBackgroundColor({
      color: isOff ? "#6b7280" : "#134b3f",
    });
  }
  if (chromeGlobal.input?.ime && activeEngineId) {
    const lang = settings.uiLang === "en" ? "en" : "vi";
    const catalog = await loadLocaleCatalog(lang);
    chrome.input.ime.setMenuItems(
      {
        engineID: activeEngineId,
        items: buildMenuItems(settings, catalog),
      },
      () => {
        void chrome.runtime.lastError;
      }
    );
  }
}

const initPromise: Promise<ChromeOsImeController> = (async () => {
  const [wasmResponse, storedSettings] = await Promise.all([
    fetch(chrome.runtime.getURL("okeytre_engine.wasm")),
    loadStoredSettings(),
  ]);
  const engine = await OKeyTreWasmEngine.instantiate(wasmResponse);
  controller = new ChromeOsImeController(engine, storedSettings, (updated) => {
    void saveStoredSettings(updated);
    void refreshBadgeAndMenu(updated);
  });
  await refreshBadgeAndMenu(controller.settings);
  return controller;
})();

function enqueueImeEdit(
  engineID: string,
  contextID: number,
  edit: ImeEditAction
): Promise<void> {
  pendingEditsCount++;
  editChain = editChain
    .then(async () => {
      const chromeGlobal = chrome as Partial<typeof chrome>;
      if (contextID === -1 || !chromeGlobal.input?.ime) return;
      const hasCommit = Boolean(edit.text && edit.text.length > 0);
      if (hasCommit && (edit.clearSelectionFirst || edit.backspaceCount > 0)) {
        suppressSurroundingUpdates = true;
      }
      try {
        // When an inline-autocomplete suffix is selected (e.g. Omnibox `tie[nphong]`),
        // `InputMethodAsh::DeleteSurroundingText` is a no-op while selection is non-empty.
        // Replacing the selection with a temporary 1-char composition (which also suppresses
        // Omnibox inline autocomplete) and immediately clearing that composition collapses
        // the caret cleanly to the end of the user-typed prefix (`tie|`).
        if (edit.clearSelectionFirst && edit.backspaceCount > 0) {
          await new Promise<void>((resolve) => {
            chrome.input.ime.setComposition(
              {
                contextID,
                text: " ",
                cursor: 1,
              },
              () => {
                void chrome.runtime.lastError;
                resolve();
              }
            );
          });
          await new Promise<void>((resolve) => {
            chrome.input.ime.clearComposition({ contextID }, () => {
              void chrome.runtime.lastError;
              resolve();
            });
          });
        }
        if (edit.backspaceCount > 0) {
          await new Promise<void>((resolve) => {
            chrome.input.ime.deleteSurroundingText(
              {
                engineID,
                contextID,
                offset: -edit.backspaceCount,
                length: edit.backspaceCount,
              },
              () => {
                void chrome.runtime.lastError;
                resolve();
              }
            );
          });
        }
      } finally {
        suppressSurroundingUpdates = false;
      }
      if (edit.text && edit.text.length > 0) {
        await new Promise<void>((resolve) => {
          chrome.input.ime.commitText(
            {
              contextID,
              text: edit.text,
            },
            () => {
              void chrome.runtime.lastError;
              resolve();
            }
          );
        });
      }
    })
    .catch((err: unknown) => {
      console.error("ÔKêyTre IME edit error:", err);
    })
    .finally(() => {
      pendingEditsCount = Math.max(0, pendingEditsCount - 1);
    });
  return editChain;
}

chrome.storage.onChanged.addListener((changes, areaName) => {
  const updated = changes[STORAGE_KEY]?.newValue as
    | Partial<ImeSettings>
    | undefined;
  if (areaName === "local" && updated && controller) {
    controller.applySettings(updated, false);
    void refreshBadgeAndMenu(controller.settings);
  }
});

const chromeGlobal = chrome as Partial<typeof chrome>;
if (chromeGlobal.input?.ime) {
  chrome.input.ime.onActivate.addListener((engineID) => {
    activeEngineId = engineID || ENGINE_ID;
    void initPromise.then((ctrl) => {
      ctrl.onReset();
      void refreshBadgeAndMenu(ctrl.settings);
    });
  });

  chrome.input.ime.onDeactivated.addListener(() => {
    activeContextId = -1;
    if (controller) {
      controller.onBlur();
    }
  });

  chrome.input.ime.onFocus.addListener((context) => {
    activeContextId = context?.contextID ?? -1;
    if (controller) {
      controller.onFocus(context);
    } else {
      void initPromise.then((ctrl) => ctrl.onFocus(context));
    }
  });

  chrome.input.ime.onBlur.addListener((contextID) => {
    if (activeContextId === contextID) {
      activeContextId = -1;
    }
    if (controller) {
      controller.onBlur();
    }
  });

  chrome.input.ime.onReset.addListener(() => {
    if (controller) {
      controller.onReset();
    }
  });

  chrome.input.ime.onSurroundingTextChanged.addListener(
    (_engineID, surroundingInfo) => {
      if (suppressSurroundingUpdates) {
        return;
      }
      if (controller) {
        controller.onSurroundingTextChanged(surroundingInfo);
      }
    }
  );

  chrome.input.ime.onMenuItemActivated.addListener((_engineID, menuItemId) => {
    void initPromise.then((ctrl) => {
      switch (menuItemId) {
        case "style_telex":
          ctrl.applySettings({ style: InputStyle.TELEX }, true);
          break;
        case "style_vni":
          ctrl.applySettings({ style: InputStyle.VNI }, true);
          break;
        case "style_viqr":
          ctrl.applySettings({ style: InputStyle.VIQR }, true);
          break;
        case "style_off":
          ctrl.applySettings({ style: InputStyle.OFF }, true);
          break;
        case "toggle_restore_invalid":
          ctrl.applySettings(
            { restoreInvalidWords: !ctrl.settings.restoreInvalidWords },
            true
          );
          break;
        case "toggle_modern_tone":
          ctrl.applySettings(
            { modernTone: !ctrl.settings.modernTone },
            true
          );
          break;
        case "open_settings":
          chrome.runtime.openOptionsPage();
          break;
        default:
          break;
      }
    });
  });

  chrome.input.ime.onKeyEvent.addListener((engineID, keyData) => {
    const contextID = activeContextId;
    const requestId = keyData.requestId;

    // Fast synchronous path once the Wasm engine is resident in memory.
    if (controller) {
      const outcome = controller.processKeyEvent(keyData);
      if (outcome.handled) {
        if (outcome.edit && contextID !== -1) {
          void enqueueImeEdit(engineID, contextID, outcome.edit);
        }
        return true;
      }
      // Preserve strict FIFO ordering if an earlier deleteSurroundingText/commitText
      // IPC is still flushing when a pass-through key (such as Space) arrives.
      if (pendingEditsCount > 0 && requestId !== undefined) {
        void editChain.then(() => {
          chrome.input.ime.keyEventHandled(requestId, false);
        });
        return undefined;
      }
      return false;
    }

    // Cold service-worker wake path: settle via `keyEventHandled(requestId, ...)`.
    void initPromise.then(async (ctrl) => {
      const outcome = ctrl.processKeyEvent(keyData);
      if (outcome.handled && outcome.edit && contextID !== -1) {
        await enqueueImeEdit(engineID, contextID, outcome.edit);
      }
      if (requestId !== undefined) {
        chrome.input.ime.keyEventHandled(requestId, outcome.handled);
      }
    });
    return undefined;
  });
}

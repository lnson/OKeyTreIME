// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import {
  detectBrowserUiLang,
  loadLocaleCatalog,
  renderFormattedMessage,
  translateMessage,
} from "./i18n.js";
import {
  ChromeOsImeController,
  DEFAULT_SETTINGS,
  InputStyle,
  isInputStyle,
  type ImeSettings,
  type UiLanguage,
} from "./ime-controller.js";
import { OKeyTreWasmEngine } from "./wasm-engine.js";

const STORAGE_KEY = "okeytre_settings_v1";

type BooleanSettingKey =
  | "restoreInvalidWords"
  | "modernTone"
  | "uoHorn"
  | "ngToNgh"
  | "nghToNg";

const CHECKBOX_IDS: readonly BooleanSettingKey[] = [
  "restoreInvalidWords",
  "modernTone",
  "uoHorn",
  "ngToNgh",
  "nghToNg",
];

let currentSettings: ImeSettings = {
  ...DEFAULT_SETTINGS,
  uiLang: detectBrowserUiLang(),
};
let sandboxController: ChromeOsImeController | null = null;
let renderedLang: UiLanguage | null = null;

function hasChromeStorage(): boolean {
  return (
    typeof chrome !== "undefined" &&
    Boolean((chrome as Partial<typeof chrome>).storage?.local)
  );
}

async function readSettings(): Promise<ImeSettings> {
  const defaultWithLocale: ImeSettings = {
    ...DEFAULT_SETTINGS,
    uiLang: detectBrowserUiLang(),
  };
  if (hasChromeStorage()) {
    const res = await chrome.storage.local.get(STORAGE_KEY);
    const stored = res[STORAGE_KEY] as Partial<ImeSettings> | undefined;
    return { ...defaultWithLocale, ...(stored ?? {}) };
  }
  return defaultWithLocale;
}

async function writeSettings(next: Partial<ImeSettings>): Promise<void> {
  currentSettings = { ...currentSettings, ...next };
  if (sandboxController) {
    sandboxController.applySettings(currentSettings, false);
  }
  if (hasChromeStorage()) {
    await chrome.storage.local.set({ [STORAGE_KEY]: currentSettings });
  }
}

async function applyDomLocalization(lang: UiLanguage): Promise<void> {
  if (renderedLang === lang) {
    return;
  }
  const catalog = await loadLocaleCatalog(lang);
  renderedLang = lang;

  document.documentElement.setAttribute("lang", lang);
  document.title = translateMessage("optionsPageTitle", catalog);

  document.querySelectorAll<HTMLElement>("[data-i18n]").forEach((el) => {
    const key = el.getAttribute("data-i18n");
    if (key) {
      el.textContent = translateMessage(key, catalog);
    }
  });

  document
    .querySelectorAll<HTMLElement>("[data-i18n-formatted]")
    .forEach((el) => {
      const key = el.getAttribute("data-i18n-formatted");
      if (key) {
        renderFormattedMessage(el, translateMessage(key, catalog));
      }
    });

  document
    .querySelectorAll<HTMLInputElement | HTMLTextAreaElement>(
      "[data-i18n-placeholder]"
    )
    .forEach((el) => {
      const key = el.getAttribute("data-i18n-placeholder");
      if (key) {
        el.placeholder = translateMessage(key, catalog);
      }
    });
}

async function renderSettings(settings: ImeSettings): Promise<void> {
  const lang: UiLanguage = settings.uiLang === "en" ? "en" : "vi";

  document.querySelectorAll<HTMLElement>("[data-set-lang]").forEach((btn) => {
    btn.classList.toggle("active", btn.getAttribute("data-set-lang") === lang);
  });

  document
    .querySelectorAll<HTMLInputElement>('input[name="style"]')
    .forEach((radio) => {
      radio.checked = radio.value === settings.style;
    });

  for (const id of CHECKBOX_IDS) {
    const el = document.getElementById(id);
    if (el instanceof HTMLInputElement) {
      el.checked = Boolean(settings[id]);
    }
  }

  await applyDomLocalization(lang);
}

function setupSandbox(engine: OKeyTreWasmEngine, settings: ImeSettings): void {
  const textarea = document.getElementById("sandboxInput");
  if (!(textarea instanceof HTMLTextAreaElement)) return;
  // On ChromeOS, let the system-level `chrome.input.ime` extension handle input
  // directly so the sandbox tests the live OS input method without double-processing.
  if (/\bCrOS\b/.test(navigator.userAgent)) {
    return;
  }

  const ctrl = new ChromeOsImeController(engine, settings);
  sandboxController = ctrl;

  const syncSurrounding = (): void => {
    ctrl.onSurroundingTextChanged({
      text: textarea.value,
      focus: textarea.selectionEnd ?? 0,
      anchor: textarea.selectionStart ?? 0,
      offset: 0,
    });
  };

  textarea.addEventListener("focus", () => {
    ctrl.onFocus({ type: "text" });
    syncSurrounding();
  });
  textarea.addEventListener("blur", () => ctrl.onBlur());
  textarea.addEventListener("mouseup", () => {
    ctrl.onReset();
    syncSurrounding();
  });

  const handleKey = (e: KeyboardEvent): void => {
    syncSurrounding();
    const outcome = ctrl.processKeyEvent({
      type: e.type,
      key: e.key,
      code: e.code,
      shiftKey: e.shiftKey,
      ctrlKey: e.ctrlKey,
      altKey: e.altKey,
      metaKey: e.metaKey,
    });
    if (outcome.handled) {
      e.preventDefault();
      if (outcome.edit) {
        const start = textarea.selectionStart ?? 0;
        const end = textarea.selectionEnd ?? start;
        const delFrom = Math.max(0, start - outcome.edit.backspaceCount);
        const nextVal =
          textarea.value.slice(0, delFrom) +
          outcome.edit.text +
          textarea.value.slice(end);
        const nextCaret = delFrom + outcome.edit.text.length;
        textarea.value = nextVal;
        textarea.setSelectionRange(nextCaret, nextCaret);
        syncSurrounding();
      } else {
        // Style toggled via Left Ctrl + Right Ctrl
        void renderSettings(ctrl.settings);
        void writeSettings(ctrl.settings);
      }
    }
  };

  textarea.addEventListener("keydown", handleKey);
  textarea.addEventListener("keyup", handleKey);
}

async function init(): Promise<void> {
  currentSettings = await readSettings();
  await renderSettings(currentSettings);

  document.querySelectorAll<HTMLElement>("[data-set-lang]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const uiLang: UiLanguage =
        btn.getAttribute("data-set-lang") === "en" ? "en" : "vi";
      void renderSettings({ ...currentSettings, uiLang });
      void writeSettings({ uiLang });
    });
  });

  document
    .querySelectorAll<HTMLInputElement>('input[name="style"]')
    .forEach((radio) => {
      radio.addEventListener("change", () => {
        if (radio.checked && isInputStyle(radio.value)) {
          const patch: Partial<ImeSettings> = { style: radio.value };
          if (radio.value !== InputStyle.OFF) {
            patch.lastActiveStyle = radio.value;
          }
          void writeSettings(patch);
        }
      });
    });

  for (const id of CHECKBOX_IDS) {
    const el = document.getElementById(id);
    if (el instanceof HTMLInputElement) {
      el.addEventListener("change", () => {
        void writeSettings({ [id]: el.checked });
      });
    }
  }

  if (
    typeof chrome !== "undefined" &&
    Boolean((chrome as Partial<typeof chrome>).storage?.onChanged)
  ) {
    chrome.storage.onChanged.addListener((changes, area) => {
      const updated = changes[STORAGE_KEY]?.newValue as
        | Partial<ImeSettings>
        | undefined;
      if (area === "local" && updated) {
        currentSettings = {
          ...DEFAULT_SETTINGS,
          uiLang: detectBrowserUiLang(),
          ...updated,
        };
        void renderSettings(currentSettings);
        if (sandboxController) {
          sandboxController.applySettings(currentSettings, false);
        }
      }
    });
  }

  try {
    const wasmResp = await fetch("./okeytre_engine.wasm");
    const engine = await OKeyTreWasmEngine.instantiate(wasmResp);
    setupSandbox(engine, currentSettings);
  } catch (err) {
    console.warn("Sandbox Wasm init skipped:", err);
  }
}

void init();

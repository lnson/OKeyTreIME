// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import type { UiLanguage } from "./ime-controller.js";

export interface CatalogEntry {
  readonly message: string;
  readonly description?: string;
}

export type MessageCatalog = Readonly<Record<string, CatalogEntry>>;

const catalogCache = new Map<UiLanguage, MessageCatalog>();

function hasChromeI18n(): boolean {
  return (
    typeof chrome !== "undefined" &&
    typeof (chrome as Partial<typeof chrome>).i18n?.getMessage === "function"
  );
}

/**
 * Detects the active browser/OS UI language via `chrome.i18n.getUILanguage()`
 * (falling back to `navigator.language`), mapped to `'vi' | 'en'`.
 */
export function detectBrowserUiLang(): UiLanguage {
  let raw = "";
  if (
    typeof chrome !== "undefined" &&
    typeof (chrome as Partial<typeof chrome>).i18n?.getUILanguage === "function"
  ) {
    raw = chrome.i18n.getUILanguage();
  } else if (typeof navigator !== "undefined" && navigator.language) {
    raw = navigator.language;
  }
  return raw.toLowerCase().startsWith("vi") ? "vi" : "en";
}

/**
 * Loads `_locales/<lang>/messages.json` only when the user explicitly selects a
 * language different from Chrome's active UI locale (or outside an extension
 * context). When `lang === detectBrowserUiLang()` inside the extension, returns
 * `null` so native `chrome.i18n.getMessage()` handles lookups directly.
 */
export async function loadLocaleCatalog(
  lang: UiLanguage
): Promise<MessageCatalog | null> {
  if (hasChromeI18n() && detectBrowserUiLang() === lang) {
    return null;
  }
  const cached = catalogCache.get(lang);
  if (cached) {
    return cached;
  }
  const relPath = `_locales/${lang}/messages.json`;
  const url =
    typeof chrome !== "undefined" &&
    typeof (chrome as Partial<typeof chrome>).runtime?.getURL === "function"
      ? chrome.runtime.getURL(relPath)
      : `./${relPath}`;
  try {
    const resp = await fetch(url);
    if (!resp.ok) {
      return null;
    }
    const json = (await resp.json()) as MessageCatalog;
    catalogCache.set(lang, json);
    return json;
  } catch {
    return null;
  }
}

/**
 * Looks up a localized message via `chrome.i18n.getMessage(key)` by default,
 * or from `catalogOverride` when an explicit in-app language override is active.
 */
export function translateMessage(
  key: string,
  catalogOverride: MessageCatalog | null = null,
  substitutions?: string | string[]
): string {
  if (catalogOverride) {
    const entry = catalogOverride[key];
    if (entry?.message !== undefined) {
      return entry.message;
    }
  }
  if (hasChromeI18n()) {
    const msg = chrome.i18n.getMessage(key, substitutions);
    if (msg) {
      return msg;
    }
  }
  return key;
}

/**
 * Safely renders inline `**bold**` and `` `code` `` markers into `<strong>` and
 * `<code>` DOM elements without using `innerHTML`.
 */
export function renderFormattedMessage(
  element: HTMLElement,
  text: string
): void {
  element.replaceChildren();
  const tokenPattern = /(\*\*[^*]+\*\*|`[^`]+`)/g;
  let lastIndex = 0;
  let match: RegExpExecArray | null;

  while ((match = tokenPattern.exec(text)) !== null) {
    if (match.index > lastIndex) {
      element.appendChild(
        document.createTextNode(text.slice(lastIndex, match.index))
      );
    }
    const token = match[0];
    if (token.startsWith("**") && token.endsWith("**")) {
      const strong = document.createElement("strong");
      strong.textContent = token.slice(2, -2);
      element.appendChild(strong);
    } else if (token.startsWith("`") && token.endsWith("`")) {
      const code = document.createElement("code");
      code.textContent = token.slice(1, -1);
      element.appendChild(code);
    }
    lastIndex = tokenPattern.lastIndex;
  }

  if (lastIndex < text.length) {
    element.appendChild(document.createTextNode(text.slice(lastIndex)));
  }
}

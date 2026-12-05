// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import {
  OKTMod,
  OKTStyle,
  type ImeEditAction,
  type OKTModifierMask,
  type OKTStyleValue,
  type OKeyTreSession,
  type OKeyTreWasmEngine,
} from "./wasm-engine.js";

export const InputStyle = Object.freeze({
  TELEX: "telex",
  VNI: "vni",
  VIQR: "viqr",
  OFF: "off",
} as const);

export type InputStyleValue = (typeof InputStyle)[keyof typeof InputStyle];
export type ActiveInputStyle = Exclude<InputStyleValue, typeof InputStyle.OFF>;
export type UiLanguage = "vi" | "en";

export interface ImeSettings {
  style: InputStyleValue;
  lastActiveStyle: ActiveInputStyle;
  modernTone: boolean;
  restoreInvalidWords: boolean;
  uoHorn: boolean;
  ngToNgh: boolean;
  nghToNg: boolean;
  maxBufferSize: number;
  uiLang: UiLanguage;
}

export interface ImeKeyEventData {
  readonly type: string;
  readonly key: string;
  readonly code: string;
  readonly requestId?: string;
  readonly shiftKey?: boolean;
  readonly ctrlKey?: boolean;
  readonly altKey?: boolean;
  readonly metaKey?: boolean;
}

export interface SurroundingTextSnapshot {
  readonly text: string;
  readonly focus: number;
  readonly anchor?: number;
  readonly offset?: number;
}

export interface ExtractedWord {
  readonly word: string;
  readonly caretOffset: number;
}

export interface ImeInputContext {
  readonly type?: string;
  readonly contextID?: number;
}

export interface MappedEngineInput {
  readonly input: string;
  readonly modifiers: OKTModifierMask;
}

export type KeyEventOutcome =
  | { readonly handled: false }
  | { readonly handled: true; readonly edit?: ImeEditAction };

export type SettingsChangedCallback = (settings: ImeSettings) => void;

export function isInputStyle(value: string): value is InputStyleValue {
  return (
    value === InputStyle.TELEX ||
    value === InputStyle.VNI ||
    value === InputStyle.VIQR ||
    value === InputStyle.OFF
  );
}

export const DEFAULT_SETTINGS: Readonly<ImeSettings> = Object.freeze({
  style: InputStyle.TELEX,
  lastActiveStyle: InputStyle.TELEX,
  modernTone: false,
  restoreInvalidWords: true,
  uoHorn: true,
  ngToNgh: true,
  nghToNg: true,
  maxBufferSize: 16,
  uiLang: "vi",
});

// Unicode navigation/control code units matching `okeytre::UnicodeKey` in
// `OKeyTre/ime/core/input-method-buffer.h`.
// Includes both W3C `KeyboardEvent.key` names ("ArrowLeft", "Escape") and
// ChromeOS `input_method_engine.cc` (`GetKeyFromEvent`) names ("Left", "Esc",
// "Prior", "Next") sent to `chrome.input.ime.onKeyEvent`.
const SPECIAL_KEY_MAP: Readonly<Record<string, string>> = Object.freeze({
  Backspace: "\u007F",
  Tab: "\u0009",
  Enter: "\u000D",
  Escape: "\u001B",
  Esc: "\u001B",
  ArrowUp: "\uF700",
  Up: "\uF700",
  ArrowDown: "\uF701",
  Down: "\uF701",
  ArrowLeft: "\uF702",
  Left: "\uF702",
  ArrowRight: "\uF703",
  Right: "\uF703",
  Delete: "\uF728",
  Del: "\uF728",
  Home: "\uF729",
  End: "\uF72B",
  PageUp: "\uF72C",
  Prior: "\uF72C",
  PageDown: "\uF72D",
  Next: "\uF72D",
});

// Physical `KeyboardEvent.code` fallback for navigation/editing keys in case a
// ChromeOS layout or key-remapping layer reports a non-standard `keyData.key`.
const SPECIAL_CODE_MAP: Readonly<Record<string, string>> = Object.freeze({
  Backspace: "\u007F",
  Tab: "\u0009",
  Enter: "\u000D",
  NumpadEnter: "\u000D",
  Escape: "\u001B",
  ArrowUp: "\uF700",
  ArrowDown: "\uF701",
  ArrowLeft: "\uF702",
  ArrowRight: "\uF703",
  Delete: "\uF728",
  Home: "\uF729",
  End: "\uF72B",
  PageUp: "\uF72C",
  PageDown: "\uF72D",
});

const MODIFIER_KEYS: ReadonlySet<string> = new Set([
  "Shift",
  "Control",
  "Alt",
  "AltGraph",
  "Meta",
  "OS",
  "CapsLock",
  "NumLock",
  "ScrollLock",
]);

function styleToC(style: InputStyleValue): OKTStyleValue {
  switch (style) {
    case InputStyle.VNI:
      return OKTStyle.VNI;
    case InputStyle.VIQR:
      return OKTStyle.VIQR;
    case InputStyle.TELEX:
    case InputStyle.OFF:
      return OKTStyle.TELEX;
  }
}

function shouldSkipCaretSeedForInput(
  inputStr: string,
  modifiers: OKTModifierMask
): boolean {
  if (!inputStr || inputStr.length === 0) return true;
  if (inputStr.length === 1) {
    const ch = inputStr.charCodeAt(0);
    switch (ch) {
      case 0x0009: // Tab
      case 0x000a: // LF
      case 0x000d: // CR
      case 0x001b: // Escape
      case 0xf700: // Up
      case 0xf701: // Down
      case 0xf729: // Home
      case 0xf72b: // End
      case 0xf72c: // PageUp
      case 0xf72d: // PageDown
        return true;
      case 0xf702: // Left
      case 0xf703: // Right
        return (modifiers & OKTMod.SHIFT) !== 0;
      default:
        break;
    }
  }
  return false;
}

export function isCaretWordBoundary(
  engine: OKeyTreWasmEngine,
  codeUnit: number
): boolean {
  return (
    codeUnit < 0x0020 ||
    codeUnit === 0x200b ||
    codeUnit === 0xfeff ||
    codeUnit === 0xfffc ||
    engine.isWordBoundary(codeUnit)
  );
}

function normalizeSelectionBounds(surroundingInfo: SurroundingTextSnapshot): {
  readonly selStart: number;
  readonly selEnd: number;
  readonly hasSelection: boolean;
} {
  const { text, focus, anchor, offset = 0 } = surroundingInfo;
  const resolveOffset = (pos: number): number => {
    const raw =
      offset > 0 &&
      pos > text.length &&
      pos >= offset &&
      pos - offset <= text.length
        ? pos - offset
        : pos;
    return Math.max(0, Math.min(text.length, raw));
  };
  const resolvedFocus = resolveOffset(focus);
  const resolvedAnchor =
    typeof anchor === "number" ? resolveOffset(anchor) : resolvedFocus;
  const selStart = Math.min(resolvedFocus, resolvedAnchor);
  const selEnd = Math.max(resolvedFocus, resolvedAnchor);
  return { selStart, selEnd, hasSelection: selStart !== selEnd };
}

function isControlOrNavigationInput(inputStr: string): boolean {
  if (inputStr.length !== 1) return false;
  const ch = inputStr.charCodeAt(0);
  return ch < 0x0020 || ch === 0x007f || (ch >= 0xf700 && ch <= 0xf8ff);
}

export function extractSurroundingWord(
  engine: OKeyTreWasmEngine,
  surroundingInfo: SurroundingTextSnapshot | null | undefined
): ExtractedWord | null {
  if (!surroundingInfo || typeof surroundingInfo.text !== "string") {
    return null;
  }
  const { text, focus } = surroundingInfo;
  if (text.length === 0 || typeof focus !== "number") {
    return null;
  }

  const { selStart, selEnd, hasSelection } =
    normalizeSelectionBounds(surroundingInfo);
  if (hasSelection) {
    // Allow seeding the unselected user-typed prefix when an inline-autocomplete
    // tail (e.g. Omnibox `tie[nphong]`) is selected to the end of the text.
    if (selStart <= 0 || selEnd < text.length) {
      return null;
    }
  }

  const effectiveText = hasSelection ? text.slice(0, selStart) : text;
  const clampedCaret = selStart;

  let start = clampedCaret;
  while (
    start > 0 &&
    !isCaretWordBoundary(engine, effectiveText.charCodeAt(start - 1))
  ) {
    start--;
  }

  let end = clampedCaret;
  while (
    end < effectiveText.length &&
    !isCaretWordBoundary(engine, effectiveText.charCodeAt(end))
  ) {
    end++;
  }

  const word = effectiveText.slice(start, end);
  const caretOffset = clampedCaret - start;
  if (!word || caretOffset <= 0) {
    return null;
  }
  return { word, caretOffset };
}

// Mirrors `okeytre::win::DualShiftDetector`: triggers once when Left Shift +
// Right Shift are held simultaneously with no Ctrl/Alt/Meta modifiers.
export class DualShiftDetector {
  private leftPressed = false;
  private rightPressed = false;
  private triggeredForChord = false;

  reset(): void {
    this.leftPressed = false;
    this.rightPressed = false;
    this.triggeredForChord = false;
  }

  onKeyEvent(keyData: ImeKeyEventData): boolean {
    const { code, type, ctrlKey, altKey, metaKey } = keyData;
    const isDown = type === "keydown";
    if (ctrlKey || altKey || metaKey) {
      this.triggeredForChord = true;
      if (!isDown) {
        if (code === "ShiftLeft") this.leftPressed = false;
        if (code === "ShiftRight") this.rightPressed = false;
      }
      return false;
    }

    if (code !== "ShiftLeft" && code !== "ShiftRight") {
      if (
        (this.leftPressed || this.rightPressed) &&
        isDown &&
        !MODIFIER_KEYS.has(keyData.key)
      ) {
        // Pressing another key while holding Shift invalidates the chord.
        this.triggeredForChord = true;
      }
      return false;
    }

    if (code === "ShiftLeft") this.leftPressed = isDown;
    if (code === "ShiftRight") this.rightPressed = isDown;

    if (!this.leftPressed && !this.rightPressed) {
      this.triggeredForChord = false;
      return false;
    }

    if (isDown && this.leftPressed && this.rightPressed && !this.triggeredForChord) {
      this.triggeredForChord = true;
      return true;
    }
    return false;
  }
}

// Mirrors `okeytre::win::DualControlDetector`: triggers once per clean
// Left Ctrl + Right Ctrl chord to toggle Vietnamese input On/Off.
export class DualControlDetector {
  private leftPressed = false;
  private rightPressed = false;
  private disrupted = false;
  private triggeredForChord = false;

  reset(): void {
    this.leftPressed = false;
    this.rightPressed = false;
    this.disrupted = false;
    this.triggeredForChord = false;
  }

  onKeyEvent(keyData: ImeKeyEventData): boolean {
    const { code, key, type, shiftKey, altKey, metaKey } = keyData;
    const isDown = type === "keydown";

    if (code !== "ControlLeft" && code !== "ControlRight") {
      if ((this.leftPressed || this.rightPressed) && isDown) {
        this.disrupted = true;
      }
      return false;
    }

    if (shiftKey || altKey || metaKey) {
      this.disrupted = true;
    }

    if (code === "ControlLeft") this.leftPressed = isDown;
    if (code === "ControlRight") this.rightPressed = isDown;

    if (!this.leftPressed && !this.rightPressed) {
      this.disrupted = false;
      this.triggeredForChord = false;
      return false;
    }

    if (
      isDown &&
      this.leftPressed &&
      this.rightPressed &&
      !this.disrupted &&
      !this.triggeredForChord &&
      (key === "Control" || code.startsWith("Control"))
    ) {
      this.triggeredForChord = true;
      return true;
    }
    return false;
  }
}

export function mapKeyDataToEngineInput(
  keyData: ImeKeyEventData | null | undefined
): MappedEngineInput | null {
  if (!keyData || keyData.type !== "keydown") {
    return null;
  }
  const { key, code, ctrlKey, altKey, shiftKey, metaKey } = keyData;
  if (MODIFIER_KEYS.has(key)) {
    return null;
  }

  let modifiers: OKTModifierMask = OKTMod.NONE;
  if (shiftKey) modifiers |= OKTMod.SHIFT;
  if (ctrlKey) modifiers |= OKTMod.CONTROL;
  if (altKey) modifiers |= OKTMod.OPTION;
  if (metaKey) modifiers |= OKTMod.COMMAND;

  const specialByKey = key ? SPECIAL_KEY_MAP[key] : undefined;
  if (specialByKey !== undefined) {
    return { input: specialByKey, modifiers };
  }

  // Printable character (single code point / UTF-16 sequence such as 'a', 'A', ' ', ',')
  if (key && (key.length === 1 || Array.from(key).length === 1)) {
    return { input: key, modifiers };
  }

  const specialByCode = code ? SPECIAL_CODE_MAP[code] : undefined;
  if (specialByCode !== undefined) {
    return { input: specialByCode, modifiers };
  }

  return null;
}

export class ChromeOsImeController {
  readonly engine: OKeyTreWasmEngine;
  settings: ImeSettings;
  private readonly onSettingsChanged: SettingsChangedCallback | null;
  private readonly dualShift = new DualShiftDetector();
  private readonly dualControl = new DualControlDetector();
  private readonly session: OKeyTreSession;
  private surroundingInfo: SurroundingTextSnapshot | null = null;
  private contextType = "text";
  private unackedCursorDelta = 0;
  private pendingAutocompleteKey = false;

  constructor(
    engine: OKeyTreWasmEngine,
    initialSettings: Partial<ImeSettings> = {},
    onSettingsChanged: SettingsChangedCallback | null = null
  ) {
    this.engine = engine;
    this.settings = { ...DEFAULT_SETTINGS, ...initialSettings };
    if (
      this.settings.style !== InputStyle.OFF &&
      initialSettings.lastActiveStyle === undefined
    ) {
      this.settings.lastActiveStyle = this.settings.style;
    }
    this.onSettingsChanged = onSettingsChanged;

    this.session = engine.createBuffer({
      style: styleToC(this.settings.style),
      modernTone: this.settings.modernTone,
      uoHorn: this.settings.uoHorn,
      ngToNgh: this.settings.ngToNgh,
      nghToNg: this.settings.nghToNg,
      restoreInvalidWords: this.settings.restoreInvalidWords,
      maxBufferSize: this.settings.maxBufferSize,
    });
  }

  get isActive(): boolean {
    return (
      this.settings.style !== InputStyle.OFF &&
      this.contextType !== "password" &&
      this.contextType !== "none"
    );
  }

  applySettings(patch: Partial<ImeSettings>, emit = true): void {
    const next: ImeSettings = { ...this.settings, ...patch };
    if (
      next.style !== InputStyle.OFF &&
      next.style !== this.settings.lastActiveStyle
    ) {
      next.lastActiveStyle = next.style;
    }

    const styleChanged = next.style !== this.settings.style;
    this.settings = next;

    if (styleChanged) {
      if (next.style === InputStyle.OFF) {
        this.session.reset();
      } else {
        this.session.setStyle(styleToC(next.style));
      }
    }
    this.session.setModernTone(Boolean(next.modernTone));
    this.session.setUoHorn(Boolean(next.uoHorn));
    this.session.setNgToNgh(Boolean(next.ngToNgh));
    this.session.setNghToNg(Boolean(next.nghToNg));
    this.session.setRestoreInvalidWords(Boolean(next.restoreInvalidWords));
    const clampedMax = Math.max(
      this.engine.minBufferSize,
      Math.min(this.engine.maxBufferSize, Number(next.maxBufferSize) || 16)
    );
    this.session.setMaxSize(clampedMax);

    if (emit && typeof this.onSettingsChanged === "function") {
      this.onSettingsChanged({ ...this.settings });
    }
  }

  toggleVietnameseEnabled(): void {
    if (this.settings.style === InputStyle.OFF) {
      const target: ActiveInputStyle = this.settings.lastActiveStyle || InputStyle.TELEX;
      this.applySettings({ style: target }, true);
    } else {
      this.applySettings({ style: InputStyle.OFF }, true);
    }
  }

  onFocus(context?: ImeInputContext | null): void {
    this.contextType = context?.type || "text";
    this.surroundingInfo = null;
    this.unackedCursorDelta = 0;
    this.pendingAutocompleteKey = false;
    this.dualShift.reset();
    this.dualControl.reset();
    this.session.reset();
  }

  onBlur(): void {
    this.contextType = "none";
    this.surroundingInfo = null;
    this.unackedCursorDelta = 0;
    this.pendingAutocompleteKey = false;
    this.dualShift.reset();
    this.dualControl.reset();
    this.session.reset();
  }

  onReset(): void {
    this.unackedCursorDelta = 0;
    this.pendingAutocompleteKey = false;
    this.dualShift.reset();
    this.session.reset();
  }

  private hasActiveSelection(): boolean {
    if (!this.surroundingInfo || typeof this.surroundingInfo.text !== "string") {
      return false;
    }
    return normalizeSelectionBounds(this.surroundingInfo).hasSelection;
  }

  private finalizeEdit(edit: ImeEditAction): ImeEditAction {
    const clearSelectionFirst =
      edit.backspaceCount > 0 && this.hasActiveSelection();
    this.updateLocalSurroundingMirror(edit);
    return clearSelectionFirst ? { ...edit, clearSelectionFirst: true } : edit;
  }

  onSurroundingTextChanged(
    surroundingInfo: SurroundingTextSnapshot | null | undefined,
    _now?: number
  ): void {
    const prev = this.surroundingInfo;
    this.surroundingInfo = surroundingInfo ?? null;
    this.unackedCursorDelta = 0;

    if (!surroundingInfo || typeof surroundingInfo.text !== "string") {
      this.pendingAutocompleteKey = false;
      return;
    }

    const { selStart, selEnd, hasSelection } =
      normalizeSelectionBounds(surroundingInfo);

    if (hasSelection) {
      // Preserve the active word buffer when the browser Omnibox / combobox
      // appends a selected inline-autocomplete suffix (e.g. `tie[nphong]`).
      const prevPrefix = prev
        ? prev.text.slice(0, normalizeSelectionBounds(prev).selStart)
        : null;
      const nextPrefix = surroundingInfo.text.slice(0, selStart);
      const isInlineAutocomplete =
        selStart > 0 &&
        selEnd === surroundingInfo.text.length &&
        (this.pendingAutocompleteKey ||
          (prevPrefix !== null && prevPrefix === nextPrefix));
      this.pendingAutocompleteKey = false;
      if (!isInlineAutocomplete) {
        this.session.reset();
      }
      return;
    }

    // Any caret movement without a text change (arrow navigation, mouse click,
    // touchpad tap, word jump, or accepting autocomplete) resets the session so
    // the next keystroke seeds the full untrimmed word from `surroundingInfo`.
    if (prev && typeof prev.text === "string") {
      const prevBounds = normalizeSelectionBounds(prev);
      if (prev.text === surroundingInfo.text && prevBounds.selStart !== selStart) {
        this.pendingAutocompleteKey = false;
        this.session.reset();
      }
    }
  }

  private seedCaretIfNeeded(): void {
    if (!this.session.consumeCaretReadRequest()) {
      return;
    }
    const extracted = extractSurroundingWord(this.engine, this.surroundingInfo);
    if (!extracted) {
      return;
    }
    this.session.seedWithSurroundingText(extracted.word, extracted.caretOffset);
  }

  /**
   * Processes a ChromeOS `onKeyEvent` payload and returns:
   * - `{ handled: false }` to let ChromeOS pass the keystroke through as-is, or
   * - `{ handled: true, edit?: { backspaceCount, text } }` when consumed.
   */
  processKeyEvent(
    keyData: ImeKeyEventData | null | undefined,
    _now?: number
  ): KeyEventOutcome {
    if (!keyData) {
      return { handled: false };
    }

    // 1. Check Left Ctrl + Right Ctrl toggle (works even while style === 'off')
    if (this.dualControl.onKeyEvent(keyData)) {
      this.toggleVietnameseEnabled();
      return { handled: true };
    }

    // 2. Check Left Shift + Right Shift ad-hoc word restoration
    if (this.dualShift.onKeyEvent(keyData)) {
      if (!this.isActive) {
        return { handled: false };
      }
      const restoreEdit = this.session.restoreCurrentWord();
      if (!restoreEdit) {
        return { handled: false };
      }
      this.pendingAutocompleteKey = true;
      return { handled: true, edit: this.finalizeEdit(restoreEdit) };
    }

    if (keyData.type !== "keydown") {
      return { handled: false };
    }

    if (!this.isActive) {
      this.unackedCursorDelta = 0;
      this.pendingAutocompleteKey = false;
      this.session.reset();
      return { handled: false };
    }

    const mapped = mapKeyDataToEngineInput(keyData);
    if (!mapped) {
      return { handled: false };
    }

    const disrupting = OKTMod.CONTROL | OKTMod.OPTION | OKTMod.COMMAND;
    const isDisrupted = (mapped.modifiers & disrupting) !== 0;
    const isControlOrNav = isControlOrNavigationInput(mapped.input);
    this.pendingAutocompleteKey = !isDisrupted && !isControlOrNav;

    // When text is actively selected (such as an Omnibox inline-autocomplete
    // suffix `tie[nphong]`), Backspace/Delete deletes only the selection and
    // Left/Right collapses the selection rather than stepping inside the word.
    if (
      !isDisrupted &&
      this.hasActiveSelection() &&
      (mapped.input === "\u007F" ||
        mapped.input === "\uF728" ||
        mapped.input === "\uF702" ||
        mapped.input === "\uF703")
    ) {
      this.unackedCursorDelta = 0;
      this.session.reset();
      return { handled: false };
    }

    if (mapped.modifiers === OKTMod.NONE && mapped.input === "\uF702") {
      this.unackedCursorDelta -= 1;
    } else if (mapped.modifiers === OKTMod.NONE && mapped.input === "\uF703") {
      this.unackedCursorDelta += 1;
    }
    if (!isDisrupted && !shouldSkipCaretSeedForInput(mapped.input, mapped.modifiers)) {
      this.seedCaretIfNeeded();
    }

    const edit = this.session.handleInput(mapped.input, mapped.modifiers);
    if (!edit) {
      return { handled: false };
    }
    return { handled: true, edit: this.finalizeEdit(edit) };
  }

  private updateLocalSurroundingMirror(edit: ImeEditAction): void {
    if (!this.surroundingInfo || typeof this.surroundingInfo.text !== "string") {
      this.unackedCursorDelta = 0;
      return;
    }
    const { text, focus } = this.surroundingInfo;
    if (typeof focus !== "number") {
      this.unackedCursorDelta = 0;
      return;
    }
    const { selStart, selEnd, hasSelection } = normalizeSelectionBounds(
      this.surroundingInfo
    );
    if (hasSelection) {
      this.unackedCursorDelta = 0;
      const baseText = text.slice(0, selStart) + text.slice(selEnd);
      const delStart = Math.max(0, selStart - edit.backspaceCount);
      const nextText =
        baseText.slice(0, delStart) + edit.text + baseText.slice(selStart);
      const nextFocus = delStart + edit.text.length;
      this.surroundingInfo = {
        ...this.surroundingInfo,
        text: nextText,
        focus: nextFocus,
        anchor: nextFocus,
      };
      return;
    }
    const effectiveFocus = Math.max(
      0,
      Math.min(text.length, selStart + this.unackedCursorDelta)
    );
    this.unackedCursorDelta = 0;
    const delStart = Math.max(0, effectiveFocus - edit.backspaceCount);
    const nextText = text.slice(0, delStart) + edit.text + text.slice(effectiveFocus);
    const nextFocus = delStart + edit.text.length;
    this.surroundingInfo = {
      ...this.surroundingInfo,
      text: nextText,
      focus: nextFocus,
      anchor: nextFocus,
    };
  }
}

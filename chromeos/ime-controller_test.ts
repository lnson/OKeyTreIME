// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

import assert from "node:assert/strict";
import fs from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  ChromeOsImeController,
  InputStyle,
  type ImeKeyEventData,
} from "./extension/ime-controller.js";
import { OKeyTreWasmEngine } from "./extension/wasm-engine.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const wasmPath =
  process.env["OKEYTRE_WASM_PATH"] ||
  path.resolve(__dirname, "../bazel-bin/chromeos/okeytre_engine.wasm");

class SimulatedTextField {
  readonly ctrl: ChromeOsImeController;
  text: string;
  caret: number;

  constructor(
    ctrl: ChromeOsImeController,
    text = "",
    caret: number = text.length
  ) {
    this.ctrl = ctrl;
    this.text = text;
    this.caret = caret;
    this.ctrl.onFocus({ type: "text" });
    this.notifySurrounding(0);
  }

  private notifySurrounding(now: number): void {
    this.ctrl.onSurroundingTextChanged(
      {
        text: this.text,
        focus: this.caret,
        anchor: this.caret,
        offset: 0,
      },
      now
    );
  }

  clickAt(pos: number, now = 1000): void {
    this.caret = pos;
    this.notifySurrounding(now);
  }

  typeString(str: string, startNow = 10): string {
    let t = startNow;
    for (const ch of str) {
      const isUpper = ch !== ch.toLowerCase() && ch === ch.toUpperCase();
      this.sendKey(
        {
          type: "keydown",
          key: ch,
          code: `Key${ch.toUpperCase()}`,
          shiftKey: isUpper,
          ctrlKey: false,
          altKey: false,
          metaKey: false,
        },
        t++
      );
    }
    return this.text;
  }

  sendKey(keyData: ImeKeyEventData, now = 10): boolean {
    const res = this.ctrl.processKeyEvent(keyData, now);
    if (res.handled) {
      if (res.edit) {
        const delStart = Math.max(0, this.caret - res.edit.backspaceCount);
        this.text =
          this.text.slice(0, delStart) +
          res.edit.text +
          this.text.slice(this.caret);
        this.caret = delStart + res.edit.text.length;
        this.notifySurrounding(now);
      }
      return true;
    }
    if (
      keyData.type === "keydown" &&
      keyData.key.length === 1 &&
      !keyData.ctrlKey &&
      !keyData.altKey &&
      !keyData.metaKey
    ) {
      this.text =
        this.text.slice(0, this.caret) +
        keyData.key +
        this.text.slice(this.caret);
      this.caret += keyData.key.length;
      this.notifySurrounding(now);
    }
    return false;
  }
}

const wasmBytes = await fs.readFile(wasmPath);
const engine = await OKeyTreWasmEngine.instantiate(wasmBytes);

void test("Telex, free-order diacritics, and brand name ÔKêyTre", () => {
  const ctrl = new ChromeOsImeController(engine, {
    style: InputStyle.TELEX,
    restoreInvalidWords: true,
  });
  const field = new SimulatedTextField(ctrl);
  assert.equal(field.typeString("vieejt nam "), "việt nam ");

  const field2 = new SimulatedTextField(ctrl);
  assert.equal(field2.typeString("vietej "), "việt ");
  assert.equal(
    new SimulatedTextField(ctrl).typeString("ngieengs nghas nuwocs "),
    "nghiếng ngá nước "
  );

  // "Kêy" is non-Vietnamese, so restoreInvalidWords=true restores it to "Keey",
  // while restoreInvalidWords=false keeps "Kêy".
  assert.equal(
    new SimulatedTextField(ctrl).typeString("OO Keey Tre "),
    "Ô Keey Tre "
  );
  ctrl.applySettings({ restoreInvalidWords: false });
  assert.equal(
    new SimulatedTextField(ctrl).typeString("OO Keey Tre "),
    "Ô Kêy Tre "
  );
});

void test("VNI and VIQR input styles", () => {
  const ctrl = new ChromeOsImeController(engine, { style: InputStyle.VNI });
  const field = new SimulatedTextField(ctrl);
  assert.equal(field.typeString("Vie65t Nam "), "Việt Nam ");

  ctrl.applySettings({ style: InputStyle.VIQR });
  const fieldViqr = new SimulatedTextField(ctrl);
  assert.equal(fieldViqr.typeString("tie^'ng Vie^.t "), "tiếng Việt ");
});

void test("Automatic English word restoration on word boundary", () => {
  const ctrl = new ChromeOsImeController(engine, {
    style: InputStyle.TELEX,
    restoreInvalidWords: true,
  });
  const field = new SimulatedTextField(ctrl);
  assert.equal(
    field.typeString("gox text treen window "),
    "gõ text trên window "
  );
});

void test("Modern vs traditional Vietnamese tone placement", () => {
  const ctrl = new ChromeOsImeController(engine, {
    style: InputStyle.TELEX,
    modernTone: false,
  });
  const fieldTrad = new SimulatedTextField(ctrl);
  assert.equal(fieldTrad.typeString("hoaf "), "hòa ");

  ctrl.applySettings({ modernTone: true });
  const fieldMod = new SimulatedTextField(ctrl);
  assert.equal(fieldMod.typeString("hoaf "), "hoà ");
});

void test("Dual-Shift restores current/just-ended word to raw English", () => {
  const ctrl = new ChromeOsImeController(engine, {
    style: InputStyle.TELEX,
    restoreInvalidWords: true,
  });
  const field = new SimulatedTextField(ctrl);
  assert.equal(field.typeString("roof "), "rồ ");

  field.sendKey({ type: "keydown", key: "Shift", code: "ShiftLeft" });
  field.sendKey({ type: "keydown", key: "Shift", code: "ShiftRight" });
  field.sendKey({ type: "keyup", key: "Shift", code: "ShiftLeft" });
  field.sendKey({ type: "keyup", key: "Shift", code: "ShiftRight" });
  assert.equal(field.text, "roof ");
});

void test("Dual-Control toggles Vietnamese input Off and back On (ignoring Ctrl+C)", () => {
  const ctrl = new ChromeOsImeController(engine, { style: InputStyle.VNI });
  const field = new SimulatedTextField(ctrl);

  // Ctrl+C followed by Right Ctrl should NOT toggle
  field.sendKey({
    type: "keydown",
    key: "Control",
    code: "ControlLeft",
    ctrlKey: true,
  });
  field.sendKey({ type: "keydown", key: "c", code: "KeyC", ctrlKey: true });
  field.sendKey({
    type: "keydown",
    key: "Control",
    code: "ControlRight",
    ctrlKey: true,
  });
  field.sendKey({ type: "keyup", key: "Control", code: "ControlLeft" });
  field.sendKey({ type: "keyup", key: "Control", code: "ControlRight" });
  assert.equal(ctrl.settings.style, InputStyle.VNI);

  // Clean Left Ctrl + Right Ctrl chord toggles Off
  field.sendKey({
    type: "keydown",
    key: "Control",
    code: "ControlLeft",
    ctrlKey: true,
  });
  field.sendKey({
    type: "keydown",
    key: "Control",
    code: "ControlRight",
    ctrlKey: true,
  });
  field.sendKey({ type: "keyup", key: "Control", code: "ControlLeft" });
  field.sendKey({ type: "keyup", key: "Control", code: "ControlRight" });
  assert.equal(ctrl.settings.style, InputStyle.OFF);
  assert.equal(field.typeString("Vie65t "), "Vie65t ");

  // Second clean chord restores VNI
  field.sendKey({
    type: "keydown",
    key: "Control",
    code: "ControlLeft",
    ctrlKey: true,
  });
  field.sendKey({
    type: "keydown",
    key: "Control",
    code: "ControlRight",
    ctrlKey: true,
  });
  field.sendKey({ type: "keyup", key: "Control", code: "ControlLeft" });
  field.sendKey({ type: "keyup", key: "Control", code: "ControlRight" });
  assert.equal(ctrl.settings.style, InputStyle.VNI);
});

void test("Smart cursor editing via onSurroundingTextChanged when clicking into existing word", () => {
  const ctrl = new ChromeOsImeController(engine, { style: InputStyle.TELEX });
  const field = new SimulatedTextField(ctrl, "xin chao ban", 12);

  // Click right at the end of "chao" (index 8) after >80ms idle and add grave tone 'f'
  field.clickAt(8, 500);
  field.typeString("f", 600);
  assert.equal(field.text, "xin chào ban");
});

void test("Password fields bypass IME completely", () => {
  const ctrl = new ChromeOsImeController(engine, { style: InputStyle.TELEX });
  ctrl.onFocus({ type: "password" });
  const res = ctrl.processKeyEvent({
    type: "keydown",
    key: "s",
    code: "KeyS",
  });
  assert.equal(res.handled, false);
});

void test("Chrome i18n _locales catalogs and manifest placeholders are valid", async () => {
  const extSourceDir = path.resolve(__dirname, "../extension");
  const candidateDir =
    process.env["OKEYTRE_EXT_DIR"] ||
    (await fs
      .readFile(path.resolve(__dirname, "extension/manifest.json"))
      .then(() => path.resolve(__dirname, "extension"))
      .catch(() => extSourceDir));

  const decodeText = (bytes: Uint8Array): string =>
    new TextDecoder("utf-8").decode(bytes);

  const [manifestRaw, enRaw, viRaw, htmlRaw] = await Promise.all([
    fs.readFile(path.resolve(candidateDir, "manifest.json")).then(decodeText),
    fs
      .readFile(path.resolve(candidateDir, "_locales/en/messages.json"))
      .then(decodeText),
    fs
      .readFile(path.resolve(candidateDir, "_locales/vi/messages.json"))
      .then(decodeText),
    fs.readFile(path.resolve(candidateDir, "options.html")).then(decodeText),
  ]);

  const manifest = JSON.parse(manifestRaw) as {
    default_locale?: string;
    input_components?: Array<{ language?: string[]; layouts?: string[] }>;
  };
  const en = JSON.parse(enRaw) as Record<string, { message: string }>;
  const vi = JSON.parse(viRaw) as Record<string, { message: string }>;

  assert.equal(manifest.default_locale, "en");
  // Primary language must be solely ["vi"] so ChromeOS's shelf indicator shows "VI" rather than "EN".
  assert.deepEqual(manifest.input_components?.[0]?.language, ["vi"]);
  assert.deepEqual(manifest.input_components?.[0]?.layouts, ["us"]);
  // ASCII input-method name "OKeyTre" so users can search for it before enabling a Vietnamese IME.
  assert.equal(en["imeName"]?.message, "OKeyTre");
  assert.equal(vi["imeName"]?.message, "OKeyTre");
  assert.deepEqual(Object.keys(en).sort(), Object.keys(vi).sort());

  // Verify every __MSG_...__ placeholder in manifest.json exists in _locales
  for (const match of manifestRaw.matchAll(/__MSG_([A-Za-z0-9_]+)__/g)) {
    const key = match[1];
    assert.ok(key && en[key]?.message, `Missing en message for ${key}`);
    assert.ok(key && vi[key]?.message, `Missing vi message for ${key}`);
  }

  // Verify every data-i18n* attribute in options.html exists in _locales
  for (const match of htmlRaw.matchAll(
    /data-i18n(?:-formatted|-placeholder)?="([^"]+)"/g
  )) {
    const key = match[1];
    assert.ok(key && en[key]?.message, `Missing en message for HTML key ${key}`);
    assert.ok(key && vi[key]?.message, `Missing vi message for HTML key ${key}`);
  }

  // Verify Chrome Web Store manifest field length limits
  for (const catalog of [en, vi]) {
    assert.ok((catalog["extName"]?.message.length ?? 999) <= 75);
    assert.ok((catalog["extDescription"]?.message.length ?? 999) <= 132);
  }
});

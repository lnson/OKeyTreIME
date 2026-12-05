// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

export const OKTStyle = Object.freeze({
  TELEX: 0,
  VNI: 1,
  VIQR: 2,
} as const);

export type OKTStyleValue = (typeof OKTStyle)[keyof typeof OKTStyle];

export const OKTMod = Object.freeze({
  NONE: 0,
  SHIFT: 1 << 0,
  CONTROL: 1 << 1,
  OPTION: 1 << 2,
  COMMAND: 1 << 3,
} as const);

export type OKTModifierMask = number;

export interface ImeEditAction {
  readonly backspaceCount: number;
  readonly text: string;
  readonly clearSelectionFirst?: boolean;
}

export interface SessionOptions {
  readonly style?: OKTStyleValue;
  readonly modernTone?: boolean;
  readonly uoHorn?: boolean;
  readonly ngToNgh?: boolean;
  readonly nghToNg?: boolean;
  readonly restoreInvalidWords?: boolean;
  readonly maxBufferSize?: number;
}

export type WasmSource = Response | BufferSource | WebAssembly.Module;

export interface OKeyTreWasmExports {
  readonly memory: WebAssembly.Memory;
  readonly _initialize?: () => void;

  readonly okeytre_wasm_alloc: (byteSize: number) => number;
  readonly okeytre_wasm_free: (ptr: number) => void;
  readonly okeytre_get_default_max_buffer_size: () => number;
  readonly okeytre_get_min_buffer_size: () => number;
  readonly okeytre_get_max_buffer_size: () => number;

  readonly okeytre_is_word_boundary: (codeUnit: number) => number;

  readonly okeytre_buffer_create: (
    style: OKTStyleValue,
    modernTone: number,
    uoHorn: number,
    ngToNgh: number,
    nghToNg: number,
    maxBufferSize: number
  ) => number;
  readonly okeytre_buffer_destroy: (bufferPtr: number) => void;
  readonly okeytre_buffer_reset: (bufferPtr: number) => void;

  readonly okeytre_buffer_get_style: (bufferPtr: number) => OKTStyleValue;
  readonly okeytre_buffer_set_style: (
    bufferPtr: number,
    style: OKTStyleValue
  ) => void;

  readonly okeytre_buffer_get_modern_tone: (bufferPtr: number) => number;
  readonly okeytre_buffer_set_modern_tone: (
    bufferPtr: number,
    enabled: number
  ) => void;

  readonly okeytre_buffer_get_uo_horn: (bufferPtr: number) => number;
  readonly okeytre_buffer_set_uo_horn: (
    bufferPtr: number,
    enabled: number
  ) => void;

  readonly okeytre_buffer_get_ng_to_ngh: (bufferPtr: number) => number;
  readonly okeytre_buffer_set_ng_to_ngh: (
    bufferPtr: number,
    enabled: number
  ) => void;

  readonly okeytre_buffer_get_ngh_to_ng: (bufferPtr: number) => number;
  readonly okeytre_buffer_set_ngh_to_ng: (
    bufferPtr: number,
    enabled: number
  ) => void;

  readonly okeytre_buffer_get_restore_invalid_words: (
    bufferPtr: number
  ) => number;
  readonly okeytre_buffer_set_restore_invalid_words: (
    bufferPtr: number,
    enabled: number
  ) => void;

  readonly okeytre_buffer_get_max_size: (bufferPtr: number) => number;
  readonly okeytre_buffer_set_max_size: (
    bufferPtr: number,
    maxBufferSize: number
  ) => void;

  readonly okeytre_buffer_consume_caret_read_request: (
    bufferPtr: number
  ) => number;

  readonly okeytre_buffer_seed_with_surrounding_text: (
    bufferPtr: number,
    wordPtr: number,
    wordLen: number,
    caretPos: number
  ) => void;

  readonly okeytre_buffer_handle_input: (
    bufferPtr: number,
    inputPtr: number,
    inputLen: number,
    modifiers: number,
    outBackspaceCountPtr: number,
    outTextPtr: number,
    outTextCapacity: number,
    outTextLenPtr: number
  ) => number;

  readonly okeytre_buffer_restore_current_word: (
    bufferPtr: number,
    outBackspaceCountPtr: number,
    outTextPtr: number,
    outTextCapacity: number,
    outTextLenPtr: number
  ) => number;
}

export const SCRATCH_CODE_UNITS = 1024;

function isFetchResponse(value: WasmSource): value is Response {
  return typeof Response !== "undefined" && value instanceof Response;
}

function createWasiStubs(): WebAssembly.Imports {
  return {
    wasi_snapshot_preview1: {
      proc_exit(code: number): never {
        throw new Error(`Wasm exited with code ${code}`);
      },
      fd_close(): number {
        return 0;
      },
      fd_seek(): number {
        return 0;
      },
      fd_write(): number {
        return 0;
      },
      environ_sizes_get(): number {
        return 0;
      },
      environ_get(): number {
        return 0;
      },
    },
    env: {
      emscripten_notify_memory_growth(): void {},
    },
  };
}

export class OKeyTreWasmEngine {
  readonly exports: OKeyTreWasmExports;
  readonly memory: WebAssembly.Memory;
  readonly scratchPtr: number;
  readonly backspacePtr: number;
  readonly outLenPtr: number;
  readonly inBufPtr: number;
  readonly outBufPtr: number;

  constructor(instance: WebAssembly.Instance) {
    this.exports = instance.exports as unknown as OKeyTreWasmExports;
    this.memory = this.exports.memory;
    if (typeof this.exports._initialize === "function") {
      this.exports._initialize();
    }

    // Allocate reusable scratch space:
    // [0..3]: int32 out_backspace_count
    // [4..7]: int32 out_text_len
    // [8..8 + 2048): uint16 input_buf[1024]
    // [2056..2056 + 2048): uint16 out_buf[1024]
    const totalBytes = 8 + SCRATCH_CODE_UNITS * 2 * 2;
    this.scratchPtr = this.exports.okeytre_wasm_alloc(totalBytes);
    if (!this.scratchPtr) {
      throw new Error("Failed to allocate Wasm scratch buffer");
    }
    this.backspacePtr = this.scratchPtr;
    this.outLenPtr = this.scratchPtr + 4;
    this.inBufPtr = this.scratchPtr + 8;
    this.outBufPtr = this.scratchPtr + 8 + SCRATCH_CODE_UNITS * 2;
  }

  static async instantiate(
    wasmBytesOrResponse: WasmSource
  ): Promise<OKeyTreWasmEngine> {
    const imports = createWasiStubs();
    if (isFetchResponse(wasmBytesOrResponse)) {
      if (typeof WebAssembly.instantiateStreaming === "function") {
        try {
          const streamed = await WebAssembly.instantiateStreaming(
            wasmBytesOrResponse,
            imports
          );
          return new OKeyTreWasmEngine(streamed.instance);
        } catch {
          const buf = await wasmBytesOrResponse.arrayBuffer();
          const fallback = await WebAssembly.instantiate(buf, imports);
          return new OKeyTreWasmEngine(fallback.instance);
        }
      }
      const buf = await wasmBytesOrResponse.arrayBuffer();
      const instantiated = await WebAssembly.instantiate(buf, imports);
      return new OKeyTreWasmEngine(instantiated.instance);
    }

    const mod =
      wasmBytesOrResponse instanceof WebAssembly.Module
        ? wasmBytesOrResponse
        : await WebAssembly.compile(wasmBytesOrResponse);
    const instance = await WebAssembly.instantiate(mod, imports);
    return new OKeyTreWasmEngine(instance);
  }

  writeUtf16(str: string, maxUnits: number = SCRATCH_CODE_UNITS): number {
    const len = Math.min(str.length, maxUnits);
    const u16 = new Uint16Array(this.memory.buffer, this.inBufPtr, len);
    for (let i = 0; i < len; i++) {
      u16[i] = str.charCodeAt(i);
    }
    return len;
  }

  readAction(): ImeEditAction {
    const dv = new DataView(this.memory.buffer);
    const backspaceCount = dv.getInt32(this.backspacePtr, true);
    const outLen = Math.min(
      Math.max(0, dv.getInt32(this.outLenPtr, true)),
      SCRATCH_CODE_UNITS
    );
    let text = "";
    if (outLen > 0) {
      const u16 = new Uint16Array(this.memory.buffer, this.outBufPtr, outLen);
      text = String.fromCharCode(...u16);
    }
    return { backspaceCount, text };
  }

  isWordBoundary(codeUnit: number): boolean {
    return Boolean(this.exports.okeytre_is_word_boundary(codeUnit & 0xffff));
  }

  get defaultMaxBufferSize(): number {
    return this.exports.okeytre_get_default_max_buffer_size();
  }

  get minBufferSize(): number {
    return this.exports.okeytre_get_min_buffer_size();
  }

  get maxBufferSize(): number {
    return this.exports.okeytre_get_max_buffer_size();
  }

  createBuffer(options: SessionOptions = {}): OKeyTreSession {
    return new OKeyTreSession(this, options);
  }
}

export class OKeyTreSession {
  private readonly engine: OKeyTreWasmEngine;
  private ptr: number;

  constructor(engine: OKeyTreWasmEngine, options: SessionOptions = {}) {
    this.engine = engine;
    const {
      style = OKTStyle.TELEX,
      modernTone = false,
      uoHorn = true,
      ngToNgh = true,
      nghToNg = true,
      restoreInvalidWords = true,
      maxBufferSize = engine.defaultMaxBufferSize,
    } = options;

    this.ptr = engine.exports.okeytre_buffer_create(
      style,
      modernTone ? 1 : 0,
      uoHorn ? 1 : 0,
      ngToNgh ? 1 : 0,
      nghToNg ? 1 : 0,
      maxBufferSize
    );
    if (!this.ptr) {
      throw new Error("okeytre_buffer_create returned null");
    }
    engine.exports.okeytre_buffer_set_restore_invalid_words(
      this.ptr,
      restoreInvalidWords ? 1 : 0
    );
  }

  destroy(): void {
    if (this.ptr) {
      this.engine.exports.okeytre_buffer_destroy(this.ptr);
      this.ptr = 0;
    }
  }

  reset(): void {
    if (this.ptr) {
      this.engine.exports.okeytre_buffer_reset(this.ptr);
    }
  }

  setStyle(style: OKTStyleValue): void {
    if (this.ptr) {
      this.engine.exports.okeytre_buffer_set_style(this.ptr, style);
    }
  }

  setModernTone(enabled: boolean): void {
    if (this.ptr) {
      this.engine.exports.okeytre_buffer_set_modern_tone(
        this.ptr,
        enabled ? 1 : 0
      );
    }
  }

  setUoHorn(enabled: boolean): void {
    if (this.ptr) {
      this.engine.exports.okeytre_buffer_set_uo_horn(this.ptr, enabled ? 1 : 0);
    }
  }

  setNgToNgh(enabled: boolean): void {
    if (this.ptr) {
      this.engine.exports.okeytre_buffer_set_ng_to_ngh(
        this.ptr,
        enabled ? 1 : 0
      );
    }
  }

  setNghToNg(enabled: boolean): void {
    if (this.ptr) {
      this.engine.exports.okeytre_buffer_set_ngh_to_ng(
        this.ptr,
        enabled ? 1 : 0
      );
    }
  }

  setRestoreInvalidWords(enabled: boolean): void {
    if (this.ptr) {
      this.engine.exports.okeytre_buffer_set_restore_invalid_words(
        this.ptr,
        enabled ? 1 : 0
      );
    }
  }

  setMaxSize(size: number): void {
    if (this.ptr) {
      this.engine.exports.okeytre_buffer_set_max_size(this.ptr, size);
    }
  }

  consumeCaretReadRequest(): boolean {
    if (!this.ptr) return false;
    return Boolean(
      this.engine.exports.okeytre_buffer_consume_caret_read_request(this.ptr)
    );
  }

  seedWithSurroundingText(wordStr: string, caretPos: number): void {
    if (!this.ptr || !wordStr) return;
    const len = this.engine.writeUtf16(wordStr);
    this.engine.exports.okeytre_buffer_seed_with_surrounding_text(
      this.ptr,
      this.engine.inBufPtr,
      len,
      caretPos
    );
  }

  handleInput(
    inputStr: string,
    modifiers: OKTModifierMask = OKTMod.NONE
  ): ImeEditAction | null {
    if (!this.ptr || !inputStr) return null;
    const len = this.engine.writeUtf16(inputStr);
    const dv = new DataView(this.engine.memory.buffer);
    dv.setInt32(this.engine.backspacePtr, 0, true);
    dv.setInt32(this.engine.outLenPtr, 0, true);

    const handled = this.engine.exports.okeytre_buffer_handle_input(
      this.ptr,
      this.engine.inBufPtr,
      len,
      modifiers >>> 0,
      this.engine.backspacePtr,
      this.engine.outBufPtr,
      SCRATCH_CODE_UNITS,
      this.engine.outLenPtr
    );
    if (!handled) return null;
    return this.engine.readAction();
  }

  restoreCurrentWord(): ImeEditAction | null {
    if (!this.ptr) return null;
    const dv = new DataView(this.engine.memory.buffer);
    dv.setInt32(this.engine.backspacePtr, 0, true);
    dv.setInt32(this.engine.outLenPtr, 0, true);

    const handled = this.engine.exports.okeytre_buffer_restore_current_word(
      this.ptr,
      this.engine.backspacePtr,
      this.engine.outBufPtr,
      SCRATCH_CODE_UNITS,
      this.engine.outLenPtr
    );
    if (!handled) return null;
    return this.engine.readAction();
  }
}

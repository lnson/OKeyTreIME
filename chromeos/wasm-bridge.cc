// Copyright (C) 2026 lnson
// SPDX-License-Identifier: GPL-3.0-only

// Minimal WebAssembly memory allocation helpers alongside `okeytre-engine.h`
// exports so the ChromeOS extension service worker can reuse fixed UTF-16
// scratch buffers without Emscripten JS glue.

#include <stdint.h>
#include <stdlib.h>

#include "OKeyTre/ime/core/okeytre-engine.h"

extern "C" {

void* okeytre_wasm_alloc(int32_t byte_size) {
  if (byte_size <= 0) {
    return nullptr;
  }
  return malloc(static_cast<size_t>(byte_size));
}

void okeytre_wasm_free(void* ptr) { free(ptr); }

int32_t okeytre_get_default_max_buffer_size() {
  return OKT_BUFFER_DEFAULT_MAX_SIZE;
}

int32_t okeytre_get_min_buffer_size() { return OKT_BUFFER_MIN_SIZE; }

int32_t okeytre_get_max_buffer_size() { return OKT_BUFFER_MAX_SIZE; }

}  // extern "C"

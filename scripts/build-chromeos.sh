#!/bin/zsh
# Copyright (C) 2026 lnson
# SPDX-License-Identifier: GPL-3.0-only
#
# Builds the WebAssembly-powered ChromeOS Input Method Extension (`OKeyTre`),
# runs the automated Wasm + ChromeOS controller unit tests, and outputs:
#   - `build/OKeyTre-ChromeOS.zip` (ready for Chrome Web Store upload)
#   - `build/chromeos-extension/`  (ready for `chrome://extensions` Load unpacked)

set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"
cd "$REPO_ROOT"

echo "==> Building WebAssembly engine & TypeScript ChromeOS extension package..."
bazel build -c opt //:OKeyTreChromeOS //chromeos:okeytre_engine_wasm

echo "==> Running ChromeOS Wasm IME controller TypeScript tests..."
bazel test -c opt //chromeos:ime-controller_test

ZIP_BIN="$REPO_ROOT/bazel-bin/chromeos/OKeyTre-ChromeOS.zip"

OUT_DIR="$REPO_ROOT/build"
UNPACKED_DIR="$OUT_DIR/chromeos-extension"
rm -rf "$UNPACKED_DIR"
mkdir -p "$UNPACKED_DIR"

unzip -q "$ZIP_BIN" -d "$UNPACKED_DIR"
cp -f "$ZIP_BIN" "$OUT_DIR/OKeyTre-ChromeOS.zip"
chmod -R u+w "$UNPACKED_DIR" "$OUT_DIR/OKeyTre-ChromeOS.zip"

echo "==> Built ChromeOS extension:"
echo "    Archive:  $OUT_DIR/OKeyTre-ChromeOS.zip"
echo "    Unpacked: $UNPACKED_DIR"

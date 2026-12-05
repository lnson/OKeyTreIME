#!/bin/zsh
# Copyright (C) 2026 lnson
# SPDX-License-Identifier: GPL-3.0-only
#
# Builds the WebAssembly-powered ChromeOS Input Method Extension (`OKeyTre`),
# runs the automated Wasm + ChromeOS controller unit tests, and outputs:
#   - `build/OKeyTre-ChromeOS.crx` (packed CRX3 for local ChromeOS testing)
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

PEM_KEY="$OUT_DIR/OKeyTre-ChromeOS.pem"
CRX_OUT="$OUT_DIR/OKeyTre-ChromeOS.crx"
if [[ ! -f "$PEM_KEY" ]]; then
  /usr/bin/openssl genrsa -out "$PEM_KEY" 2048 >/dev/null 2>&1
  chmod 600 "$PEM_KEY"
fi

EXT_ID="$(python3 - "$OUT_DIR/OKeyTre-ChromeOS.zip" "$PEM_KEY" "$CRX_OUT" <<'PY'
import hashlib, struct, subprocess, sys

zip_path, pem_path, crx_path = sys.argv[1], sys.argv[2], sys.argv[3]

def encode_varint(v: int) -> bytes:
    out = bytearray()
    while v > 0x7F:
        out.append((v & 0x7F) | 0x80)
        v >>= 7
    out.append(v)
    return bytes(out)

def pb_bytes(field_no: int, payload: bytes) -> bytes:
    return encode_varint((field_no << 3) | 2) + encode_varint(len(payload)) + payload

pub_der = subprocess.check_output(
    ["/usr/bin/openssl", "rsa", "-in", pem_path, "-pubout", "-outform", "DER"],
    stderr=subprocess.DEVNULL,
)
crx_id = hashlib.sha256(pub_der).digest()[:16]
signed_header_data = pb_bytes(1, crx_id)

with open(zip_path, "rb") as f:
    zip_bytes = f.read()

to_sign = (
    b"CRX3 SignedData\x00"
    + struct.pack("<I", len(signed_header_data))
    + signed_header_data
    + zip_bytes
)
sig = subprocess.check_output(
    ["/usr/bin/openssl", "dgst", "-sha256", "-sign", pem_path],
    input=to_sign,
    stderr=subprocess.DEVNULL,
)

proof = pb_bytes(1, pub_der) + pb_bytes(2, sig)
header = pb_bytes(2, proof) + pb_bytes(10000, signed_header_data)

with open(crx_path, "wb") as f:
    f.write(b"Cr24" + struct.pack("<II", 3, len(header)) + header + zip_bytes)

print("".join(chr(ord("a") + nibble) for b in crx_id for nibble in (b >> 4, b & 0x0F)))
PY
)"

echo "==> Built ChromeOS extension:"
echo "    CRX3:     $CRX_OUT (dev ID: $EXT_ID)"
echo "    Archive:  $OUT_DIR/OKeyTre-ChromeOS.zip"
echo "    Unpacked: $UNPACKED_DIR"

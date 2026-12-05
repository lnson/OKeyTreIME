#!/bin/zsh
# Copyright (C) 2026 lnson
# SPDX-License-Identifier: GPL-3.0-only
#
# Builds, tests, packages, and deploys the ÔKêyTre ChromeOS Input Method
# Extension (`build/OKeyTre-ChromeOS.zip`) to the Chrome Web Store (API v2)
# and/or GitHub Releases (`chromeos-v<version>`).
#
# Note on First-Time Chrome Web Store Submission:
#   Google requires creating the initial extension item ONCE manually in the
#   Chrome Web Store Developer Dashboard (https://chrome.google.com/webstore/devconsole)
#   to obtain an Item ID (`CWS_ITEM_ID`) and fill out store listing metadata,
#   screenshots, and privacy justifications. Every subsequent version upload
#   and review submission is 100% automated by this script.
#
# Usage:
#   ./scripts/release-chromeos.sh [version] [options]
#
# Examples:
#   ./scripts/release-chromeos.sh --setup-oauth             # One-time OAuth refresh-token setup (.cws.env)
#   ./scripts/release-chromeos.sh --status                  # Check current Chrome Web Store review/publish status
#   ./scripts/release-chromeos.sh 0.1.0 --upload            # Bump version, build, test, upload draft to CWS
#   ./scripts/release-chromeos.sh 0.1.0 --publish-store     # Bump, build, test, upload & submit for CWS review
#   ./scripts/release-chromeos.sh 0.1.0 --publish-all       # Publish to both Chrome Web Store and GitHub Releases

set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"
cd "$REPO_ROOT"

MANIFEST_PATH="$REPO_ROOT/chromeos/extension/manifest.json"
CWS_ENV_FILE="$REPO_ROOT/.cws.env"
GITHUB_REPO="lnson/OKeyTreIME"
CWS_API_BASE="https://chromewebstore.googleapis.com"
OAUTH_TOKEN_URL="https://oauth2.googleapis.com/token"
CWS_SCOPE="https://www.googleapis.com/auth/chromewebstore"

usage() {
  cat <<'EOF'
Usage: ./scripts/release-chromeos.sh [version] [options]

Arguments:
  version                      Optional target version (1-4 dot-separated integers, e.g. 1.0.1).
                               Updates chromeos/extension/manifest.json before building.

Chrome Web Store Options (API v2):
  --setup-oauth                Interactive one-time helper to generate CWS_REFRESH_TOKEN and save .cws.env
  --status                     Fetch and display current Chrome Web Store item status (:fetchStatus)
  --upload                     Upload packaged .zip to Chrome Web Store as a draft (without submitting)
  --publish-store              Upload packaged .zip and submit it for Chrome Web Store review (:publish)
  --staged                     Use STAGED_PUBLISH (manual rollout after review approval) with --publish-store

GitHub Release Options:
  --publish-github             Publish chromeos-v<version> release & zip to GitHub Releases (via `gh`)
  --publish-all                Shorthand for --publish-store --publish-github
  --prerelease                 Mark the GitHub Release as a pre-release

Build Options:
  --publish-only               Reuse existing build/OKeyTre-ChromeOS.zip without rebuilding
  --skip-tests                 Skip running Bazel Wasm/TypeScript unit tests
  --open                       Reveal packaged zip in Finder when finished
  --env-file <path>            Path to CWS credentials file (default: ./.cws.env)
  -h, --help                   Show this help message

Required Credentials (via .cws.env or environment variables):
  CWS_PUBLISHER_ID             Publisher ID from CWS Developer Dashboard -> Account
  CWS_ITEM_ID                  32-char Extension ID from CWS Developer Dashboard item URL
  CWS_CLIENT_ID                Google Cloud OAuth 2.0 Desktop App Client ID
  CWS_CLIENT_SECRET            Google Cloud OAuth 2.0 Desktop App Client Secret
  CWS_REFRESH_TOKEN            OAuth 2.0 Refresh Token (generated via --setup-oauth)
EOF
}

TARGET_VERSION=""
DO_SETUP_OAUTH=0
DO_STATUS_ONLY=0
DO_UPLOAD_CWS=0
DO_PUBLISH_CWS=0
STAGED_PUBLISH=0
DO_PUBLISH_GITHUB=0
PUBLISH_ONLY=0
RUN_TESTS=1
PRERELEASE=0
REVEAL_IN_FINDER=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --setup-oauth)
      DO_SETUP_OAUTH=1
      shift
      ;;
    --status)
      DO_STATUS_ONLY=1
      shift
      ;;
    --upload)
      DO_UPLOAD_CWS=1
      shift
      ;;
    --publish-store)
      DO_UPLOAD_CWS=1
      DO_PUBLISH_CWS=1
      shift
      ;;
    --staged)
      STAGED_PUBLISH=1
      shift
      ;;
    --publish-github)
      DO_PUBLISH_GITHUB=1
      shift
      ;;
    --publish-all)
      DO_UPLOAD_CWS=1
      DO_PUBLISH_CWS=1
      DO_PUBLISH_GITHUB=1
      shift
      ;;
    --prerelease)
      PRERELEASE=1
      shift
      ;;
    --publish-only)
      PUBLISH_ONLY=1
      shift
      ;;
    --skip-tests)
      RUN_TESTS=0
      shift
      ;;
    --open)
      REVEAL_IN_FINDER=1
      shift
      ;;
    --env-file)
      CWS_ENV_FILE="${2:?missing value for --env-file}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      echo "error: unknown option '$1'" >&2
      usage >&2
      exit 1
      ;;
    *)
      if [[ -z "$TARGET_VERSION" ]]; then
        TARGET_VERSION="$1"
        shift
      else
        echo "error: unexpected positional argument '$1'" >&2
        usage >&2
        exit 1
      fi
      ;;
  esac
done

load_cws_env() {
  if [[ -f "$CWS_ENV_FILE" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "$CWS_ENV_FILE"
    set +a
  fi
}

require_cws_credentials() {
  load_cws_env
  local missing=()
  [[ -z "${CWS_PUBLISHER_ID:-}" ]] && missing+=("CWS_PUBLISHER_ID")
  [[ -z "${CWS_ITEM_ID:-}" ]] && missing+=("CWS_ITEM_ID")
  [[ -z "${CWS_CLIENT_ID:-}" ]] && missing+=("CWS_CLIENT_ID")
  [[ -z "${CWS_CLIENT_SECRET:-}" ]] && missing+=("CWS_CLIENT_SECRET")
  [[ -z "${CWS_REFRESH_TOKEN:-}" ]] && missing+=("CWS_REFRESH_TOKEN")

  if (( ${#missing[@]} > 0 )); then
    echo "error: missing Chrome Web Store API credentials: ${missing[*]}" >&2
    echo "       Run './scripts/release-chromeos.sh --setup-oauth' or populate $CWS_ENV_FILE." >&2
    exit 1
  fi
}

fetch_cws_access_token() {
  local resp
  resp="$(curl -fsSL -X POST "$OAUTH_TOKEN_URL" \
    -d "client_id=${CWS_CLIENT_ID}" \
    -d "client_secret=${CWS_CLIENT_SECRET}" \
    -d "refresh_token=${CWS_REFRESH_TOKEN}" \
    -d "grant_type=refresh_token")"

  python3 -c '
import json, sys
data = json.loads(sys.stdin.read())
token = data.get("access_token")
if not token:
    sys.stderr.write(f"Failed to obtain access_token: {data}\n")
    sys.exit(1)
print(token)
' <<<"$resp"
}

run_oauth_setup() {
  load_cws_env
  echo "================================================================="
  echo " Chrome Web Store API v2 — One-Time OAuth Setup"
  echo "================================================================="
  echo "Prerequisites (in Google Cloud Console & CWS Developer Dashboard):"
  echo "  1. Enable 'Chrome Web Store API' in your Google Cloud project."
  echo "  2. Create an OAuth 2.0 Client ID of type 'Desktop app'."
  echo "  3. Upload your initial zip once in https://chrome.google.com/webstore/devconsole"
  echo "     to obtain your Publisher ID and 32-char Extension Item ID."
  echo ""

  local publisher_id="${CWS_PUBLISHER_ID:-}"
  local item_id="${CWS_ITEM_ID:-}"
  local client_id="${CWS_CLIENT_ID:-}"
  local client_secret="${CWS_CLIENT_SECRET:-}"

  vared -p "Publisher ID [${publisher_id}]: " publisher_id
  vared -p "Extension Item ID (32 chars) [${item_id}]: " item_id
  vared -p "OAuth Desktop Client ID [${client_id}]: " client_id
  vared -p "OAuth Desktop Client Secret [${client_secret}]: " client_secret

  if [[ -z "$client_id" || -z "$client_secret" ]]; then
    echo "error: Client ID and Client Secret are required." >&2
    exit 1
  fi

  local port=8765
  local redirect_uri="http://127.0.0.1:${port}"
  local auth_url="https://accounts.google.com/o/oauth2/v2/auth?response_type=code&scope=${CWS_SCOPE}&access_type=offline&prompt=consent&client_id=${client_id}&redirect_uri=${redirect_uri}"

  echo ""
  echo "==> Opening browser for Google OAuth consent (listening on ${redirect_uri})..."
  echo "    URL: $auth_url"
  open "$auth_url" 2>/dev/null || true

  local auth_code
  auth_code="$(python3 - "$port" <<'PY'
import http.server, sys, urllib.parse

port = int(sys.argv[1])
captured = {"code": None}

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        qs = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        code = (qs.get("code") or [None])[0]
        captured["code"] = code
        self.send_response(200 if code else 400)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        msg = "ÔKêyTre Chrome Web Store authorization succeeded. You may close this tab." if code else "Authorization failed (missing code)."
        self.wfile.write(f"<html><body style='font-family:sans-serif;padding:2rem'><h2>{msg}</h2></body></html>".encode("utf-8"))
    def log_message(self, *_args):
        pass

server = http.server.HTTPServer(("127.0.0.1", port), Handler)
server.handle_request()
if not captured["code"]:
    sys.exit(1)
print(captured["code"])
PY
)"

  echo "==> Exchanging authorization code for refresh token..."
  local token_resp refresh_token
  token_resp="$(curl -fsSL -X POST "$OAUTH_TOKEN_URL" \
    -d "client_id=${client_id}" \
    -d "client_secret=${client_secret}" \
    -d "code=${auth_code}" \
    -d "grant_type=authorization_code" \
    -d "redirect_uri=${redirect_uri}")"

  refresh_token="$(python3 -c '
import json, sys
data = json.loads(sys.stdin.read())
rt = data.get("refresh_token")
if not rt:
    sys.stderr.write(f"No refresh_token returned: {data}\n")
    sys.exit(1)
print(rt)
' <<<"$token_resp")"

  umask 077
  cat >"$CWS_ENV_FILE" <<EOF
CWS_PUBLISHER_ID="${publisher_id}"
CWS_ITEM_ID="${item_id}"
CWS_CLIENT_ID="${client_id}"
CWS_CLIENT_SECRET="${client_secret}"
CWS_REFRESH_TOKEN="${refresh_token}"
EOF
  chmod 600 "$CWS_ENV_FILE"
  echo "✅ Saved Chrome Web Store credentials to $CWS_ENV_FILE (chmod 600, gitignored)."
}

if [[ "$DO_SETUP_OAUTH" -eq 1 ]]; then
  run_oauth_setup
  exit 0
fi

if [[ "$DO_STATUS_ONLY" -eq 1 ]]; then
  require_cws_credentials
  ACCESS_TOKEN="$(fetch_cws_access_token)"
  STATUS_URL="${CWS_API_BASE}/v2/publishers/${CWS_PUBLISHER_ID}/items/${CWS_ITEM_ID}:fetchStatus"
  echo "==> Fetching Chrome Web Store status for item ${CWS_ITEM_ID}..."
  curl -fsSL -H "Authorization: Bearer ${ACCESS_TOKEN}" "$STATUS_URL" | python3 -m json.tool
  exit 0
fi

# 1. Resolve / bump manifest version
if [[ -n "$TARGET_VERSION" ]]; then
  CLEAN_VERSION="${TARGET_VERSION#chromeos-}"
  CLEAN_VERSION="${CLEAN_VERSION#v}"
  CLEAN_VERSION="${CLEAN_VERSION#V}"
  if [[ ! "$CLEAN_VERSION" =~ ^[0-9]+(\.[0-9]+){0,3}$ ]]; then
    echo "error: invalid Chrome extension version '$CLEAN_VERSION' (must be 1-4 dot-separated integers)." >&2
    exit 1
  fi
  python3 - "$MANIFEST_PATH" "$CLEAN_VERSION" <<'PY'
import json, pathlib, sys
manifest_path = pathlib.Path(sys.argv[1])
version = sys.argv[2]
data = json.loads(manifest_path.read_text(encoding="utf-8"))
data["version"] = version
manifest_path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY
  echo "==> Updated chromeos/extension/manifest.json version -> $CLEAN_VERSION"
fi

VERSION="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["version"])' "$MANIFEST_PATH")"
RELEASE_TAG="chromeos-v${VERSION}"
OUT_DIR="$REPO_ROOT/build"
CANONICAL_ZIP="$OUT_DIR/OKeyTre-ChromeOS.zip"
VERSIONED_ZIP="$OUT_DIR/OKeyTre-v${VERSION}-chromeos.zip"

# 2. Build & test (unless --publish-only)
if [[ "$PUBLISH_ONLY" -eq 0 ]]; then
  echo "==> Building WebAssembly engine & TypeScript ChromeOS extension (v${VERSION})..."
  bazel build -c opt //:OKeyTreChromeOS //chromeos:okeytre_engine_wasm

  if [[ "$RUN_TESTS" -eq 1 ]]; then
    echo "==> Running ChromeOS Wasm IME controller TypeScript tests..."
    bazel test -c opt //chromeos:ime-controller_test
  fi

  BAZEL_ZIP="$REPO_ROOT/bazel-bin/chromeos/OKeyTre-ChromeOS.zip"
  UNPACKED_DIR="$OUT_DIR/chromeos-extension"
  rm -rf "$UNPACKED_DIR"
  mkdir -p "$UNPACKED_DIR"
  unzip -q "$BAZEL_ZIP" -d "$UNPACKED_DIR"
  cp -f "$BAZEL_ZIP" "$CANONICAL_ZIP"
  cp -f "$BAZEL_ZIP" "$VERSIONED_ZIP"
  chmod -R u+w "$UNPACKED_DIR" "$CANONICAL_ZIP" "$VERSIONED_ZIP"
else
  if [[ ! -f "$CANONICAL_ZIP" ]]; then
    echo "error: $CANONICAL_ZIP not found; run without --publish-only first." >&2
    exit 1
  fi
  cp -f "$CANONICAL_ZIP" "$VERSIONED_ZIP"
fi

# Validate required archive entries and chrome.i18n catalogs before uploading
python3 - "$VERSIONED_ZIP" "$VERSION" <<'PY'
import json, re, sys, zipfile
zip_path, expected_version = sys.argv[1], sys.argv[2]
required = {
    "manifest.json",
    "_locales/en/messages.json",
    "_locales/vi/messages.json",
    "okeytre_engine.wasm",
    "background.js",
    "i18n.js",
    "ime-controller.js",
    "options.js",
    "wasm-engine.js",
    "options.html",
    "options.css",
    "icons/icon-16.png",
    "icons/icon-32.png",
    "icons/icon-48.png",
    "icons/icon-128.png",
}
with zipfile.ZipFile(zip_path, "r") as zf:
    names = set(zf.namelist())
    missing = sorted(required - names)
    if missing:
        sys.stderr.write(f"error: extension zip is missing required files: {missing}\n")
        sys.exit(1)
    manifest_raw = zf.read("manifest.json").decode("utf-8")
    manifest = json.loads(manifest_raw)
    if manifest.get("version") != expected_version:
        sys.stderr.write(
            f"error: zip manifest version ({manifest.get('version')}) != expected ({expected_version})\n"
        )
        sys.exit(1)
    if not manifest.get("default_locale"):
        sys.stderr.write("error: manifest.json must declare default_locale when _locales/ is present\n")
        sys.exit(1)
    en_msgs = json.loads(zf.read("_locales/en/messages.json").decode("utf-8"))
    vi_msgs = json.loads(zf.read("_locales/vi/messages.json").decode("utf-8"))
    if set(en_msgs.keys()) != set(vi_msgs.keys()):
        sys.stderr.write("error: _locales/en and _locales/vi message keys do not match\n")
        sys.exit(1)
    for token in re.findall(r"__MSG_([A-Za-z0-9_@]+)__", manifest_raw):
        if not token.startswith("@@") and token not in en_msgs:
            sys.stderr.write(f"error: manifest token __MSG_{token}__ missing in messages.json\n")
            sys.exit(1)
    for loc, cat in (("en", en_msgs), ("vi", vi_msgs)):
        if len(cat["extName"]["message"]) > 75:
            sys.stderr.write(f"error: _locales/{loc} extName exceeds 75 chars\n")
            sys.exit(1)
        if len(cat["extDescription"]["message"]) > 132:
            sys.stderr.write(f"error: _locales/{loc} extDescription exceeds 132 chars\n")
            sys.exit(1)
PY

ZIP_SHA256="$(shasum -a 256 "$VERSIONED_ZIP" | awk '{print $1}')"
echo "==> Packaged ChromeOS extension v${VERSION}:"
echo "    Zip:     $VERSIONED_ZIP"
echo "    SHA-256: $ZIP_SHA256"

# 3. Upload & optionally publish to Chrome Web Store (API v2)
if [[ "$DO_UPLOAD_CWS" -eq 1 ]]; then
  require_cws_credentials
  ACCESS_TOKEN="$(fetch_cws_access_token)"

  UPLOAD_URL="${CWS_API_BASE}/upload/v2/publishers/${CWS_PUBLISHER_ID}/items/${CWS_ITEM_ID}:upload"
  STATUS_URL="${CWS_API_BASE}/v2/publishers/${CWS_PUBLISHER_ID}/items/${CWS_ITEM_ID}:fetchStatus"
  CANCEL_URL="${CWS_API_BASE}/v2/publishers/${CWS_PUBLISHER_ID}/items/${CWS_ITEM_ID}:cancelSubmission"
  PUBLISH_URL="${CWS_API_BASE}/v2/publishers/${CWS_PUBLISHER_ID}/items/${CWS_ITEM_ID}:publish"

  PRE_STATUS="$(curl -fsSL -H "Authorization: Bearer ${ACCESS_TOKEN}" "$STATUS_URL")"
  PENDING_STATE="$(python3 -c '
import json, sys
data = json.loads(sys.stdin.read())
sub = data.get("submittedItemRevisionStatus") or {}
print(sub.get("state", ""))
' <<<"$PRE_STATUS")"
  if [[ "$PENDING_STATE" == "PENDING_REVIEW" ]]; then
    echo "==> Cancelling existing PENDING_REVIEW submission before uploading v${VERSION}..."
    CANCEL_RESP="$(curl -sS -X POST "$CANCEL_URL" \
      -H "Authorization: Bearer ${ACCESS_TOKEN}" \
      -H "Content-Type: application/json" \
      -d '{}')"
    python3 -c '
import json, sys
raw = sys.stdin.read().strip()
if raw:
    data = json.loads(raw)
    if "error" in data:
        sys.stderr.write(f"Chrome Web Store cancelSubmission error:\n{json.dumps(data, indent=2)}\n")
        sys.exit(1)
' <<<"$CANCEL_RESP"
    echo "✅ Cancelled previous pending submission."
  fi

  echo "==> Uploading $(basename "$VERSIONED_ZIP") to Chrome Web Store (item ${CWS_ITEM_ID})..."
  UPLOAD_RESP="$(curl -sS -X POST "$UPLOAD_URL" \
    -H "Authorization: Bearer ${ACCESS_TOKEN}" \
    -H "Content-Type: application/zip" \
    --data-binary @"$VERSIONED_ZIP")"

  UPLOAD_STATE="$(python3 -c '
import json, sys
raw = sys.stdin.read()
try:
    data = json.loads(raw)
except Exception:
    sys.stderr.write(f"Unexpected upload response:\n{raw}\n")
    sys.exit(1)
if "error" in data:
    sys.stderr.write(f"Chrome Web Store upload error:\n{json.dumps(data, indent=2)}\n")
    sys.exit(1)
print(data.get("uploadState", ""))
' <<<"$UPLOAD_RESP")"

  while [[ "$UPLOAD_STATE" == "IN_PROGRESS" ]]; do
    echo "    Upload processing (IN_PROGRESS), polling :fetchStatus in 3s..."
    sleep 3
    STATUS_RESP="$(curl -fsSL -H "Authorization: Bearer ${ACCESS_TOKEN}" "$STATUS_URL")"
    UPLOAD_STATE="$(python3 -c 'import json, sys; print(json.loads(sys.stdin.read()).get("lastAsyncUploadState", ""))' <<<"$STATUS_RESP")"
  done

  if [[ "$UPLOAD_STATE" != "SUCCEEDED" ]]; then
    echo "error: Chrome Web Store upload finished with state '${UPLOAD_STATE}':" >&2
    echo "$UPLOAD_RESP" >&2
    exit 1
  fi
  echo "✅ Uploaded v${VERSION} to Chrome Web Store (uploadState=SUCCEEDED)."

  if [[ "$DO_PUBLISH_CWS" -eq 1 ]]; then
    PUBLISH_TYPE=$([[ "$STAGED_PUBLISH" -eq 1 ]] && echo "STAGED_PUBLISH" || echo "DEFAULT_PUBLISH")
    echo "==> Submitting v${VERSION} for Chrome Web Store review (${PUBLISH_TYPE})..."
    PUBLISH_RESP="$(curl -sS -X POST "$PUBLISH_URL" \
      -H "Authorization: Bearer ${ACCESS_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "{\"publishType\":\"${PUBLISH_TYPE}\"}")"

    python3 -c '
import json, sys
raw = sys.stdin.read()
data = json.loads(raw)
if "error" in data:
    sys.stderr.write(f"Chrome Web Store publish error:\n{json.dumps(data, indent=2)}\n")
    sys.exit(1)
state = data.get("state", "SUBMITTED")
print(f"    State: {state}")
' <<<"$PUBLISH_RESP"
    echo "✅ Submitted v${VERSION} to Chrome Web Store!"
  fi
fi

# 4. Optionally publish GitHub Release (`chromeos-v<version>`)
if [[ "$DO_PUBLISH_GITHUB" -eq 1 ]]; then
  if ! command -v gh >/dev/null 2>&1; then
    echo "error: --publish-github requires GitHub CLI ('brew install gh && gh auth login')." >&2
    exit 1
  fi
  HEAD_SHA="$(git rev-parse HEAD)"
  if ! git branch -r --contains "$HEAD_SHA" | grep -q "origin/"; then
    echo "error: current commit ($HEAD_SHA) has not been pushed to 'origin' yet. Run 'git push' first." >&2
    exit 1
  fi

  RELEASE_TITLE="ÔKêyTre v${VERSION} (ChromeOS)"
  RELEASE_NOTES="### Installation (ChromeOS / Chromebook)

1. Install from the **[Chrome Web Store](https://chromewebstore.google.com/detail/%C3%B4k%C3%AAytre-vietnamese-ime/hjibfdblmdhlajdbbkppfpmmakonligp)** (recommended), or download \`$(basename "$VERSIONED_ZIP")\`, extract it, open \`chrome://extensions\`, enable **Developer mode**, and click **Load unpacked**.
2. Open **ChromeOS Settings → Device → Keyboard and inputs → Input methods → Add input methods**, search for **OKeyTre**, and switch with **Ctrl + Space**.

**SHA-256 (\`$(basename "$VERSIONED_ZIP")\`):** \`${ZIP_SHA256}\`"

  echo "==> Publishing ${RELEASE_TAG} to GitHub Releases (${GITHUB_REPO})..."
  if gh release view "$RELEASE_TAG" --repo "$GITHUB_REPO" >/dev/null 2>&1; then
    gh release upload "$RELEASE_TAG" "$VERSIONED_ZIP" --repo "$GITHUB_REPO" --clobber
    gh release edit "$RELEASE_TAG" --repo "$GITHUB_REPO" --title "$RELEASE_TITLE" --notes "$RELEASE_NOTES"
  else
    GH_FLAGS=(--repo "$GITHUB_REPO" --target "$HEAD_SHA" --title "$RELEASE_TITLE" --notes "$RELEASE_NOTES")
    if [[ "$PRERELEASE" -eq 1 ]]; then
      GH_FLAGS+=(--prerelease)
    fi
    gh release create "$RELEASE_TAG" "$VERSIONED_ZIP" "${GH_FLAGS[@]}"
  fi
  echo "✅ Published GitHub Release: https://github.com/${GITHUB_REPO}/releases/tag/${RELEASE_TAG}"
fi

if [[ "$REVEAL_IN_FINDER" -eq 1 ]]; then
  open -R "$VERSIONED_ZIP"
fi

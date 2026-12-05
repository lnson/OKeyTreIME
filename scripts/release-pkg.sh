#!/bin/zsh
# Copyright (C) 2026 lnson
# SPDX-License-Identifier: GPL-3.0-only
#
# Builds, signs, optionally notarizes + staples, and packages ÔKêyTre as a
# Universal macOS Input Method installer (`build/OKeyTre-v<version>.pkg`),
# installing `OKeyTre.app` into `/Library/Input Methods/OKeyTre.app`.
#
# Usage:
#   ./scripts/release-pkg.sh [version] [options]
#
# Examples:
#   ./scripts/release-pkg.sh                  # Auto-detect Developer ID + notarize (or unsigned pkg if --adhoc)
#   ./scripts/release-pkg.sh 0.4 --open       # Bump version to 0.4, build + sign + notarize PKG, reveal in Finder
#   ./scripts/release-pkg.sh 0.4 --publish    # Also create & upload GitHub Release

set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

SCRIPT_DIR="${0:A:h}"
REPO_ROOT="${SCRIPT_DIR:h}"
cd "$REPO_ROOT"

PLIST_PATH="$REPO_ROOT/BazelInfo.plist"
PBXPROJ_PATH="$REPO_ROOT/OKeyTre.xcodeproj/project.pbxproj"
PLIST_BUDDY="/usr/libexec/PlistBuddy"
GITHUB_REPO="lnson/OKeyTreIME"
DEFAULT_NOTARY_PROFILE="okeytre-notary"
BUNDLE_ID="com.okeytre.inputmethod.OKeyTre"
INSTALLER_PKG_ID="com.okeytre.inputmethod.OKeyTre.pkg"

usage() {
  cat <<'EOF'
Usage: ./scripts/release-pkg.sh [version] [options]

Arguments:
  version                      Optional target version (e.g. 0.4.0, v0.4.0, macos-v0.4.0). If provided,
                               updates BazelInfo.plist, OKeyTre.xcodeproj, UpdateManager.swift, and docs/index.html.

Options:
  --adhoc                      Force ad-hoc app signing and unsigned .pkg installer
  --skip-notarize              Sign with Developer ID (if available) without Apple notarization
  --notary-profile <name>      Keychain profile name for `xcrun notarytool` (default: okeytre-notary)
  --sign-identity <id>         Explicit app codesign identity (default: auto-detect Developer ID Application)
  --installer-identity <id>    Explicit pkg signing identity (default: auto-detect Developer ID Installer)
  --arm64-only                 Build for Apple Silicon (arm64) only instead of Universal (arm64 + x86_64)
  --skip-tests                 Skip running C++, imec, and Swift unit tests before building
  --open                       Reveal the generated .pkg in Finder when finished
  --publish                    Publish tag + .pkg to GitHub Releases (uses `gh` CLI or GITHUB_TOKEN)
  --publish-only               Publish existing build/OKeyTre-v<version>.pkg without rebuilding/notarizing
  --prerelease                 Mark the GitHub Release as a pre-release (used with --publish)
  -h, --help                   Show this help message
EOF
}

TARGET_VERSION=""
CPUS="arm64,x86_64"
FORCE_ADHOC=0
SKIP_NOTARIZE=0
NOTARY_PROFILE="$DEFAULT_NOTARY_PROFILE"
SIGN_IDENTITY=""
INSTALLER_IDENTITY=""
RUN_TESTS=1
REVEAL_IN_FINDER=0
PUBLISH_RELEASE=0
PUBLISH_ONLY=0
PRERELEASE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --adhoc)
      FORCE_ADHOC=1
      shift
      ;;
    --skip-notarize)
      SKIP_NOTARIZE=1
      shift
      ;;
    --notary-profile)
      NOTARY_PROFILE="${2:?missing value for --notary-profile}"
      shift 2
      ;;
    --sign-identity)
      SIGN_IDENTITY="${2:?missing value for --sign-identity}"
      shift 2
      ;;
    --installer-identity)
      INSTALLER_IDENTITY="${2:?missing value for --installer-identity}"
      shift 2
      ;;
    --arm64-only)
      CPUS="arm64"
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
    --publish)
      PUBLISH_RELEASE=1
      shift
      ;;
    --publish-only)
      PUBLISH_RELEASE=1
      PUBLISH_ONLY=1
      shift
      ;;
    --prerelease)
      PRERELEASE=1
      shift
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
      if [[ -n "$TARGET_VERSION" ]]; then
        echo "error: unexpected extra argument '$1'" >&2
        usage >&2
        exit 1
      fi
      TARGET_VERSION="${1#macos-}"
      TARGET_VERSION="${TARGET_VERSION#MacOS-}"
      TARGET_VERSION="${TARGET_VERSION#MACOS-}"
      TARGET_VERSION="${TARGET_VERSION#v}"
      TARGET_VERSION="${TARGET_VERSION#V}"
      shift
      ;;
  esac
done

# Auto-detect Developer ID Application & Developer ID Installer certificates unless --adhoc was requested.
if [[ "$FORCE_ADHOC" -eq 0 ]]; then
  if [[ -z "$SIGN_IDENTITY" ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
      | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' \
      | head -n 1)"
  fi
  if [[ -z "$INSTALLER_IDENTITY" ]]; then
    INSTALLER_IDENTITY="$(security find-identity -v 2>/dev/null \
      | sed -n 's/.*"\(Developer ID Installer:[^"]*\)".*/\1/p' \
      | head -n 1)"
  fi
fi

USE_DEVELOPER_ID=0
if [[ "$FORCE_ADHOC" -eq 0 && -n "$SIGN_IDENTITY" ]]; then
  USE_DEVELOPER_ID=1
fi

USE_INSTALLER_ID=0
if [[ "$FORCE_ADHOC" -eq 0 && -n "$INSTALLER_IDENTITY" ]]; then
  USE_INSTALLER_ID=1
fi

CURRENT_VERSION="$("$PLIST_BUDDY" -c "Print :CFBundleShortVersionString" "$PLIST_PATH")"
CURRENT_BUILD="$("$PLIST_BUDDY" -c "Print :CFBundleVersion" "$PLIST_PATH")"

if [[ -n "$TARGET_VERSION" ]]; then
  if [[ ! "$TARGET_VERSION" =~ ^[0-9]+(\.[0-9]+)*(-[0-9A-Za-z.-]+)?$ ]]; then
    echo "error: invalid version '$TARGET_VERSION' (expected e.g. 0.4 or 0.4.1)" >&2
    exit 1
  fi

  if [[ "$TARGET_VERSION" != "$CURRENT_VERSION" ]]; then
    NEXT_BUILD=$(( CURRENT_BUILD + 1 ))
    echo "==> Updating version: $CURRENT_VERSION ($CURRENT_BUILD) -> $TARGET_VERSION ($NEXT_BUILD)"
    "$PLIST_BUDDY" -c "Set :CFBundleShortVersionString $TARGET_VERSION" "$PLIST_PATH"
    "$PLIST_BUDDY" -c "Set :CFBundleVersion $NEXT_BUILD" "$PLIST_PATH"

    if [[ -f "$PBXPROJ_PATH" ]]; then
      sed -i '' -E "s/MARKETING_VERSION = [^;]+;/MARKETING_VERSION = ${TARGET_VERSION};/g" "$PBXPROJ_PATH"
      sed -i '' -E "s/CURRENT_PROJECT_VERSION = [0-9]+;/CURRENT_PROJECT_VERSION = ${NEXT_BUILD};/g" "$PBXPROJ_PATH"
    fi
    if [[ -f "$REPO_ROOT/OKeyTre/UpdateManager.swift" ]]; then
      sed -i '' -E "s/return \"[0-9]+(\.[0-9]+)*(-[0-9A-Za-z.-]+)?\"/return \"${TARGET_VERSION}\"/g" "$REPO_ROOT/OKeyTre/UpdateManager.swift"
      sed -i '' -E "s/\?\? AppVersion\(\"[0-9]+(\.[0-9]+)*(-[0-9A-Za-z.-]+)?\"\)!/?? AppVersion(\"${TARGET_VERSION}\")!/g" "$REPO_ROOT/OKeyTre/UpdateManager.swift"
    fi
    if [[ -f "$REPO_ROOT/docs/index.html" ]]; then
      sed -i '' -E "s/\"softwareVersion\": \"[^\"]+\"/\"softwareVersion\": \"${TARGET_VERSION}\"/g" "$REPO_ROOT/docs/index.html"
    fi
    VERSION="$TARGET_VERSION"
  else
    VERSION="$CURRENT_VERSION"
  fi
else
  VERSION="$CURRENT_VERSION"
fi

ASSET_TAG="v${VERSION}"
RELEASE_TAG="macos-v${VERSION}"
WORK_DIR="$REPO_ROOT/build/pkg-staging"
PAYLOAD_ROOT="$WORK_DIR/payload"
SCRIPTS_STAGE="$WORK_DIR/scripts"
COMPONENT_PLIST="$WORK_DIR/Component.plist"
DISTRIBUTION_XML="$WORK_DIR/Distribution.xml"
COMPONENT_PKG="$WORK_DIR/OKeyTre-component.pkg"
UNSIGNED_PKG="$WORK_DIR/OKeyTre-unsigned.pkg"
PKG_PATH="$REPO_ROOT/build/OKeyTre-${ASSET_TAG}.pkg"
APP_BUNDLE="$PAYLOAD_ROOT/Library/Input Methods/OKeyTre.app"
APP_BIN="$APP_BUNDLE/Contents/MacOS/OKeyTre"
APP_PLIST="$APP_BUNDLE/Contents/Info.plist"

NOTARIZED=0
if [[ "$PUBLISH_ONLY" -eq 1 ]]; then
  if [[ ! -f "$PKG_PATH" ]]; then
    echo "error: expected existing installer package at '${PKG_PATH#$REPO_ROOT/}', but it was not found." >&2
    exit 1
  fi
  echo "==> Reusing existing installer package: ${PKG_PATH#$REPO_ROOT/}"
  if xcrun stapler validate "$PKG_PATH" >/dev/null 2>&1; then
    NOTARIZED=1
  fi
else
  echo "==> Preparing ÔKêyTre ${ASSET_TAG} [GitHub tag: ${RELEASE_TAG}] (architectures: ${CPUS})"

  if [[ "$RUN_TESTS" -eq 1 ]]; then
    echo "==> Running C++, imec, and Swift unit tests..."
    bazel test //OKeyTre/ime/core/... //imec/... //:OKeyTreTestsSuite
  fi

  echo "==> Building optimized stripped release bundle..."
  bazel build --config=release --macos_cpus="$CPUS" //:OKeyTreApp

  echo "==> Staging payload at /Library/Input Methods/OKeyTre.app..."
  rm -rf "$WORK_DIR"
  mkdir -p "$PAYLOAD_ROOT/Library/Input Methods" "$SCRIPTS_STAGE"
  ditto -x -k "$REPO_ROOT/bazel-bin/OKeyTreApp.zip" "$PAYLOAD_ROOT/Library/Input Methods/"

  # Normalize Bazel's 1980-01-01 zip timestamps and permissions before signing.
  find "$APP_BUNDLE" -exec touch {} +
  chmod -R u+rwX,go+rX,go-w "$APP_BUNDLE"

  if [[ "$USE_DEVELOPER_ID" -eq 1 ]]; then
    echo "==> Signing OKeyTre.app with Hardened Runtime (${SIGN_IDENTITY})..."
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  else
    echo "==> Applying clean ad-hoc code signature..."
    codesign --force --deep --sign - "$APP_BUNDLE"
  fi
  codesign --verify --deep --strict "$APP_BUNDLE"

  echo "==> Running binary & bundle checks..."
  BUILT_VERSION="$("$PLIST_BUDDY" -c "Print :CFBundleShortVersionString" "$APP_PLIST")"
  BUILT_BUNDLE_ID="$("$PLIST_BUDDY" -c "Print :CFBundleIdentifier" "$APP_PLIST")"
  if [[ "$BUILT_VERSION" != "$VERSION" ]]; then
    echo "error: built Info.plist version '$BUILT_VERSION' does not match expected '$VERSION'" >&2
    exit 1
  fi
  if [[ "$BUILT_BUNDLE_ID" != "$BUNDLE_ID" ]]; then
    echo "error: built CFBundleIdentifier '$BUILT_BUNDLE_ID' does not match expected '$BUNDLE_ID'" >&2
    exit 1
  fi

  CODESIGN_INFO="$(codesign -dvvv "$APP_BUNDLE" 2>&1)"
  if [[ "$USE_DEVELOPER_ID" -eq 0 ]]; then
    if ! grep -q "^Signature=adhoc$" <<<"$CODESIGN_INFO"; then
      echo "error: expected ad-hoc signature, got:" >&2
      echo "$CODESIGN_INFO" >&2
      exit 1
    fi
  fi

  if strings "$APP_BIN" | grep -q "/Users/"; then
    echo "error: local '/Users/...' path found in stripped binary '$APP_BIN'!" >&2
    exit 1
  fi

  ARCHS="$(lipo -archs "$APP_BIN")"
  echo "    Verified architectures : $ARCHS"
  echo "    Verified bundle ID     : $BUILT_BUNDLE_ID"
  echo "    Verified bundle version: $BUILT_VERSION"
  if [[ "$USE_DEVELOPER_ID" -eq 1 ]]; then
    echo "    Verified app signature : $SIGN_IDENTITY"
  else
    echo "    Verified app signature : adhoc"
  fi

  echo "==> Generating installer preinstall / postinstall scripts..."
  cat <<'PREINSTALL_EOF' > "$SCRIPTS_STAGE/preinstall"
#!/bin/sh
set -e

CONSOLE_USER="$(/usr/bin/stat -f '%Su' /dev/console 2>/dev/null || true)"
CONSOLE_UID="$(/usr/bin/stat -f '%u' /dev/console 2>/dev/null || true)"

# Switch active input source away from ÔKêyTre BEFORE stopping IMKServer so open AppKit apps
# (such as Xcode) cleanly run deactivateServer: instead of holding a dead IMKInputSession Mach port.
# Guard with `grep -aq -- "--prepare-for-upgrade"` so upgrading from v0.4.1 or earlier (whose
# installed binary does not recognize the flag and would enter `NSApplication.run()`) never blocks,
# and bound execution with a 2-second watchdog.
OLD_BIN="/Library/Input Methods/OKeyTre.app/Contents/MacOS/OKeyTre"
if [ -x "$OLD_BIN" ] && /usr/bin/grep -aq -- "--prepare-for-upgrade" "$OLD_BIN" 2>/dev/null && \
   [ -n "$CONSOLE_USER" ] && [ "$CONSOLE_USER" != "root" ] && [ "$CONSOLE_USER" != "loginwindow" ] && \
   [ -n "$CONSOLE_UID" ]; then
  /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -u "$CONSOLE_USER" "$OLD_BIN" --prepare-for-upgrade >/dev/null 2>&1 &
  PREP_PID=$!
  ( /bin/sleep 2; /bin/kill -KILL "$PREP_PID" 2>/dev/null || true ) &
  WATCHDOG_PID=$!
  wait "$PREP_PID" 2>/dev/null || true
  /bin/kill -KILL "$WATCHDOG_PID" 2>/dev/null || true
fi

# Stop any running standalone or IME instances cleanly before replacing the bundle.
/usr/bin/killall -TERM OKeyTre OKeyTreIME 2>/dev/null || true
/bin/sleep 0.2
/usr/bin/killall -KILL OKeyTre OKeyTreIME 2>/dev/null || true

# Remove legacy standalone /Applications/OKeyTre.app if upgrading from v0.3.x or earlier.
if [ -d "/Applications/OKeyTre.app" ]; then
  /bin/rm -rf "/Applications/OKeyTre.app"
fi

# Remove any stale user-level Input Methods copies so /Library/Input Methods/OKeyTre.app is canonical.
if [ -n "$CONSOLE_USER" ] && [ "$CONSOLE_USER" != "root" ] && [ "$CONSOLE_USER" != "loginwindow" ]; then
  USER_HOME="$(/usr/bin/dscl . -read "/Users/$CONSOLE_USER" NFSHomeDirectory 2>/dev/null | /usr/bin/awk '{print $2}' || true)"
  if [ -n "$USER_HOME" ] && [ -d "$USER_HOME/Library/Input Methods" ]; then
    /bin/rm -rf "$USER_HOME/Library/Input Methods/OKeyTre.app" "$USER_HOME/Library/Input Methods/OKeyTreIME.app" 2>/dev/null || true
  fi
fi

exit 0
PREINSTALL_EOF

  cat <<'POSTINSTALL_EOF' > "$SCRIPTS_STAGE/postinstall"
#!/bin/sh
set -e

APP_PATH="/Library/Input Methods/OKeyTre.app"
APP_BIN="$APP_PATH/Contents/MacOS/OKeyTre"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

/usr/bin/xattr -cr "$APP_PATH" 2>/dev/null || true
/usr/sbin/chown -R root:wheel "$APP_PATH"
/bin/chmod -R u+rwX,go+rX,go-w "$APP_PATH"

# Advance whole-second mtime on /Library/Input Methods so CarbonCore's directory cache refreshes.
/bin/sleep 1
/usr/bin/touch "/Library/Input Methods" "$APP_PATH"

if [ -x "$LSREGISTER" ]; then
  "$LSREGISTER" -f -R -trusted "$APP_PATH" >/dev/null 2>&1 || true
fi

# Launch a short-lived LaunchServices helper instance as the logged-in Aqua user to register,
# prompt/enable (via macOS's native 1-click "Allow" sheet on first install), ensure the
# background IMKServer is running, and auto-select `ÔKT` without double-killing TextInputMenuAgent.
CONSOLE_USER="$(/usr/bin/stat -f '%Su' /dev/console 2>/dev/null || true)"
CONSOLE_UID="$(/usr/bin/stat -f '%u' /dev/console 2>/dev/null || true)"
if [ -n "$CONSOLE_USER" ] && [ "$CONSOLE_USER" != "root" ] && [ "$CONSOLE_USER" != "loginwindow" ] && [ -n "$CONSOLE_UID" ]; then
  if [ -x "$LSREGISTER" ]; then
    /bin/launchctl asuser "$CONSOLE_UID" "$LSREGISTER" -f -R -trusted "$APP_PATH" >/dev/null 2>&1 || true
  fi
  /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/open -n -a "$APP_PATH" --args --register-input-source --select-input-source --postinstall-delay >/dev/null 2>&1 || true
fi

exit 0
POSTINSTALL_EOF

  chmod 755 "$SCRIPTS_STAGE/preinstall" "$SCRIPTS_STAGE/postinstall"

  # Prevent macOS Installer from relocating OKeyTre.app to an older copy elsewhere on disk.
  cat <<'COMPONENT_EOF' > "$COMPONENT_PLIST"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
	<dict>
		<key>BundleHasStrictIdentifier</key>
		<true/>
		<key>BundleIsRelocatable</key>
		<false/>
		<key>BundleIsVersionChecked</key>
		<false/>
		<key>BundleOverwriteAction</key>
		<string>upgrade</string>
		<key>RootRelativeBundlePath</key>
		<string>Library/Input Methods/OKeyTre.app</string>
	</dict>
</array>
</plist>
COMPONENT_EOF

  echo "==> Building component package..."
  pkgbuild \
    --root "$PAYLOAD_ROOT" \
    --component-plist "$COMPONENT_PLIST" \
    --scripts "$SCRIPTS_STAGE" \
    --identifier "$INSTALLER_PKG_ID" \
    --version "$VERSION" \
    --install-location "/" \
    "$COMPONENT_PKG" >/dev/null

  HOST_ARCHS="x86_64,arm64"
  if [[ "$CPUS" == "arm64" ]]; then
    HOST_ARCHS="arm64"
  fi

  cat <<DIST_EOF > "$DISTRIBUTION_XML"
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>ÔKêyTre ${ASSET_TAG}</title>
    <options customize="never" require-scripts="true" hostArchitectures="${HOST_ARCHS}"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <volume-check>
        <allowed-os-versions>
            <os-version min="14.0"/>
        </allowed-os-versions>
    </volume-check>
    <choices-outline>
        <line choice="default">
            <line choice="${INSTALLER_PKG_ID}"/>
        </line>
    </choices-outline>
    <choice id="default"/>
    <choice id="${INSTALLER_PKG_ID}" visible="false">
        <pkg-ref id="${INSTALLER_PKG_ID}"/>
    </choice>
    <pkg-ref id="${INSTALLER_PKG_ID}" version="${VERSION}" onConclusion="none">OKeyTre-component.pkg</pkg-ref>
</installer-gui-script>
DIST_EOF

  mkdir -p "$REPO_ROOT/build"
  rm -f "$PKG_PATH" "$UNSIGNED_PKG"

  echo "==> Packaging product installer: ${PKG_PATH#$REPO_ROOT/}"
  if [[ "$USE_INSTALLER_ID" -eq 1 ]]; then
    productbuild \
      --distribution "$DISTRIBUTION_XML" \
      --package-path "$WORK_DIR" \
      --sign "$INSTALLER_IDENTITY" \
      --timestamp \
      "$PKG_PATH" >/dev/null
    pkgutil --check-signature "$PKG_PATH" >/dev/null
  else
    productbuild \
      --distribution "$DISTRIBUTION_XML" \
      --package-path "$WORK_DIR" \
      "$PKG_PATH" >/dev/null
  fi

  rm -rf "$WORK_DIR"

  if [[ "$USE_DEVELOPER_ID" -eq 1 && "$USE_INSTALLER_ID" -eq 1 && "$SKIP_NOTARIZE" -eq 0 ]]; then
    echo "==> Submitting $(basename "$PKG_PATH") to Apple Notary Service (profile: ${NOTARY_PROFILE})..."
    echo "    (If this fails with missing profile, run once:"
    echo "     xcrun notarytool store-credentials \"${NOTARY_PROFILE}\" --apple-id YOUR_EMAIL --team-id YOUR_TEAM_ID --password APP_SPECIFIC_PASSWORD)"
    xcrun notarytool submit "$PKG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait

    echo "==> Stapling notarization ticket to $(basename "$PKG_PATH")..."
    xcrun stapler staple "$PKG_PATH"
    xcrun stapler validate "$PKG_PATH"
    spctl -a -vvv -t install "$PKG_PATH"
    NOTARIZED=1
  fi
fi

PKG_SIZE="$(du -h "$PKG_PATH" | awk '{print $1}')"
PKG_SHA256="$(shasum -a 256 "$PKG_PATH" | awk '{print $1}')"

if [[ "$NOTARIZED" -eq 1 ]]; then
  RELEASE_NOTES=$(cat <<EOF
### Installation (macOS 14.0+, Apple Silicon & Intel)
1. Download and open \`$(basename "$PKG_PATH")\` — the installer automatically installs, enables, and activates **ÔKêyTre (\`ÔKT\`)** in your macOS menu bar.
2. *(Optional)* Turn on **Deep Integration** in **ÔKT → Settings…** (or from the \`ÔKT\` menu) for full Vietnamese typing support in the **Terminal** app.
EOF
)
else
  RELEASE_NOTES=$(cat <<EOF
### Installation (macOS 14.0+, Apple Silicon & Intel)
1. Download \`$(basename "$PKG_PATH")\` and open it via **System Settings → Privacy & Security → Open Anyway** (or run \`sudo installer -pkg ~/Downloads/$(basename "$PKG_PATH") -target /\`) — the installer automatically installs, enables, and activates **ÔKêyTre (\`ÔKT\`)** in your macOS menu bar.
2. *(Optional)* Turn on **Deep Integration** in **ÔKT → Settings…** (or from the \`ÔKT\` menu) for full Vietnamese typing support in the **Terminal** app.
EOF
)
fi

echo ""
echo "✅ Built release PKG successfully!"
echo "   File     : ${PKG_PATH#$REPO_ROOT/} (${PKG_SIZE})"
echo "   Tag      : ${RELEASE_TAG}"
echo "   App Sign : $([[ "$USE_DEVELOPER_ID" -eq 1 ]] && echo "$SIGN_IDENTITY" || echo "adhoc")"
echo "   Pkg Sign : $([[ "$USE_INSTALLER_ID" -eq 1 ]] && echo "$INSTALLER_IDENTITY" || echo "unsigned")"
echo "   Notarized: $([[ "$NOTARIZED" -eq 1 ]] && echo "yes (stapled)" || echo "no")"
echo "   SHA-256  : ${PKG_SHA256}"

if [[ "$PUBLISH_RELEASE" -eq 1 ]]; then
  echo ""
  if [[ -n "$(git status --porcelain)" ]]; then
    echo "error: working tree has uncommitted changes (e.g. version bump in BazelInfo.plist)." >&2
    echo "       Commit and 'git push' first, then re-run with '--skip-tests --publish' (or re-run full script)." >&2
    exit 1
  fi

  HEAD_SHA="$(git rev-parse HEAD)"
  if ! git branch -r --contains "$HEAD_SHA" | grep -q "origin/"; then
    echo "error: current commit ($HEAD_SHA) has not been pushed to 'origin' yet." >&2
    echo "       Run 'git push' first so the release tag points to your pushed commit." >&2
    exit 1
  fi

  MAC_HEADING="### Installation (macOS 14.0+, Apple Silicon & Intel)"
  RELEASE_TITLE="ÔKêyTre ${ASSET_TAG} (macOS)"

  merge_release_notes() {
    python3 -c '
import re, sys
existing, heading, section = sys.argv[1], sys.argv[2], sys.argv[3].strip()
existing = existing.replace("\r\n", "\n").strip()
if not existing:
    print(section)
    sys.exit(0)
pattern = re.compile(r"(?ms)^" + re.escape(heading) + r"\b.*?(?=^###\s|\Z)")
if pattern.search(existing):
    merged = pattern.sub(lambda _: section, existing, count=1).strip()
else:
    merged = (existing + "\n\n" + section).strip()
print(merged)
' "$1" "$MAC_HEADING" "$RELEASE_NOTES"
  }

  echo "==> Publishing ${RELEASE_TAG} (${HEAD_SHA:0:7}) to GitHub (${GITHUB_REPO})..."
  if command -v gh >/dev/null 2>&1; then
    if EXISTING_BODY="$(gh release view "$RELEASE_TAG" --repo "$GITHUB_REPO" --json body --jq '.body' 2>/dev/null)"; then
      echo "    Release ${RELEASE_TAG} already exists - uploading/updating PKG and merging macOS notes..."
      gh release upload "$RELEASE_TAG" "$PKG_PATH" --repo "$GITHUB_REPO" --clobber
      MERGED_NOTES="$(merge_release_notes "$EXISTING_BODY")"
      gh release edit "$RELEASE_TAG" --repo "$GITHUB_REPO" --title "$RELEASE_TITLE" --notes "$MERGED_NOTES"
      echo "✅ Published to GitHub Releases: https://github.com/${GITHUB_REPO}/releases/tag/${RELEASE_TAG}"
    else
      GH_FLAGS=(--repo "$GITHUB_REPO" --target "$HEAD_SHA" --title "$RELEASE_TITLE" --notes "$RELEASE_NOTES")
      if [[ "$PRERELEASE" -eq 1 ]]; then
        GH_FLAGS+=(--prerelease)
      else
        GH_FLAGS+=(--latest)
      fi
      gh release create "$RELEASE_TAG" "$PKG_PATH" "${GH_FLAGS[@]}"
    fi
  elif [[ -n "${GITHUB_TOKEN:-}" ]]; then
    PKG_NAME="$(basename "$PKG_PATH")"
    if RESPONSE="$(curl -fsSL \
      -H "Accept: application/vnd.github+json" \
      -H "Authorization: Bearer ${GITHUB_TOKEN}" \
      -H "X-GitHub-Api-Version: 2022-11-28" \
      "https://api.github.com/repos/${GITHUB_REPO}/releases/tags/${RELEASE_TAG}" 2>/dev/null)"; then
      echo "    Release ${RELEASE_TAG} already exists - replacing PKG and merging macOS notes..."
      RELEASE_ID="$(python3 -c 'import json, sys; print(json.loads(sys.stdin.read())["id"])' <<<"$RESPONSE")"
      EXISTING_BODY="$(python3 -c 'import json, sys; print(json.loads(sys.stdin.read()).get("body") or "")' <<<"$RESPONSE")"
      EXISTING_ASSET_ID="$(python3 -c '
import json, sys
name = sys.argv[1]
for asset in json.loads(sys.stdin.read()).get("assets", []):
    if asset.get("name") == name:
        print(asset["id"])
        break
' "$PKG_NAME" <<<"$RESPONSE")"
      if [[ -n "$EXISTING_ASSET_ID" ]]; then
        curl -fsSL -X DELETE \
          -H "Accept: application/vnd.github+json" \
          -H "Authorization: Bearer ${GITHUB_TOKEN}" \
          -H "X-GitHub-Api-Version: 2022-11-28" \
          "https://api.github.com/repos/${GITHUB_REPO}/releases/assets/${EXISTING_ASSET_ID}" >/dev/null
      fi
      MERGED_NOTES="$(merge_release_notes "$EXISTING_BODY")"
      PATCH_PAYLOAD="$(python3 -c 'import json, sys; print(json.dumps({"name": sys.argv[1], "body": sys.argv[2]}))' "$RELEASE_TITLE" "$MERGED_NOTES")"
      curl -fsSL -X PATCH \
        -H "Accept: application/vnd.github+json" \
        -H "Authorization: Bearer ${GITHUB_TOKEN}" \
        -H "X-GitHub-Api-Version: 2022-11-28" \
        "https://api.github.com/repos/${GITHUB_REPO}/releases/${RELEASE_ID}" \
        -d "$PATCH_PAYLOAD" >/dev/null
    else
      IS_PRERELEASE=$([[ "$PRERELEASE" -eq 1 ]] && echo "true" || echo "false")
      CREATE_PAYLOAD="$(python3 -c '
import json, sys
tag, sha, title, notes, pre = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5] == "true"
print(json.dumps({
    "tag_name": tag,
    "target_commitish": sha,
    "name": title,
    "body": notes,
    "draft": False,
    "prerelease": pre,
}))
' "$RELEASE_TAG" "$HEAD_SHA" "$RELEASE_TITLE" "$RELEASE_NOTES" "$IS_PRERELEASE")"

      RESPONSE="$(curl -fsSL -X POST \
        -H "Accept: application/vnd.github+json" \
        -H "Authorization: Bearer ${GITHUB_TOKEN}" \
        -H "X-GitHub-Api-Version: 2022-11-28" \
        "https://api.github.com/repos/${GITHUB_REPO}/releases" \
        -d "$CREATE_PAYLOAD")"
    fi

    UPLOAD_URL="$(python3 -c 'import json, sys; print(json.loads(sys.stdin.read())["upload_url"].split("{")[0])' <<<"$RESPONSE")"
    HTML_URL="$(python3 -c 'import json, sys; print(json.loads(sys.stdin.read())["html_url"])' <<<"$RESPONSE")"

    curl -fsSL -X POST \
      -H "Accept: application/vnd.github+json" \
      -H "Authorization: Bearer ${GITHUB_TOKEN}" \
      -H "X-GitHub-Api-Version: 2022-11-28" \
      -H "Content-Type: application/octet-stream" \
      --data-binary @"$PKG_PATH" \
      "${UPLOAD_URL}?name=${PKG_NAME}" >/dev/null

    echo "✅ Published release: ${HTML_URL}"
  else
    echo "error: --publish requires either GitHub CLI ('brew install gh && gh auth login') or GITHUB_TOKEN env var." >&2
    exit 1
  fi
fi

if [[ "$REVEAL_IN_FINDER" -eq 1 ]]; then
  open -R "$PKG_PATH"
fi

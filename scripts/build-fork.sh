#!/usr/bin/env bash
# Builds and installs the personal fork as /Applications/Muesli.app, with the name and
# icon of the official app but its own identity, data and permissions.
# See FORK.md.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/localvqe_runtime.sh"

# A stable identity keeps the macOS permissions across rebuilds.
SIGN_IDENTITY="${MUESLI_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)}"
[[ -n "$SIGN_IDENTITY" ]] || { echo "No Apple Development certificate in the keychain." >&2; exit 1; }

# MUESLI_INSTALL_DIR builds a copy elsewhere, so the installed app can keep running.
if [[ -z "${MUESLI_INSTALL_DIR:-}" ]] && pgrep -xq 'Muesli|MuesliFork'; then
  echo "Quit muesli first (menu bar icon > Quit)." >&2
  exit 1
fi

# The official app has the same name. Move it away yourself before the first install.
TARGET_APP="${MUESLI_INSTALL_DIR:-/Applications}/Muesli.app"
if [[ -d "$TARGET_APP" && "$(defaults read "$TARGET_APP/Contents/Info" CFBundleIdentifier)" != com.muesli.fork ]]; then
  echo "$TARGET_APP is not this fork. Remove it first." >&2
  exit 1
fi

# The echo-cancellation runtime is not in git. Reuse the one an installed app ships.
LOCALVQE_LIB_DIR="${MUESLI_LOCALVQE_LIB_DIR:-$ROOT/native/MuesliNative/LocalVQE/lib}"
if ! muesli_localvqe_runtime_is_complete "$LOCALVQE_LIB_DIR" 2>/dev/null; then
  for app in /Applications/Muesli.app /Applications/MuesliFork.app; do
    if muesli_localvqe_runtime_is_complete "$app/Contents/MacOS" 2>/dev/null; then
      mkdir -p "$LOCALVQE_LIB_DIR"
      muesli_collect_localvqe_runtime "$app/Contents/MacOS" | while IFS= read -r library; do
        cp -R "$library" "$LOCALVQE_LIB_DIR/"
      done
      break
    fi
  done
fi
if ! muesli_localvqe_runtime_is_complete "$LOCALVQE_LIB_DIR"; then
  "$ROOT/scripts/build_localvqe.sh"
fi

# An empty Sparkle feed switches the updater off, so no official release can replace
# this build. Without a telemetry ID nothing is reported.
env \
  MUESLI_APP_NAME=Muesli \
  MUESLI_BUILD_BADGE="" \
  MUESLI_DISPLAY_NAME=muesli \
  MUESLI_EXECUTABLE_NAME=Muesli \
  MUESLI_BUNDLE_ID=com.muesli.fork \
  MUESLI_SUPPORT_DIR_NAME=MuesliFork \
  MUESLI_SPARKLE_FEED_URL="" \
  MUESLI_ENTITLEMENTS="$ROOT/scripts/MuesliLocalOnly.entitlements" \
  MUESLI_SIGN_IDENTITY="$SIGN_IDENTITY" \
  MUESLI_CODESIGN_TIMESTAMP=none \
  MUESLI_LOCALVQE_LIB_DIR="$LOCALVQE_LIB_DIR" \
  MUESLI_USE_XCODE_BUILD="${MUESLI_USE_XCODE_BUILD:-1}" \
  MUESLI_TRUST_PACKAGE_PLUGINS=1 \
  MUESLI_INCLUDE_AUTOTYPE="${MUESLI_INCLUDE_AUTOTYPE:-0}" \
  "$ROOT/scripts/build_native_app.sh" release

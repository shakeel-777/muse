#!/usr/bin/env bash
set -euo pipefail

# Installs Muse locally for the current Linux user (no sudo required).
# Works from either an extracted GitHub Release tarball or a built source tree.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_ID="io.github.shakeel777.muse"
INSTALL_ROOT="${XDG_DATA_HOME:-$HOME/.local/share}/muse/app"
BIN_DIR="$HOME/.local/bin"
ICON_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor/512x512/apps"
DESKTOP_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"

if [[ -x "$SCRIPT_DIR/muse" && -d "$SCRIPT_DIR/lib" && -d "$SCRIPT_DIR/data" ]]; then
  BUNDLE_DIR="$SCRIPT_DIR"
elif [[ -x "$SCRIPT_DIR/../build/linux/x64/release/bundle/muse" ]]; then
  BUNDLE_DIR="$(cd "$SCRIPT_DIR/../build/linux/x64/release/bundle" && pwd)"
elif [[ -x "./muse" && -d "./lib" && -d "./data" ]]; then
  BUNDLE_DIR="$(pwd)"
else
  echo "Error: Muse Linux release bundle not found." >&2
  echo "Download a release tarball or build from source first:" >&2
  echo "  flutter build linux --release" >&2
  exit 1
fi

# Guard against running install-linux.sh from inside $INSTALL_ROOT itself
RESOLVED_BUNDLE="$(realpath "$BUNDLE_DIR")"
RESOLVED_INSTALL="$(realpath -m "$INSTALL_ROOT")"
if [[ "$RESOLVED_BUNDLE" == "$RESOLVED_INSTALL" ]]; then
  echo "Error: Run install-linux.sh from the extracted archive or source repo, not $INSTALL_ROOT." >&2
  exit 1
fi

# One-time migration from legacy com.example.muse data directory if present.
LEGACY_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/com.example.muse"
NEW_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/$APP_ID"
if [[ -d "$LEGACY_DATA" && ! -f "$NEW_DATA/shared_preferences.json" ]]; then
  echo "Migrating existing Muse library cache to $NEW_DATA..."
  mkdir -p "$NEW_DATA"
  cp -an "$LEGACY_DATA/." "$NEW_DATA/"
fi

echo "Installing Muse bundle to $INSTALL_ROOT..."
rm -rf "$INSTALL_ROOT"
mkdir -p "$INSTALL_ROOT" "$BIN_DIR" "$ICON_DIR" "$DESKTOP_DIR"
cp -a "$BUNDLE_DIR/." "$INSTALL_ROOT/"
chmod +x "$INSTALL_ROOT/muse"

cat > "$BIN_DIR/muse" <<EOF
#!/usr/bin/env bash
set -euo pipefail
cd "$INSTALL_ROOT"
exec ./muse "\$@"
EOF
chmod +x "$BIN_DIR/muse"

# Install FreeDesktop-compliant PNG icon (prefers bundled PNG, else converts icon.jpg)
ICON_PNG_SRC="$BUNDLE_DIR/icon.png"
REPO_PNG_SRC="$SCRIPT_DIR/../fastlane/metadata/android/en-US/images/icon.png"
ICON_JPG_SRC="$INSTALL_ROOT/data/flutter_assets/assets/icon.jpg"
if [[ -f "$ICON_PNG_SRC" ]]; then
  cp "$ICON_PNG_SRC" "$ICON_DIR/$APP_ID.png"
elif [[ -f "$REPO_PNG_SRC" ]]; then
  cp "$REPO_PNG_SRC" "$ICON_DIR/$APP_ID.png"
elif [[ -f "$ICON_JPG_SRC" ]]; then
  if command -v magick >/dev/null 2>&1; then
    magick "$ICON_JPG_SRC" -resize 512x512 "$ICON_DIR/$APP_ID.png"
  elif command -v convert >/dev/null 2>&1; then
    convert "$ICON_JPG_SRC" -resize 512x512 "$ICON_DIR/$APP_ID.png"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import sys; from PIL import Image; Image.open(sys.argv[1]).resize((512,512)).save(sys.argv[2])' "$ICON_JPG_SRC" "$ICON_DIR/$APP_ID.png" 2>/dev/null || true
  fi
fi

DESKTOP_TEMPLATE="$BUNDLE_DIR/$APP_ID.desktop"
REPO_DESKTOP="$SCRIPT_DIR/../packaging/linux/$APP_ID.desktop"
ESCAPED_EXEC="$(printf '%s\n' "$BIN_DIR/muse" | sed 's/[|&\\]/\\&/g')"
if [[ -f "$DESKTOP_TEMPLATE" ]]; then
  sed "s|^Exec=.*|Exec=$ESCAPED_EXEC|" "$DESKTOP_TEMPLATE" > "$DESKTOP_DIR/$APP_ID.desktop"
elif [[ -f "$REPO_DESKTOP" ]]; then
  sed "s|^Exec=.*|Exec=$ESCAPED_EXEC|" "$REPO_DESKTOP" > "$DESKTOP_DIR/$APP_ID.desktop"
else
  cat > "$DESKTOP_DIR/$APP_ID.desktop" <<EOF
[Desktop Entry]
Name=Muse
GenericName=Music Studio
Comment=Offline-first music studio with synced lyrics, Wi-Fi Jam, and LAN sync
Exec=$BIN_DIR/muse
Icon=$APP_ID
Terminal=false
Type=Application
Categories=AudioVideo;Audio;Player;Music;
Keywords=music;audio;player;offline;lyrics;playlist;
StartupWMClass=$APP_ID
StartupNotify=true
EOF
fi

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$DESKTOP_DIR" >/dev/null 2>&1 || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -f -t "${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor" >/dev/null 2>&1 || true
fi

echo ""
echo "Muse installed successfully!"
echo "  Launch from your app menu or run: muse"
if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
  echo "  Note: add $BIN_DIR to your PATH (e.g. export PATH=\"\$HOME/.local/bin:\$PATH\")."
fi

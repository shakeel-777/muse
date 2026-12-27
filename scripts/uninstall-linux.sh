#!/usr/bin/env bash
set -euo pipefail

APP_ID="io.github.shakeel777.muse"
INSTALL_ROOT="${XDG_DATA_HOME:-$HOME/.local/share}/muse"
BIN_PATH="$HOME/.local/bin/muse"
ICON_BASE="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor"
DESKTOP_PATH="${XDG_DATA_HOME:-$HOME/.local/share}/applications/$APP_ID.desktop"

rm -rf "$INSTALL_ROOT"
rm -f "$BIN_PATH" "$DESKTOP_PATH" \
  "$ICON_BASE/512x512/apps/$APP_ID.png" \
  "$ICON_BASE/512x512/apps/$APP_ID.jpg" \
  "$ICON_BASE/256x256/apps/$APP_ID.png" \
  "$ICON_BASE/256x256/apps/$APP_ID.jpg"

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "${XDG_DATA_HOME:-$HOME/.local/share}/applications" >/dev/null 2>&1 || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -f -t "$ICON_BASE" >/dev/null 2>&1 || true
fi

echo "Muse removed. Your Music folder and saved playlists were preserved."

#!/bin/sh
# Installs the icon for the current user, following the freedesktop icon theme layout, so
# that launchers, task switchers and docks can show it (use "Icon=tkrellm" in a .desktop
# file). Also installs tkrellm.desktop after pointing its Exec line at tkrellm.tcl.
#   icons/install.sh [path/to/tkrellm.tcl]
set -e
here=$(cd "$(dirname "$0")" && pwd)
script=${1:-$(cd "$here/.." && pwd)/tkrellm.tcl}
base=${XDG_DATA_HOME:-$HOME/.local/share}
for s in 16 22 24 32 48 64 96 128 192 256 512; do
    install -Dm644 "$here/png/tkrellm-$s.png" "$base/icons/hicolor/${s}x${s}/apps/tkrellm.png"
done
install -Dm644 "$here/tkrellm.svg" "$base/icons/hicolor/scalable/apps/tkrellm.svg"
mkdir -p "$base/applications"
sed "s|^Exec=.*|Exec=wish $script|" "$here/tkrellm.desktop" > "$base/applications/tkrellm.desktop"
command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -q -t "$base/icons/hicolor" 2>/dev/null || true
echo "installed under $base (icons/hicolor/*/apps/tkrellm.*, applications/tkrellm.desktop)"
echo "Exec line: wish $script"

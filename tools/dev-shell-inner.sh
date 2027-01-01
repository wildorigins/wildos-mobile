#!/usr/bin/env bash
# Runs inside the dev container (tools/dev-shell.sh starts it).
set -euo pipefail

SRC=/src/packages/wild-shell
BUILD=/src/build/dev-shell
export XDG_RUNTIME_DIR=/tmp/xdg
mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"

# 1. Build wild-shell (incremental: the build folder is kept between runs).
cmake -S "$SRC" -B "$BUILD" -DCMAKE_BUILD_TYPE=Debug >/dev/null
cmake --build "$BUILD" -j"$(nproc)" 2>&1 | grep -E "error|warning: unused|Linking" || true
[ -x "$BUILD/wild-shell" ] || { echo "build failed" >&2; exit 1; }

# 2. A WildShell module on disk that is the repo's qml/ folder, so edits are
#    picked up without rebuilding.
import=/tmp/devimport
mkdir -p "$import/WildShell"
ln -sfn "$SRC/qml" "$import/WildShell/qml"
{
    echo "module WildShell"
    for f in "$SRC"/qml/*.qml; do
        name="$(basename "$f" .qml)"
        case "$name" in
            Theme|Glyphs|Clock) echo "singleton $name 1.0 qml/$name.qml" ;;
            *) echo "$name 1.0 qml/$name.qml" ;;
        esac
    done
} > "$import/WildShell/qmldir"

# 3. Fonts and wallpaper, as the branding package installs them.
mkdir -p ~/.local/share/fonts /usr/share/backgrounds/wildos
cp "/src/packages/wildos-mobile-branding/fonts/AlbertSans[wght].ttf" ~/.local/share/fonts/
inter_zip="$(ls /src/build/cache/inter-*.zip 2>/dev/null | head -n1 || true)"
if [ -n "$inter_zip" ]; then
    python3 - "$inter_zip" <<'PY'
import sys, zipfile, os
z = zipfile.ZipFile(sys.argv[1])
for n in z.namelist():
    if n.startswith("extras/ttf/Inter-") and n.split("/")[-1] in (
            "Inter-Light.ttf", "Inter-Regular.ttf", "Inter-Medium.ttf", "Inter-SemiBold.ttf"):
        open(os.path.expanduser("~/.local/share/fonts/") + n.split("/")[-1], "wb").write(z.read(n))
PY
fi
fc-cache -f >/dev/null
cp /src/packages/wildos-mobile-branding/wallpapers/ember.jpg /usr/share/backgrounds/wildos/

# Stand-ins for the phone's apps. The container has none installed, and the
# home grid only shows apps that are, so without these home is empty. They
# draw with the real icons; tapping one opens nothing.
while read -r id name; do
    printf '[Desktop Entry]\nType=Application\nName=%s\nExec=true\n' "$name" \
        > "/usr/share/applications/$id.desktop"
done <<'APPS'
org.gnome.Calls Phone
sm.puri.Chatty Messages
org.gnome.Snapshot Camera
org.gnome.Loupe Photos
firefox-esr Browser
org.gnome.Geary Mail
org.gnome.Lollypop Music
org.gnome.Maps Maps
org.gnome.Calendar Calendar
org.gnome.Contacts Contacts
org.gnome.Software Store
org.gnome.Settings Settings
org.gnome.Calculator Calculator
org.gnome.clocks Clock
org.gnome.Nautilus Files
org.gnome.TextEditor Notes
org.gnome.SoundRecorder Voice
APPS

# 4. Phoc as a window on the desktop, the size of the phone's screen.
width="${DEV_SIZE%x*}"
height="${DEV_SIZE#*x}"
cat > /tmp/phoc.ini <<EOF
[output:WL-1]
mode = ${width}x${height}
scale = ${DEV_SCALE}
EOF

export WAYLAND_DISPLAY="$HOST_WAYLAND"
export WLR_BACKENDS=wayland
export WLR_RENDERER=pixman
export WILD_SHELL_DEV_IMPORT="$import"
export WILD_SHELL_DEV_PIN=123456
export QT_QUICK_BACKEND=software

echo "==> wild-shell running in a ${width} x ${height} window; edit packages/wild-shell/qml and it reloads"
# wild-shell exits with 42 when a QML file changes; start it again.
cat > /tmp/run-shell.sh <<EOF
#!/bin/sh
unset WAYLAND_DISPLAY
export QT_QPA_PLATFORM=wayland
while :; do
    $BUILD/wild-shell
    [ \$? -eq 42 ] || break
done
EOF
chmod +x /tmp/run-shell.sh
exec dbus-run-session -- phoc -C /tmp/phoc.ini -E /tmp/run-shell.sh

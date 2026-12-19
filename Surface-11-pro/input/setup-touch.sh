#!/usr/bin/env bash
# Run as the desktop user, with sudo only for package installation.
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[[ $EUID -ne 0 ]] || { echo 'Run as the desktop user.' >&2; exit 1; }
case ${1:-install} in
  install)
    plugin_action=install ;;
  --configure-only) plugin_action=local ;; # Prepare configuration when package installation is unavailable.
  status) systemctl --user --no-pager status surface11-touch.service; exit ;;
  *) echo 'Usage: setup-touch.sh [install|status|--configure-only]' >&2; exit 2 ;;
esac
if ! dms qs --version >/dev/null 2>&1; then
    echo 'Install Dux Shell 2.2 with its Qt runtime before setting up Surface touch.' >&2
    exit 1
fi
config_home=${XDG_CONFIG_HOME:-$HOME/.config}
config="$config_home/hypr/hyprland.lua"
[[ -f $config ]] || { echo "Missing $config" >&2; exit 1; }
if [[ $plugin_action == install ]]; then
    sudo pacman -S --needed python base-devel ydotool
    sudo modprobe uinput
fi
if [[ ! -f $config_home/dms/plugins/virtualKeyboard/plugin.json ]]; then
    dms plugins install virtualKeyboard
fi
systemctl --user enable ydotool.service
if [[ -w /dev/uinput ]]; then
    systemctl --user start ydotool.service
else
    echo 'Virtual Keyboard needs write access to /dev/uinput. Check your seat permissions, then start ydotool.service.' >&2
fi
install -Dm644 "$SCRIPT_DIR/surface11-touch.py" "$HOME/.local/lib/surface11/touch.py"
install -Dm644 "$SCRIPT_DIR/touch-effects.py" "$HOME/.local/lib/surface11/touch-effects.py"
install -Dm644 "$SCRIPT_DIR/touch-effects.qml" "$HOME/.local/lib/surface11/touch-effects.qml"
bash "$SCRIPT_DIR/update-hyprland-plugins.sh" "$plugin_action" touch-observer "$HOME/.local/lib/surface11/touch-observer.so"
install -Dm644 "$SCRIPT_DIR/touch.lua" "$config_home/hypr/surface11-touch.lua"
for file in plugin.json pin.py screenshot.py HomeButton.qml TabletHome.qml TabletHomeSettings.qml \
    TabletOverview.qml TabletMinimizeEffect.qml tablet-minimize.vert.qsb TabletMotion.qml \
    TabletLauncher.qml TabletBackdrop.qml TabletLock.qml TabletLockCover.qml TabletPowerMenu.qml WindowThumbnail.qml \
    TabletGlyph.qml TabletIconButton.qml TabletWidget.qml TabletAppTile.qml TabletAppGrid.qml TabletTileDragArea.qml; do
    install -Dm644 "$SCRIPT_DIR/tabletHome/$file" "$config_home/dms/plugins/tabletHome/$file"
done
for widget in Weather Wallpaper Media; do
    plugin="tabletDesktop$widget"
    for file in plugin.json "$widget.qml"; do
        install -Dm644 "$SCRIPT_DIR/$plugin/$file" "$config_home/dms/plugins/$plugin/$file"
    done
done
python3 - "$config" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text()
line = 'require("surface11-touch")'
if line not in s and 'require(surfaceTouchPath)' not in s:
    p.with_name(p.name + '.before-surface11-touch').write_text(s)
    p.write_text(s + '\n-- Surface touchscreen and tablet posture\n' + line + '\n')
PY
mkdir -p "$config_home/systemd/user"
cat > "$config_home/systemd/user/surface11-touch.service" <<'UNIT'
[Unit]
Description=Surface tablet posture and touch feedback
PartOf=hyprland-session.target
StartLimitIntervalSec=0

[Service]
ExecStart=/usr/bin/python3 "%h/.local/lib/surface11/touch.py"
Restart=on-failure
RestartSec=5
TimeoutStopSec=10
Environment=GTK_THEME=Adwaita:dark

[Install]
WantedBy=hyprland-session.target
UNIT
# Remove only the files installed by the retired Surface keyboard.
rm -f -- "$HOME/.local/lib/surface11/keyboard/Keyboard.qml" \
    "$HOME/.local/lib/surface11/keyboard/keyboard" \
    "${XDG_DATA_HOME:-$HOME/.local/share}/applications/surface11-keyboard.desktop"
systemctl --user daemon-reload
systemctl --user enable surface11-touch.service
if [[ -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]]; then
    systemctl --user import-environment HYPRLAND_INSTANCE_SIGNATURE WAYLAND_DISPLAY XDG_RUNTIME_DIR
    systemctl --user restart surface11-touch.service
    hyprctl reload
    dms ipc call plugin-scan rescan virtualKeyboard >/dev/null 2>&1 || true
    dms ipc call plugins enable virtualKeyboard >/dev/null 2>&1 || true
    dms ipc call plugin-scan rescan tabletHome >/dev/null 2>&1 || true
    # Keep wallpaper palette generation, but avoid rewriting a watched Hyprland module.
    if command -v dms >/dev/null; then
        result=$(dms ipc call settings set matugenTemplateHyprland false 2>/dev/null) || result=
        if [[ $result != SETTINGS_SET_SUCCESS ]]; then
            echo 'To avoid wallpaper config reloads, disable the Hyprland template in Dux Settings > Color & Themes.'
        fi
    fi
fi
echo 'Virtual Keyboard: use the tablet navigation keyboard button or Super+Ctrl+K.'
echo 'If needed, enable Virtual Keyboard in Dux Settings > Plugins.'
echo 'Dux lock screen: tap the keyboard button beside the password field.'
echo 'Tablet Home: enable Tablet Apps in Dux Settings > Plugins. Arrange it in the Dux desktop widget editor.'

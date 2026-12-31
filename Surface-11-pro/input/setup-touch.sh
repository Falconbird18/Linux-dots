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
    sudo pacman -S --needed python base-devel wayland libxkbcommon
fi
bash "$SCRIPT_DIR/keyboard/build.sh" "$HOME/.local/lib/surface11/keyboard/wayland-keyboard"
install -Dm644 "$SCRIPT_DIR/surface11-touch.py" "$HOME/.local/lib/surface11/touch.py"
install -Dm644 "$SCRIPT_DIR/touch-effects.py" "$HOME/.local/lib/surface11/touch-effects.py"
install -Dm644 "$SCRIPT_DIR/touch-effects.qml" "$HOME/.local/lib/surface11/touch-effects.qml"
bash "$SCRIPT_DIR/update-hyprland-plugins.sh" "$plugin_action" touch-observer "$HOME/.local/lib/surface11/touch-observer.so"
install -Dm644 "$SCRIPT_DIR/touch.lua" "$config_home/hypr/surface11-touch.lua"
dms_restart=false
if ! cmp -s "$SCRIPT_DIR/tabletHome/TabletKeyboard.qml" "$config_home/dms/plugins/tabletHome/TabletKeyboard.qml"; then
    dms_restart=true
fi
for file in plugin.json pin.py screenshot.py HomeButton.qml TabletHome.qml TabletHomeSettings.qml \
    TabletOverview.qml TabletMinimizeEffect.qml tablet-minimize.vert.qsb TabletMotion.qml \
    TabletBackdrop.qml TabletLock.qml TabletLockCover.qml TabletPowerMenu.qml WindowThumbnail.qml \
    TabletKeyboard.qml TabletGlyph.qml TabletIconButton.qml TabletWidget.qml TabletAppTile.qml TabletAppGrid.qml TabletTileDragArea.qml; do
    install -Dm644 "$SCRIPT_DIR/tabletHome/$file" "$config_home/dms/plugins/tabletHome/$file"
done
retired_launcher="$config_home/dms/plugins/tabletHome/TabletLauncher.qml"
if [[ -f $retired_launcher ]]; then
    retired_dir=${XDG_STATE_HOME:-$HOME/.local/state}/surface11
    install -d -m700 "$retired_dir"
    retired_backup=$(mktemp "$retired_dir/TabletLauncher.qml.XXXXXX")
    mv -T -- "$retired_launcher" "$retired_backup"
fi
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
if line not in s and 'require(surfaceTouchPath)' not in s and 'requireOptionalSurfaceModule("surface11-touch")' not in s:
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
    if [[ -f $config_home/dms/plugins/virtualKeyboard/plugin.json ]]; then
        dms ipc call plugins disable virtualKeyboard ||
            echo 'Disable the old Virtual Keyboard plugin in Dux Settings > Plugins.'
    fi
    # Keep wallpaper palette generation, but avoid rewriting a watched Hyprland module.
    if command -v dms >/dev/null; then
        result=$(dms ipc call settings set matugenTemplateHyprland false 2>/dev/null) || result=
        if [[ $result != SETTINGS_SET_SUCCESS ]]; then
            echo 'To avoid wallpaper config reloads, disable the Hyprland template in Dux Settings > Color & Themes.'
        fi
    fi
    # A running QML engine can keep a stale directory or component cache.
    if $dms_restart; then
        dms restart
    else
        dms ipc call plugin-scan rescan tabletHome >/dev/null 2>&1 || true
        dms ipc call plugins reload tabletHome
    fi
fi
echo 'The on-screen keyboard opens in supported text fields when no physical keyboard is usable.'
echo 'Dux lock screen: tap the keyboard button beside the password field.'
echo 'Tablet Home: enable Tablet Apps in Dux Settings > Plugins. Arrange it in the Dux desktop widget editor.'

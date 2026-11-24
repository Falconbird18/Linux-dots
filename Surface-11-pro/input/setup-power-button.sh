#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
service=surface11-power-button.service

command -v hyprctl >/dev/null || { echo 'Install Hyprland first.' >&2; exit 1; }
command -v python3 >/dev/null || sudo pacman -S --needed python
command -v grim >/dev/null && command -v xdg-user-dir >/dev/null && command -v notify-send >/dev/null ||
  sudo pacman -S --needed grim xdg-user-dirs libnotify

# Grant the logged-in seat access only to the Surface power-key input node.
sudo install -d -m755 /etc/udev/rules.d /etc/systemd/logind.conf.d
sudo tee /etc/udev/rules.d/71-surface11-power-button.rules >/dev/null <<'RULE'
SUBSYSTEM=="input", KERNEL=="event*", DEVPATH=="*/MSHW0040:*/gpio-keys.2.auto/input/input*/event*", ATTRS{capabilities/key}=="10000000000000 0", TAG+="uaccess", SYMLINK+="input/surface11-power-button"
RULE
sudo udevadm control --reload-rules
sudo udevadm trigger --settle --action=change --subsystem-match=input --parent-match=/sys/bus/platform/devices/gpio-keys.2.auto
[[ -c /dev/input/surface11-power-button ]] || { echo 'Surface power-button input device was not found.' >&2; exit 1; }

install -Dm644 "$SCRIPT_DIR/surface11-power-button.py" "$HOME/.local/lib/surface11/power-button.py"
mkdir -p "$unit_dir"
cat > "$unit_dir/$service" <<'UNIT'
[Unit]
Description=Surface Pro 11 display power button
PartOf=hyprland-session.target
StartLimitIntervalSec=0

[Service]
ExecStart=/usr/bin/systemd-inhibit --what=handle-power-key --mode=block --who=surface11-power-button --why="Handle Surface power-button taps and holds" /usr/bin/python3 "%h/.local/lib/surface11/power-button.py"
Restart=on-failure
RestartSec=3

[Install]
WantedBy=hyprland-session.target
UNIT
systemctl --user daemon-reload
systemctl --user enable "$service"
if [[ -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]]; then
  systemctl --user import-environment HYPRLAND_INSTANCE_SIGNATURE
fi

sudo tee /etc/systemd/logind.conf.d/90-surface11-power-button.conf >/dev/null <<'CONF'
[Login]
HandlePowerKey=ignore
HandlePowerKeyLongPress=ignore
CONF
sudo systemctl reload systemd-logind.service

if [[ -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]] || systemctl --user is-active --quiet hyprland-session.target; then
  systemctl --user restart "$service"
else
  echo 'Display toggling starts at the next Hyprland login.'
fi
echo 'Power button configured: tap to toggle the display, hold to open the power menu.'

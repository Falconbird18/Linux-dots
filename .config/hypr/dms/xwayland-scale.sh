#!/usr/bin/env bash
set -euo pipefail

[[ -n ${DISPLAY:-} && -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]] || exit 0
runtime="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE"
config="$runtime/xsettingsd.conf"
unit="hyprland-xsettingsd-$HYPRLAND_INSTANCE_SIGNATURE.service"

# Serialize startup and layout events. X11 has one set of DPI settings per screen.
exec 9>"$runtime/xsettingsd.lock"
flock 9
read -r dpi xsettings_dpi gtk_scale < <(
    hyprctl -j monitors | python3 -c '
import json
import sys

monitors = json.load(sys.stdin)
scale = max((monitor["scale"] for monitor in monitors), default=1)
dpi = 96 * scale
print(format(dpi, "g"), round(dpi * 1024), max(1, int(scale + 0.5)))
'
)

# GTK 3 supports integer widget scaling on X11. Its unscaled font DPI is
# multiplied by the widget scale, so account for that in fractional layouts.
gtk_dpi=$(( (xsettings_dpi + gtk_scale / 2) / gtk_scale ))
settings=$(printf 'Xft/DPI %s\nGdk/WindowScalingFactor %s\nGdk/UnscaledDPI %s' \
    "$xsettings_dpi" "$gtk_scale" "$gtk_dpi")

printf 'Xft.dpi: %s\n' "$dpi" | timeout 5s xrdb -merge -nocpp
changed=false
if [[ ! -f $config || $(<"$config") != "$settings" ]]; then
    printf '%s\n' "$settings" > "$config"
    changed=true
fi

if systemctl --user is-active --quiet "$unit"; then
    if "$changed"; then
        systemctl --user kill --kill-whom=main --signal=HUP "$unit"
    fi
else
    environment=(--setenv="DISPLAY=$DISPLAY")
    if [[ -n ${XAUTHORITY:-} ]]; then
        environment+=(--setenv="XAUTHORITY=$XAUTHORITY")
    fi
    systemd-run --user --collect --unit="$unit" --property=PartOf=hyprland-session.target \
        "${environment[@]}" /usr/bin/xsettingsd -c "$config"
fi

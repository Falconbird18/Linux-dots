-- Let X11 clients render at native resolution and scale their own UI.
hl.config({ xwayland = { force_zero_scaling = true } })

local function syncScale()
    hl.exec_cmd('bash "${XDG_CONFIG_HOME:-$HOME/.config}/hypr/dms/xwayland-scale.sh"')
end

hl.on("hyprland.start", syncScale)
hl.on("config.reloaded", syncScale)
hl.on("monitor.layout_changed", syncScale)

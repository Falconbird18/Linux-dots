hl.layer_rule({ match = { namespace = "^surface11-rotation$" }, no_anim = true })

hl.on("hyprland.start", function()
    hl.exec_cmd("sh -c 'systemctl --user import-environment HYPRLAND_INSTANCE_SIGNATURE XDG_RUNTIME_DIR WAYLAND_DISPLAY && systemctl --user restart surface11-autorotate.service'")
end)

hl.on("config.reloaded", function()
    hl.exec_cmd("systemctl --user try-restart surface11-autorotate.service")
end)

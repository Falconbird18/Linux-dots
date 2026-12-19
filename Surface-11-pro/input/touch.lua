-- Surface touch configuration. Auto-rotation owns the input transforms.
hl.config({
    input = {
        touchdevice = { enabled = true, output = "eDP-1" },
        tablet = { output = "eDP-1", relative_input = false },
    },
    -- Keep native taps; edge gestures intercept touch streams on this build.
    gestures = { workspace_swipe_touch = false },
    cursor = { hide_on_touch = false },
})
-- Reuse the old Surface shortcut for the Dux Virtual Keyboard plugin.
hl.unbind("SUPER + CTRL + K")
hl.bind("SUPER + CTRL + K", hl.dsp.exec_cmd("dms ipc call virtualKeyboard toggle"), { description = "Virtual Keyboard: Toggle" })
-- The screenshot waits for this surface to unmap. Avoid a retained fade-out frame.
hl.layer_rule({ match = { namespace = "^surface11-tablet-power-menu$" }, no_anim = true })
-- Tablet Home animates the Exposé overlay and navigation handle itself.
hl.layer_rule({ match = { namespace = "^surface11-tablet-(panel|navigation|app-drag|minimize|restore)$" }, no_anim = true })
-- Compose the live bar below the blur and the task previews above it.
hl.layer_rule({ match = { namespace = "^surface11-tablet-panel$" }, order = -2 })
hl.layer_rule({
    match = { namespace = "^surface11-tablet-overview-backdrop$" },
    no_anim = true,
    blur = true,
    ignore_alpha = 0,
    xray = false,
    order = -1,
})
hl.window_rule({ match = { tag = "surface11-preview-handoff" }, no_anim = true })
local observer = os.getenv("HOME") .. "/.local/lib/surface11/touch-observer.so"
local file = io.open(observer, "r")
if file then
    file:close()
    hl.plugin.load(observer)
end
hl.on("hyprland.start", function()
    hl.exec_cmd("sh -c 'systemctl --user import-environment HYPRLAND_INSTANCE_SIGNATURE WAYLAND_DISPLAY XDG_RUNTIME_DIR && systemctl --user restart surface11-touch.service'")
end)

hl.on("config.reloaded", function()
    hl.exec_cmd([[sh -c 'touch "$XDG_RUNTIME_DIR/surface11-cursor-$HYPRLAND_INSTANCE_SIGNATURE"']])
end)

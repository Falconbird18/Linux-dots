hl.window_rule({
    name = "phone-mirror",
    match = { initial_title = "^Phone Mirror$" },
    float = true,
    pin = true,
    move = { "monitor_w-window_w-28", "(monitor_h-window_h)/2" },
    rounding = 24,
    border_size = 2,
    animation = "slide right",
})

hl.window_rule({
    name = "phone-controls",
    match = { initial_title = "^Phone$", class = "^(dev\\.duxlabs\\.shell|com\\.danklinux\\.dms)$" },
    float = true,
    center = true,
    rounding = 24,
})

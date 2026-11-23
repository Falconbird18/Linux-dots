"""Toggle the built-in Hyprland display on a short Surface power-key press."""

import select
import struct
import subprocess
import time

DEVICE = "/dev/input/surface11-power-button"
# Native struct input_event on the supported x86_64 Surface.
EVENT = struct.Struct("@llHHi")
EV_SYN, EV_KEY = 0, 1
SYN_DROPPED, KEY_POWER = 3, 116
# Match systemd-logind's long-press threshold.
LONG_PRESS_US = 5_000_000
RESUME_WINDOW = 1.5
SUSPEND_THRESHOLD = 0.05


def short_presses(device):
    pressed_at = None
    suspended_time = time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic()
    resumed_at = float("-inf")
    while True:
        readable, _, _ = select.select([device], [], [], 1)
        now = time.monotonic()
        # BOOTTIME advances during suspend while MONOTONIC stops.
        elapsed_suspend = time.clock_gettime(time.CLOCK_BOOTTIME) - now
        if elapsed_suspend - suspended_time >= SUSPEND_THRESHOLD:
            resumed_at = now
            pressed_at = None
        suspended_time = elapsed_suspend
        if not readable:
            continue
        data = device.read(EVENT.size)
        if not data:
            return
        seconds, micros, kind, code, value = EVENT.unpack(data)
        if kind == EV_SYN and code == SYN_DROPPED:
            pressed_at = None
        if kind != EV_KEY or code != KEY_POWER:
            continue
        timestamp = seconds * 1_000_000 + micros
        if value == 1:
            pressed_at = timestamp
            wake_press = now - resumed_at < RESUME_WINDOW
        elif value == 0:
            if pressed_at is not None and 0 <= timestamp - pressed_at < LONG_PRESS_US:
                if wake_press:
                    resumed_at = float("-inf")
                yield "on" if wake_press else "toggle"
            pressed_at = None


def main():
    with open(DEVICE, "rb", buffering=0) as device:
        for action in short_presses(device):
            try:
                subprocess.run(
                    ["hyprctl", "dispatch", f'hl.dsp.dpms({{ action = "{action}", monitor = "eDP-1" }})'],
                    check=True,
                    timeout=3,
                )
            except subprocess.SubprocessError as error:
                print(f"Could not set the built-in display power ({action}): {error}", flush=True)


if __name__ == "__main__":
    main()
    raise SystemExit("Surface power-button device disconnected")

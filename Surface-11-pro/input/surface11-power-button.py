"""Toggle the display on a tap and open the power menu on a hold."""

import json
import select
import struct
import subprocess
import sys
import time

DEVICE = "/dev/input/surface11-power-button"
OUTPUT = "eDP-1"
# Native struct input_event on the supported x86_64 Surface.
EVENT = struct.Struct("@llHHi")
EV_SYN, EV_KEY = 0, 1
SYN_DROPPED, KEY_POWER = 3, 116
LONG_PRESS = 0.8
LOCK_AFTER = 60
RESUME_WINDOW = 1.5
SUSPEND_THRESHOLD = 0.05


def boot_time():
    return time.clock_gettime(time.CLOCK_BOOTTIME)


def power_events(device):
    pressed_at = None
    wake_press = False
    suspended_time = boot_time() - time.monotonic()
    resumed_at = float("-inf")
    while True:
        now = time.monotonic()
        wait = 1
        if pressed_at is not None and not wake_press:
            wait = min(wait, max(0, pressed_at + LONG_PRESS - now))
        readable, _, _ = select.select([device], [], [], wait)
        now = time.monotonic()
        elapsed_suspend = boot_time() - now
        if elapsed_suspend - suspended_time >= SUSPEND_THRESHOLD:
            resumed_at = now
            pressed_at = None
        suspended_time = elapsed_suspend

        if readable:
            data = device.read(EVENT.size)
            if not data:
                return
            _, _, kind, code, value = EVENT.unpack(data)
            if kind == EV_SYN and code == SYN_DROPPED:
                pressed_at = None
            elif kind == EV_KEY and code == KEY_POWER:
                if value == 1 and pressed_at is None:
                    pressed_at = now
                    wake_press = now - resumed_at < RESUME_WINDOW
                elif value == 0 and pressed_at is not None:
                    duration = now - pressed_at
                    pressed_at = None
                    if wake_press:
                        resumed_at = float("-inf")
                        yield "on"
                    else:
                        yield "menu" if duration >= LONG_PRESS else "toggle"

        if pressed_at is not None and not wake_press and now - pressed_at >= LONG_PRESS:
            pressed_at = None
            yield "menu"
        elif not readable:
            yield None


def command(*args, stderr=None):
    return subprocess.check_output(args, text=True, timeout=2, stderr=stderr).strip()


def display_state():
    monitors = json.loads(command("hyprctl", "-j", "monitors", "all"))
    return next((monitor.get("dpmsStatus") for monitor in monitors if monitor["name"] == OUTPUT), None)


def set_display(action):
    result = command("hyprctl", "dispatch", f'hl.dsp.dpms({{ action = "{action}", monitor = "{OUTPUT}" }})')
    if result != "ok":
        raise RuntimeError(result)


def ipc(target, method):
    try:
        return command("dms", "ipc", "call", target, method, stderr=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        return ""


def secure_lock():
    if ipc("lock", "isLocked") == "true":
        return True
    status = ipc("tablet-home", "lockTablet")
    if status == "pending":
        for _ in range(10):
            time.sleep(0.05)
            status = ipc("tablet-home", "lockStatus")
            if status == "locked":
                return True
            if status != "pending":
                break
    if status == "locked":
        return True
    if status == "pending":
        return False
    ipc("lock", "lock")
    return ipc("lock", "isLocked") == "true"


def main():
    off_since = None
    locked = False
    with open(DEVICE, "rb", buffering=0) as device:
        for action in power_events(device):
            try:
                display_on = display_state()
                if display_on is None:
                    continue
                now = boot_time()
                if not display_on and off_since is None:
                    off_since = now

                if off_since is not None and now - off_since >= LOCK_AFTER and not locked:
                    locked = secure_lock()
                if display_on:
                    off_since = None
                    locked = False

                if action == "menu":
                    if not display_on:
                        if now - off_since >= LOCK_AFTER and not locked:
                            continue
                        set_display("on")
                    if ipc("tablet-home", "powerMenu") in ("", "unavailable") and ipc("lock", "isLocked") == "false":
                        ipc("powermenu", "toggle")
                elif action == "on" or (action == "toggle" and not display_on):
                    if off_since is None or now - off_since < LOCK_AFTER or locked:
                        set_display("on")
                elif action == "toggle":
                    set_display("off")
                    off_since = now
            except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
                print(f"Surface power button: {error}", flush=True)


if __name__ == "__main__":
    if sys.argv[1:] == ["suspend"]:
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            if secure_lock():
                raise SystemExit(subprocess.call(["systemctl", "suspend"]))
            time.sleep(0.1)
        raise SystemExit("Suspend canceled because the desktop did not confirm its lock.")
    main()
    raise SystemExit("Surface power-button device disconnected")

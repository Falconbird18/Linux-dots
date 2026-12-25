"""Capture the tablet output only after Hyprland has removed the power menu."""

from datetime import datetime
import json
from pathlib import Path
import os
import subprocess
import tempfile
import time

MENU_NAMESPACE = "surface11-tablet-power-menu"


def wait_for_menu_to_close():
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        monitors = json.loads(subprocess.check_output(
            ["hyprctl", "-j", "layers"], timeout=1,
        ))
        if not isinstance(monitors, dict) or "eDP-1" not in monitors:
            raise RuntimeError("Hyprland did not report the tablet output")
        if all(layer["namespace"] != MENU_NAMESPACE
               for monitor in monitors.values()
               for layers in monitor["levels"].values()
               for layer in layers):
            return
        time.sleep(0.04)
    raise RuntimeError("The tablet power menu is still mapped")


def require_unlocked():
    runtime = os.environ.get("XDG_RUNTIME_DIR")
    session = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE")
    if not runtime or not session:
        raise RuntimeError("Missing desktop session")
    gate = Path(runtime) / f"surface11-lock-{session}"
    if gate.exists() and gate.read_text().strip() != "unlocked":
        raise RuntimeError("The session is locking or locked")
    status = subprocess.check_output(["dms", "ipc", "call", "lock", "isLocked"],
                                     timeout=2, text=True)
    if status.strip() != "false":
        raise RuntimeError("The session is locking or locked")


def main():
    pictures = subprocess.check_output(["xdg-user-dir", "PICTURES"], text=True, timeout=2).strip()
    directory = Path(pictures or Path.home() / "Pictures") / "Screenshots"
    directory.mkdir(parents=True, exist_ok=True)
    wait_for_menu_to_close()
    require_unlocked()
    prefix = datetime.now().strftime("Screenshot_%Y-%m-%d_%H-%M-%S_")
    with tempfile.NamedTemporaryFile(dir=directory, prefix=prefix, suffix=".png", delete=False) as file:
        path = Path(file.name)
    try:
        subprocess.run(["grim", "-o", "eDP-1", str(path)], check=True, timeout=5)
        require_unlocked()
    except (OSError, RuntimeError, subprocess.SubprocessError):
        path.unlink(missing_ok=True)
        raise
    print(path)


if __name__ == "__main__":
    main()

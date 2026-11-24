"""Capture the tablet output only after Hyprland has removed the power menu."""

from datetime import datetime
import json
from pathlib import Path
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


def main():
    pictures = subprocess.check_output(["xdg-user-dir", "PICTURES"], text=True, timeout=2).strip()
    directory = Path(pictures or Path.home() / "Pictures") / "Screenshots"
    directory.mkdir(parents=True, exist_ok=True)
    wait_for_menu_to_close()
    prefix = datetime.now().strftime("Screenshot_%Y-%m-%d_%H-%M-%S_")
    with tempfile.NamedTemporaryFile(dir=directory, prefix=prefix, suffix=".png", delete=False) as file:
        path = Path(file.name)
    try:
        subprocess.run(["grim", "-o", "eDP-1", str(path)], check=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        path.unlink(missing_ok=True)
        raise
    print(path)


if __name__ == "__main__":
    main()

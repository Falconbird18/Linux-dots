"""Unprivileged camera discovery and terminal launcher for Howdy 2.6."""

import fcntl
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

HOWDY = "/usr/bin/howdy"
SURFACE_RECORDER = "/usr/local/lib/dux-howdy/surface-camera.py"
VIDEO_CLASS = Path("/sys/class/video4linux")


def run(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.DEVNULL, timeout=3)


def surface_camera():
    for media in sorted(Path("/dev").glob("media[0-9]*")):
        try:
            graph = run("media-ctl", "-d", str(media), "-p")
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            continue

        sensor = re.search(r"^- entity \d+: (vd55g0 [\w-]+) \(", graph, re.M)
        if not sensor:
            continue

        blocks = re.split(r"^- entity \d+: ", graph, flags=re.M)
        bridge = next((block for block in blocks
                       if block.startswith("Intel IPU7 CSI2 ") and f'<- "{sensor[1]}":' in block), "")
        capture = re.search(r'-> "([^"]+ ISYS Capture \d+)":\d+ \[ENABLED\]', bridge)
        if not capture:
            continue

        video = run("media-ctl", "-d", str(media), "-e", capture[1]).strip()
        return {
            "label": f"Surface infrared camera ({video})",
            "device": video,
            "infrared": True,
            "media": str(media),
            "sensor": sensor[1],
            "bridge": bridge.split(" (", 1)[0],
        }
    return None


def cameras():
    surface = surface_camera()
    result = [surface] if surface else []
    for node in sorted(VIDEO_CLASS.glob("video[0-9]*")):
        driver = (node / "device/driver").resolve().name
        if driver != "uvcvideo":
            continue
        video = f"/dev/{node.name}"
        try:
            formats = run("v4l2-ctl", "-d", video, "--list-formats")
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            continue
        if not re.search(r"\[\d+\]: '\w", formats):
            continue
        name = (node / "name").read_text().strip()
        result.append({
            "label": f"{name} ({video})",
            "device": video,
            "infrared": "'GREY'" in formats or bool(re.search(r"\b(IR|infrared)\b", name, re.I)),
        })
    return result


def terminal_command():
    for name, flags in (("xdg-terminal-exec", []), ("kitty", []), ("konsole", ["-e"]),
                        ("foot", []), ("alacritty", ["-e"]), ("xterm", ["-e"])):
        if executable := shutil.which(name):
            return [executable, *flags]
    raise RuntimeError("No supported terminal emulator was found.")


def prepare_surface_camera(camera):
    pad_format = "0 [fmt:Y8_1X8/644x604]"
    formats = f'"{camera["sensor"]}":{pad_format},"{camera["bridge"]}":{pad_format}'
    subprocess.run(["media-ctl", "-d", camera["media"], "--set-v4l2", formats], check=True)
    subprocess.run(["v4l2-ctl", "-d", camera["device"],
                    "--set-fmt-video=width=644,height=604,pixelformat=GREY"], check=True)


def main():
    if sys.argv[1:] == ["scan"]:
        # The AUR package restricts access to the directory behind this symlink.
        if not (Path(HOWDY).is_symlink() or Path(HOWDY).is_file()):
            print(json.dumps({"cameras": [], "message": "Install Howdy, then refresh cameras."}))
            return
        if not all(shutil.which(tool) for tool in ("media-ctl", "v4l2-ctl")):
            print(json.dumps({"cameras": [], "message": "Install v4l-utils, then refresh cameras."}))
            return
        devices = cameras()
        message = ("Choose your infrared camera and check the preview."
                   if devices else "No supported camera detected. Check your IR driver and camera access.")
        print(json.dumps({"cameras": devices, "message": message}))
        return

    mode, action, node = sys.argv[1:]
    if action not in ("test", "add") or not re.fullmatch(r"/dev/video\d+", node):
        raise ValueError("Invalid Howdy action or video device.")

    if mode == "launch":
        if not Path(SURFACE_RECORDER).is_file():
            raise RuntimeError("Reinstall Howdy Setup to install its authentication helper.")
        # Keep the terminal open for Howdy's enrollment prompts and diagnostics.
        args = ["bash", "-c", '"$@"; result=$?; printf "\\nPress Enter to close. "; read -r; exit "$result"',
                "howdy-setup", sys.executable, str(Path(__file__).resolve()), "run", action, node]
        subprocess.Popen([*terminal_command(), *args], start_new_session=True,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return
    if mode != "run":
        raise ValueError("Invalid Howdy setup mode.")

    camera = next((item for item in cameras() if item["device"] == node), None)
    if not camera:
        raise RuntimeError("The selected camera disappeared. Refresh the camera list and try again.")
    runtime = Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))
    with (runtime / "dux-howdy-setup.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise RuntimeError("Close the other Howdy setup session first.") from error
        surface = bool(camera.get("media"))
        if surface:
            prepare_surface_camera(camera)
        display = [os.environ.get(name, "") for name in
                   ("DISPLAY", "XAUTHORITY", "WAYLAND_DISPLAY", "XDG_RUNTIME_DIR")]
        result = subprocess.run([
            "pkexec", "--disable-internal-agent", "/usr/bin/python3", "-I", SURFACE_RECORDER,
            action, node, "surface" if surface else "usb", *display,
        ])
        if result.returncode == 126:
            print("Authentication canceled.")
        elif result.returncode != 0:
            raise RuntimeError(f"Howdy setup exited with status {result.returncode}. Check the messages above.")



if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        raise SystemExit(f"Howdy setup: {error}") from error

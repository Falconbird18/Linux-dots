"""Privileged Howdy 2.6 configuration and enrollment entry point."""

import os
import pwd
import re
import runpy
import subprocess
import sys

import cv2

HOWDY = "/usr/lib/security/howdy/cli.py"
CONFIG = "/usr/lib/security/howdy/config.ini"


def open_surface_camera(device, capture=cv2.VideoCapture):
    camera = capture(device, cv2.CAP_V4L2)
    if not camera.isOpened() or not camera.set(cv2.CAP_PROP_FOURCC, cv2.VideoWriter_fourcc(*"GREY")):
        camera.release()
        raise RuntimeError(f"Could not open grayscale IR video on {device}.")
    return camera


def configure(device, surface):
    settings = {"device_path": device, "frame_width": -1, "frame_height": -1}
    if surface:
        settings.update(frame_width=644, frame_height=604, recording_plugin="opencv", force_mjpeg="false")
    scripts = []
    for key, value in settings.items():
        scripts.extend(("-e", rf"/^\[video\]/,/^\[/s|^{key}[[:space:]]*=.*|{key} = {value}|"))
    subprocess.run(["/usr/bin/sed", "-i", *scripts, CONFIG], check=True)


def main():
    action, device, camera_type, display, authority, wayland, runtime = sys.argv[1:]
    if (action not in ("test", "add") or not re.fullmatch(r"/dev/video\d+", device)
            or camera_type not in ("surface", "usb")):
        raise SystemExit("Invalid Howdy action or camera.")

    uid = int(os.environ.get("PKEXEC_UID", "0"))
    if os.geteuid() != 0 or uid <= 0:
        raise SystemExit("Start Howdy Setup from your desktop session and approve the authentication prompt.")
    username = pwd.getpwuid(uid).pw_name

    surface = camera_type == "surface"
    configure(device, surface)
    if surface:
        original_capture = cv2.VideoCapture

        def capture(source=0, *args, **kwargs):
            if source == device:
                return open_surface_camera(source, original_capture)
            return original_capture(source, *args, **kwargs)

        cv2.VideoCapture = capture

    # pkexec clears the environment. Pass only the session display connection
    # fields needed by Howdy's OpenCV preview.
    if action == "test":
        original_histogram = cv2.calcHist

        def preview_histogram(*args, **kwargs):
            histogram = original_histogram(*args, **kwargs)
            # Howdy 2.6 indexes bins as one-element rows. OpenCV 5 returns
            # a flat array for a one-channel histogram.
            return histogram.reshape(-1, 1) if histogram.ndim == 1 else histogram

        cv2.calcHist = preview_histogram
        for name, value in (("DISPLAY", display), ("XAUTHORITY", authority),
                            ("WAYLAND_DISPLAY", wayland), ("XDG_RUNTIME_DIR", runtime)):
            if value:
                os.environ[name] = value

    sys.path.insert(0, "/usr/lib/security/howdy")
    sys.argv = [HOWDY, "-U", username, action]
    # Howdy 2.6 checks this variable even when it already runs as root.
    os.environ["SUDO_USER"] = username
    runpy.run_path(HOWDY, run_name="__main__")


if __name__ == "__main__":
    main()

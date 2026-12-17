import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time


def run(*args, stdin=None, seconds=8):
    result = subprocess.run(
        args, input=stdin, capture_output=True, text=True, timeout=seconds,
        env={**os.environ, "LC_ALL": "C"},
    )
    output = result.stdout.strip()
    if result.returncode:
        raise ValueError(result.stderr.strip() or output or f"{args[0]} failed.")
    return output


def kde_devices():
    output = run("kdeconnect-cli", "--list-devices")
    devices = []
    for line in output.splitlines():
        match = re.fullmatch(r"- (.*): (\S+) \((paired and reachable|paired|reachable)\)(?: .*)?", line)
        if match:
            name, device_id, state = match.groups()
            devices.append(dict(id=device_id, name=name, paired="paired" in state,
                                reachable="reachable" in state))
    return devices


def adb_devices():
    devices = []
    for line in run("adb", "devices", "-l").splitlines()[1:]:
        fields = line.split()
        if len(fields) < 2 or fields[1] not in ("device", "offline", "unauthorized"):
            continue
        serial, state = fields[:2]
        model = next((item[6:] for item in fields[2:] if item.startswith("model:")), serial)
        devices.append(dict(id=serial, name=model.replace("_", " "), state=state))
    return devices


def adb_services():
    try:
        output = run("adb", "mdns", "services", seconds=3)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return []
    services = []
    for line in output.splitlines():
        fields = line.split()
        if len(fields) == 3:
            name, kind, address = fields
            if kind.rstrip(".") in ("_adb-tls-pairing._tcp", "_adb-tls-connect._tcp"):
                services.append(dict(name=name, kind=kind.rstrip("."), address=address))
    return services


def snapshot(source):
    try:
        if source == "kde":
            return json.dumps(dict(devices=kde_devices(), error=""))
        return json.dumps(dict(devices=adb_devices(), services=adb_services(),
                               mirrorAvailable=bool(shutil.which("scrcpy")), error=""))
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        return json.dumps(dict(devices=[], services=[], error=str(exc)))


def endpoint_host(address):
    return address.rsplit(":", 1)[0]


def connect_android(address):
    output = run("adb", "connect", address, seconds=8)
    if not output.startswith(("connected to ", "already connected to ")):
        raise ValueError(output or "Android connection failed.")


def connected_at(address, service_name=""):
    host = endpoint_host(address)
    for device in adb_devices():
        serial = device["id"]
        if device["state"] == "device" and (
            endpoint_host(serial) == host
            or (service_name and serial.startswith(service_name + "."))
        ):
            return serial
    return ""


def pair_android(address, code):
    if not re.fullmatch(r"[0-9]{6}", code):
        raise ValueError("Enter the six-digit code currently shown on Android.")
    services = adb_services()
    pair_service = next((item for item in services if item["address"] == address
                         and item["kind"] == "_adb-tls-pairing._tcp"), {})
    service_name = pair_service.get("name", "")
    output = run("adb", "pair", address, stdin=code + "\n", seconds=20)
    if "Successfully paired" not in output:
        raise ValueError(output or "Android pairing failed.")

    try:
        for _ in range(3):
            serial = connected_at(address, service_name)
            if serial:
                return dict(serial=serial)
            endpoints = {item["address"] for item in adb_services()
                         if item["kind"] == "_adb-tls-connect._tcp"
                         and (item["name"] == service_name
                              or endpoint_host(item["address"]) == endpoint_host(address))}
            if len(endpoints) == 1:
                connection = endpoints.pop()
                connect_android(connection)
                serial = connected_at(connection)
                if serial:
                    return dict(serial=serial)
            time.sleep(0.4)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        pass
    return dict(serial="", host=endpoint_host(address))



def mirror(serial, height, scale):
    if not any(device["id"] == serial and device["state"] == "device" for device in adb_devices()):
        raise ValueError("The selected Android device is disconnected or awaiting authorization.")

    height = int(height)
    env = os.environ.copy()
    # Hyprland disables XWayland scaling in these dotfiles, so SDL needs physical pixels.
    # XWayland also allows SDL to use the cursor theme for this process alone.
    if env.get("DISPLAY"):
        height = round(height * float(scale))
        env.update(SDL_VIDEO_DRIVER="x11", SDL_VIDEODRIVER="x11", XCURSOR_THEME="PhoneDot",
                   XCURSOR_PATH=str(Path(__file__).resolve().parent / "icons"), XCURSOR_SIZE="24")
    os.execvpe("scrcpy", [
        "scrcpy", "--serial", serial, "--window-title=Phone Mirror", "--window-borderless",
        f"--window-height={height}", "--max-size=1280", "--max-fps=60",
        "--video-bit-rate=4M", "--video-buffer=0",
        "--turn-screen-off", "--keep-active", "--power-off-on-close",
        "--keyboard=uhid", "--mouse=sdk", "--no-mouse-hover",
    ], env)


def main(action, *args):
    if action in ("kde", "adb"):
        return snapshot(action)
    if action == "mirror":
        mirror(*args)
    if action in ("pair-adb", "connect-adb"):
        endpoint = args[0]
        if not re.fullmatch(r"(?:[\w.-]+|\[[0-9a-fA-F:%]+\]):[0-9]{1,5}", endpoint):
            raise ValueError("Enter the address and port displayed on your phone.")
        if action == "pair-adb":
            return json.dumps(pair_android(endpoint, sys.stdin.readline().strip()))
        connect_android(endpoint)
        service = next((item for item in adb_services()
                        if item["kind"] == "_adb-tls-connect._tcp" and item["address"] == endpoint), {})
        return json.dumps(dict(serial=connected_at(endpoint, service.get("name", "")),
                               host=endpoint_host(endpoint)))
    if action == "refresh":
        run("kdeconnect-cli", "--refresh")
        return "Searching for nearby devices."
    device, *payload = args
    if action == "send":
        for index, url in enumerate(payload):
            try:
                run("kdeconnect-cli", "--device", device, "--share", url, seconds=20)
            except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
                raise ValueError(f"{index} of {len(payload)} files queued. {exc}") from exc
        return f"Queued {len(payload)} file(s) in KDE Connect."
    result = run("kdeconnect-cli", "--device", device, f"--{action}")
    return {
        "pair": "Accept the pairing request on your phone.",
        "ring": "Ring requested.",
        "send-clipboard": "Clipboard sent.",
    }.get(action, result)


if __name__ == "__main__":
    try:
        print(main(*sys.argv[1:]))
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        sys.exit(str(error))

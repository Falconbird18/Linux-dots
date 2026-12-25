#!/usr/bin/env python3
"""Publish tablet posture and manage touch feedback."""
import fcntl
import os
from pathlib import Path
import signal
import struct
import subprocess
import tempfile
import time


def typing_keyboard(device):
    # sysfs prints machine-word groups most significant first. Python's integer
    # also handles 32-bit groups. Ignore virtual keyd/OSK devices and hotkeys.
    if '/virtual/' in str(device.resolve()):
        return False
    bits = 0
    for word in (device / 'capabilities/key').read_text().split():
        bits = (bits << (struct.calcsize('L') * 8)) | int(word, 16)
    return all(bits & (1 << key) for key in (16, 28, 30, 44, 57))


def tablet_switch(root):
    for device in root.glob('event*/device'):
        try:
            if 'Surface POS Tablet Mode Switch' not in (device / 'name').read_text():
                continue
            with Path('/dev/input', device.parent.name).open('rb', buffering=0) as stream:
                state = bytearray(8)
                fcntl.ioctl(stream, 0x8008451B, state)  # EVIOCGSW(8); SW_TABLET_MODE=1
                return bool(int.from_bytes(state, os.sys.byteorder) & 2)
        except (OSError, ValueError):
            pass  # Seat ACLs may not expose the switch; detach detection still works.
    return False


def input_modes(root=Path('/sys/class/input')):
    """Return (tablet posture, hide the pointer)."""
    folded = tablet_switch(root)
    cover = False
    external = False
    for device in root.glob('event*/device'):
        try:
            if typing_keyboard(device):
                name = (device / 'name').read_text()
                if 'Microsoft Surface' in name:
                    cover = True
                else:
                    external = True
        except FileNotFoundError:
            continue  # Hot-unplug during enumeration.
    tablet = folded or not cover
    return tablet, tablet and not external


def write_tablet_mode(path, tablet):
    """Publish a complete snapshot for Dux even if it starts after this service."""
    if path is None:
        return True
    try:
        with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as state:
            temporary = Path(state.name)
            try:
                state.write('1\n' if tablet else '0\n')
                state.flush()
                temporary.replace(path)
            finally:
                temporary.unlink(missing_ok=True)
    except OSError as error:
        print(f'Could not publish tablet mode: {error}', flush=True)
        return False
    return True


def stop_process(process):
    if process and process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=4)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def main():
    effects = None
    stopped = False
    last_tablet = None
    runtime = os.environ.get('XDG_RUNTIME_DIR')
    session = os.environ.get('HYPRLAND_INSTANCE_SIGNATURE')
    mode_path = Path(runtime) / f'surface11-tablet-{session}' if runtime and session else None
    def stop(*_):
        nonlocal stopped
        stopped = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    try:
        while not stopped:
            tablet, _ = input_modes()
            if tablet != last_tablet and write_tablet_mode(mode_path, tablet):
                last_tablet = tablet
            if effects and effects.poll() is not None:
                effects = None
            if effects is None:
                effects = subprocess.Popen(['dms', 'qs', '-p', str(Path(__file__).with_name('touch-effects.qml'))])
            time.sleep(1)
    finally:
        write_tablet_mode(mode_path, False)
        stop_process(effects)


if __name__ == '__main__':
    main()

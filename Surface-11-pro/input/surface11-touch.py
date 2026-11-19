#!/usr/bin/env python3
"""Run the desktop input method only when no usable hardware keyboard exists."""
import fcntl
import os
from pathlib import Path
import signal
import shutil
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
    """Return (tablet posture, desktop OSK needed)."""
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


def set_dock_autohide():
    """Keep the dock auto-hidden in both desktop and tablet modes."""
    try:
        result = subprocess.run(
            ['dms', 'ipc', 'call', 'dock', 'autoHide'],
            text=True, capture_output=True, timeout=4)
        expected = 'BAR_AUTO_HIDE_SUCCESS'
        return result.returncode == 0 and expected in result.stdout
    except (OSError, subprocess.TimeoutExpired):
        return False


def set_cursor_mode(tablet):
    try:
        result = subprocess.run(['hyprctl', 'eval',
                                 'hl.config({cursor={invisible=' + ('true' if tablet else 'false') + '}})'],
                                text=True, capture_output=True, timeout=3)
        return result.returncode == 0 and result.stdout.strip() == 'ok'
    except (OSError, subprocess.TimeoutExpired):
        return False


def stop_process(process):
    if process and process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=4)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def main():
    child = None
    native = False
    native_failed = False
    effects = None
    stopped = False
    dock_check = 0.0
    last_mode = None
    last_tablet = None
    runtime = os.environ.get('XDG_RUNTIME_DIR')
    session = os.environ.get('HYPRLAND_INSTANCE_SIGNATURE')
    mode_path = Path(runtime) / f'surface11-tablet-{session}' if runtime and session else None
    refresh_path = Path(runtime) / f'surface11-cursor-{session}' if mode_path else None
    last_refresh = 0
    keyboard_dir = Path(__file__).with_name('keyboard')

    def stop(*_):
        nonlocal stopped
        stopped = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    try:
        while not stopped:
            tablet, wanted = input_modes()
            if tablet != last_tablet and write_tablet_mode(mode_path, tablet):
                last_tablet = tablet
            if refresh_path:
                try:
                    refresh = refresh_path.stat().st_mtime_ns
                except FileNotFoundError:
                    refresh = 0
                if refresh != last_refresh:
                    dock_check = 0.0
                    last_refresh = refresh
            # Dux may start after this service or restart during the session.
            # Retry failures, and reconcile once a minute after a successful call.
            now = time.monotonic()
            if wanted != last_mode:
                dock_check = 0.0
                last_mode = wanted
            if now >= dock_check:
                cursor_ok = set_cursor_mode(wanted)
                if set_dock_autohide() and cursor_ok:
                    dock_check = now + 60
                else:
                    dock_check = now + 5
            if effects and effects.poll() is not None:
                effects = None
            if tablet and effects is None:
                effects = subprocess.Popen(['qs', '-p', str(Path(__file__).with_name('touch-effects.qml'))])
            elif not tablet and effects is not None:
                stop_process(effects)
                effects = None
            if child and child.poll() is not None:
                print(f'{"Dux keyboard" if native else "Squeekboard"} exited: {child.returncode}', flush=True)
                native_failed |= native
                child = None
            if not wanted:
                native_failed = False
            if wanted and child is None:
                native = (not native_failed and os.environ.get('SURFACE11_KEYBOARD') != 'squeekboard'
                          and (keyboard_dir / 'keyboard').is_file() and (keyboard_dir / 'Keyboard.qml').is_file())
                if native:
                    child = subprocess.Popen(['qs', '-p', str(keyboard_dir / 'Keyboard.qml')])
                    print('Tablet: Dux keyboard enabled', flush=True)
                elif shutil.which('squeekboard'):
                    # Squeekboard honors this setting even outside GNOME/Phosh.
                    subprocess.run(['gsettings', 'set', 'org.gnome.desktop.a11y.applications',
                                    'screen-keyboard-enabled', 'true'], check=True)
                    child = subprocess.Popen(['squeekboard'])
                    print('Tablet: Squeekboard fallback enabled', flush=True)
            elif not wanted and child is not None:
                stop_process(child)
                child = None
                print('Hardware keyboard: desktop keyboard disabled', flush=True)
            time.sleep(1)
    finally:
        write_tablet_mode(mode_path, False)
        stop_process(effects)
        stop_process(child)
        set_cursor_mode(False)


if __name__ == '__main__':
    main()

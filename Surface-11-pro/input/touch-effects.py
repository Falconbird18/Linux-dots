#!/usr/bin/env python3
"""Tablet touch feedback and non-consuming gesture recognition."""
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time


class Swipe:
    def __init__(self, track=lambda distance: None):
        self.track = track
        self.bottom_drag = False
        self.workspace_down = False
        self.points = {}
        self.origins = {}
        self.started = 0
        self.blocked = False
        self.single_origin = None

    def event(self, event, now):
        kind, key = event['kind'], event['id']
        if kind == 'down':
            if not self.points:
                self.started = now
                self.blocked = False
                self.single_origin = (event['x'], event['y'])
            else:
                self.cancel_bottom_drag()
                self.single_origin = None
            self.points[key] = (event['x'], event['y'])
            if len(self.points) == 3:
                self.origins = self.points.copy()
                self.blocked |= now - self.started > 0.3
            elif len(self.points) > 3:
                self.blocked = True
        elif kind in ('up', 'cancel'):
            last = self.points.pop(key, None)
            if self.origins:
                self.blocked = True
            if not self.points:
                self.origins.clear()
                start, self.single_origin = self.single_origin, None
                if kind == 'up' and start and last:
                    dx, dy = last[0] - start[0], last[1] - start[1]
                    duration = now - self.started
                    lift = -dy
                    # Once the gesture has lasted long enough to enter Exposé,
                    # only a deliberate long pull can turn it into a minimize.
                    flick = duration < 0.24 and lift >= 0.42 * duration
                    minimum_lift = 0.07 if flick else 0.055
                    if (not self.workspace_down and start[1] >= 0.94 and lift >= minimum_lift
                            and (self.bottom_drag or lift >= 2 * abs(dx))):
                        self.bottom_drag = False
                        return 'bottom' if flick or lift >= 0.52 else 'bottom-overview'
                    if self.workspace_down:
                        self.workspace_down = False
                        if dy >= 0.065:
                            return 'workspace-exit'
                        self.track(None)
                        return None
                    if self.bottom_drag:
                        self.cancel_bottom_drag()
                        return None
                    if duration > 0.55:
                        return None
                    x, y = start
                    if abs(dx) >= 2 * abs(dy):
                        if y >= 0.97 and abs(dx) >= 0.18:
                            return 'workspace-next' if dx < 0 else 'workspace-previous'
                        if x >= 0.94 and 0.35 <= y <= 0.65 and dx <= -0.16:
                            return 'settings-edge'
                        if 0.10 <= x <= 0.86 and 0.12 <= y <= 0.79 and abs(dx) >= 0.18:
                            return 'workspace-swipe-next' if dx < 0 else 'workspace-swipe-previous'
                    if dy >= 0.16 and dy >= 2 * abs(dx) and 0.32 <= x <= 0.68:
                        if y <= 0.06:
                            return 'notifications-top'
                        if 0.27 <= y <= 0.67:
                            return 'launcher'
                self.cancel_bottom_drag()
        elif kind == 'move' and key in self.points:
            self.points[key] = (event['x'], event['y'])
            if self.single_origin:
                x, y = self.single_origin
                lift = y - event['y']
                sideways = abs(event['x'] - x)
                if self.bottom_drag or (not self.workspace_down and y >= 0.94 and lift >= 0.015 and lift >= 2 * sideways):
                    self.bottom_drag = True
                    self.track(max(0, lift))
                elif self.workspace_down or (y >= 2 / 3 and -lift >= 0.02 and -lift >= 2 * sideways):
                    self.workspace_down = True
                    self.track(min(-0.000001, lift))
            if len(self.points) == 3 and not self.blocked and self.origins:
                deltas = [(p[0] - self.origins[k][0], p[1] - self.origins[k][1])
                          for k, p in self.points.items()]
                dx = sum(p[0] for p in deltas) / 3
                dy = sum(p[1] for p in deltas) / 3
                if now - self.started > 1.2:
                    self.blocked = True
                elif abs(dx) >= 0.12 and abs(dx) >= 2 * abs(dy) and all(
                        x * dx > 0 and abs(x) >= 0.07 for x, _ in deltas):
                    self.blocked = True  # Exactly one switch until all fingers lift.
                    return '+1' if dx < 0 else '-1'
        return None

    def cancel_bottom_drag(self):
        if self.bottom_drag or self.workspace_down:
            self.bottom_drag = False
            self.workspace_down = False
            self.track(None)


class TabletHome:
    def __init__(self, runtime_dir):
        self.path = runtime_dir / 'surface11-tablet-gestures.sock'
        self.connection = None

    def send(self, **message):
        try:
            if self.connection is None:
                self.connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                self.connection.setblocking(False)
                self.connection.connect(str(self.path))
            self.connection.sendall((json.dumps(message) + '\n').encode())
            return True
        except OSError:
            self.connection.close()
            self.connection = None
            return False

    def track(self, distance):
        self.send(distance=distance)


def main():
    path = Path(os.environ['XDG_RUNTIME_DIR']) / 'surface11-touch-events.sock'
    path.unlink(missing_ok=True)
    receiver = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    receiver.bind(str(path))
    os.chmod(path, 0o600)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    tablet_home = TabletHome(path.parent)
    swipe = Swipe(tablet_home.track)
    try:
        while True:
            event = json.loads(receiver.recv(4096))
            print(json.dumps(event), flush=True)
            direction = swipe.event(event, time.monotonic())
            if direction in ('+1', '-1'):
                # Plugin suppresses events while the secure session lock is active.
                result = subprocess.run(['hyprctl', 'eval',
                                         'hl.dispatch(hl.dsp.focus({workspace="' + direction + '"}))'],
                                        text=True, capture_output=True, timeout=3)
                if result.returncode or result.stdout.strip() != 'ok':
                    print('Workspace swipe failed', file=sys.stderr, flush=True)
            elif direction and not tablet_home.send(action=direction):
                try:
                    subprocess.run(['dms', 'ipc', 'call', 'tablet-home', 'gesture', direction],
                                   capture_output=True, timeout=2)
                except (OSError, subprocess.TimeoutExpired):
                    # Dux may be restarting or the tablet plugin may be disabled.
                    pass
    finally:
        receiver.close()
        path.unlink(missing_ok=True)


if __name__ == '__main__':
    main()

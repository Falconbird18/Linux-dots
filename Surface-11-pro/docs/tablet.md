# Tablet input and rotation

Run commands from `Surface-11-pro/`. See [the setup guide](../README.md) first.

For planned changes and release tests, see the [Tempora Desktop 2.0 developer guide](../../docs/desktop-2.0.md).

## Hyprland auto-rotation

The default `install` command repairs Bluetooth and installs auto-rotation before any kernel build.
To install rotation independently of the camera/kernel setup, run from your
Hyprland session:

```sh
bash install-surface11.sh rotation
```

Requires modern Hyprland with Lua configuration at
`$XDG_CONFIG_HOME/hypr/hyprland.lua` (normally `~/.config/hypr/hyprland.lua`).
The installer installs `iio-sensor-proxy`, starts its system service, copies the
Python helper into `~/.local/lib/surface11/`, and installs a user systemd service.
It adds an idempotent startup hook to the Lua configuration and saves the original
as `hyprland.lua.before-surface11-rotation`. Run the installer again after replacing
that configuration with a fresh dotfiles copy. No camera-specific kernel is needed
for rotation; the running kernel must expose the accelerometer to IIO.

Both the default install and the `rotation` command also install
`input/81-surface11-accelerometer.rules` into `/etc/udev/rules.d/`, reload the
rules, apply them to the connected accelerometer, and restart SensorProxy before
starting auto-rotation. The rule matches only the Intel Surface Pro 11 for
Business and its `045E:0C9C` sensor hub. It sets accelerometer hysteresis to zero
to request continuous reports even while the tablet is stationary. With the
firmware's on-change reporting, the Surface SAM HID transport cannot fetch a
sample on demand: reads can time out and return bogus zeros, causing false
orientation changes and slow SensorProxy startup. Longer rotation delays alone
do not fix that failure. See the [Surface sensor driver investigation](https://github.com/linux-surface/linux-surface/issues/2160).
The rule is reapplied when the sensor appears at boot; rerunning the installer
repairs an existing installation without requiring a reboot. Administrator
access is required for the udev rule and system sensor service.

The daemon uses SensorProxy for orientation and tilt. This avoids direct HID
sysfs reads, which can stall on this Surface. A new orientation must be stable
for one second with a `vertical`, `tilted-up`, or `tilted-down` tilt before it
takes effect, allowing rotation at normal viewing angles. Face-up, face-down, undefined and
missing tilt readings hold the current orientation and cancel the pending hold.
After accepting a new orientation, the daemon waits at least two seconds
before accepting another, reducing back-and-forth rotations. SensorProxy's labels
do not provide an angle measurement to distinguish small persistent movements
across an orientation boundary. Sensor disconnects cancel pending
rotations, and the user service reconnects if the sensor stops responding at
startup. The same one-second hold applies on startup, after a detected suspend,
and after unlocking.

Only the active internal `eDP-*` panel is rotated. Touchscreen and pen input
receive the same transform and are bound to that panel. A helper launched with
`dms qs` animates a
temporary frame of the internal display while Hyprland reflows the desktop.
Rotation still works if the frame or overlay is unavailable. For external
touchscreens or tablets, use per-device Hyprland rules to set their output and
transform. The startup hook also resynchronizes rotation after a Hyprland
configuration reload while the service is running.
The journal records sensor orientation/tilt changes as well as applied rotations
so unexpected SensorProxy reports can be distinguished from display changes.

Temporarily lock the current orientation, then unlock:

```sh
touch "$XDG_RUNTIME_DIR/surface11-rotation-inhibited"
rm -f "$XDG_RUNTIME_DIR/surface11-rotation-inhibited"
```

Inspect or stop rotation:

```sh
systemctl --user status surface11-autorotate.service
journalctl --user -u surface11-autorotate.service -f
systemctl --user stop surface11-autorotate.service
```

To remove auto-start, remove the `SURFACE11_AUTOROTATE_BEGIN` through
`SURFACE11_AUTOROTATE_END` block from your Lua config and run
`systemctl --user disable --now surface11-autorotate.service`. Log out/in to
restore your configured display and input defaults.

Validation without changing the desktop:

```sh
python3 -m unittest discover -s tests -p 'test_autorotate.py'
python3 -m unittest discover -s tests -p 'test_autorotation_install.py'
```

On the Surface, run `monitor-sensor --accel` to verify all four orientations,
then check each corner with touch and pen in each orientation. Check brief
tilts, face-up and face-down use, lock/unlock, suspend/resume, a Hyprland reload,
a new login, and an external monitor.

## Tablet keyboard and touch navigation

The default installer also runs `input/setup-touch.sh`. To apply just these changes:

```bash
bash install-surface11.sh touch
```

Touch and auto-rotation setup require Dux Shell 2.2 with its Qt runtime.
Touch setup installs the Tablet Apps keyboard and builds its Wayland input helper.
The session-scoped `surface11-touch` service
maps the built-in touch and pen input to `eDP-1` with Hyprland, while auto-rotation
manages their transforms. The service checks keyboard and cover posture once per
second. Hyprland hides the cursor on touch. DMS manages desktop dock visibility.

With Tablet Apps enabled in Dux, selecting a supported Wayland text field opens
the themed keyboard if the cover is detached or folded and no external typing
keyboard is connected. The keyboard reserves space along the bottom edge and
keeps focus in the selected field. It offers number and symbol rows, a numeric
layout for number fields, and address keys for URL and email fields. Applications
without Wayland text-input support do not trigger it.
The Dux lock screen keeps its own keyboard beside the password field.

With or without a keyboard attached:

- Subtle 20-pixel outline rings track contacts at 28% opacity and fade within
  140 ms when released. Their overlay
  has an empty input region, so it cannot capture taps or take keyboard focus.
- Swipe **three fingers left** for the next workspace, **right** for the previous
  workspace. Fingers must arrive together and move horizontally roughly 12% of
  the screen. Small movements, vertical swipes, pinches, and four-finger gestures
  do not switch workspaces. Each gesture switches once until all fingers lift.
- In Dux Settings → Plugins → Tablet Apps, choose **Only in tablet mode**,
  **Always, with the tablet bar**, or **Always, with the desktop bar** for the
  tablet dock and controls. The same settings page controls the bottom gesture
  bar’s fade.
- Use Dux’s desktop widget editor to move, resize, or hide **Tablet Apps** and
  add any Dux desktop widgets. App positions and icon spacing use the display’s
  widget grid. Select **Edit apps** in the dock or hold an app icon to edit the
  app layout. **Grid size** supports 2–10 columns and 1–6 rows. **Fill width**
  moves the swipe area to the display edges. The bottom dock has its own pins,
  and you can drag apps between the widget and dock. The first tablet session after upgrading adds any missing
  Clock, Weather, Wallpaper, and Media and Battery widgets to the tablet display.
  Your existing widget placements, app pages, and dock pins are retained.

`input/touch-observer.cpp` is a small local Hyprland plugin. It only forwards
built-in touchscreen events to a private user-runtime socket; it never grabs raw
input devices or cancels/modifies Hyprland's touch events. A session-scoped helper launched
with `dms qs` draws the rings and recognizes swipes. Applications still receive their
normal touch stream, including multi-finger input. Locked sessions do not forward
events or switch workspaces. The built-in **edge** workspace gesture remains
disabled because it previously broke taps on this Hyprland build.

The observer is compiled against installed Hyprland headers and rejects a
compositor/API hash mismatch. Normal touch setup registers it with a pacman hook
that rebuilds it after Hyprland or its libraries update. The next Hyprland session
uses the new library through `~/.local/lib/surface11/touch-observer.so`. The hook
replaces the built library atomically. The installer backs up Hyprland before
adding the include and updates Dux through IPC.

Check `systemctl --user status surface11-touch.service`,
`journalctl --user -u surface11-touch.service`, `hyprctl plugin list`, and
`hyprctl configerrors`. `input/setup-touch.sh --configure-only` updates user files
and keeps an existing hook-managed observer. When used on its own, it builds a
local observer using already installed dependencies. A configuration reload
restarts the helper so cursor, keyboard and feedback state follow the current
hardware mode.

### Power button and tablet lock

Run `bash install-surface11.sh power-button` and enable Tablet Apps in Dux
Settings → Plugins. Tap the power button to turn the display on or off. Hold
it for about a second for Screenshot, Lock screen, Suspend, Restart, and Shut
down. Screenshot saves the full built-in display to the Screenshots folder in
Pictures. Hyprland must report that the menu is gone before capture begins.

Tablet Home locks the Wayland session after the display has been off for one
minute. Set a 6–12 digit PIN in Tablet Home’s plugin settings to unlock with
the touch keypad. The lock also accepts your Linux account password through the
full touch keyboard. The PIN is stored as a salted verifier in the user’s
configuration directory.

Hardware-free checks:

```sh
python3 -B -m unittest discover -s tests -p 'test_*.py'
qmllint -I /usr/lib/qt6/qml input/touch-effects.qml
```

On the actual Surface, test keyboard appearance and typing in a native Wayland text field,
then leave the field and reconnect the cover to check that it closes. Check the
same behavior with an external keyboard and test lock/unlock separately. Also
verify taps, touch rings, three-finger swipes, and rotation.

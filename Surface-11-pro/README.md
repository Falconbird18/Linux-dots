# Intel Surface Pro 11 setup

For the **Intel Surface Pro 11 for Business, SKU 2103**, running Arch Linux
with systemd-boot and the EFI partition at `/efi`. Snapdragon models are unsupported.
Run commands from this folder as your desktop user; privileged steps request sudo.

## Everyday maintenance

| Task | Command | Effect |
| --- | --- | --- |
| Inspect setup | `bash install-surface11.sh status` | Read-only hardware/service status |
| Measure cameras | `bash install-surface11.sh quality` | Capture both public feeds; no settings changed |
| Adjust camera processing | `bash install-surface11.sh camera-quality natural` | Small, checked update with automatic rollback |
| Restore previous camera processing | `bash install-surface11.sh camera-quality balanced` | Original luminance and color filtering |
| Set up tablet mode | `bash install-surface11.sh touch` | Keyboard, gestures, touch feedback and the Dux Tablet Home plugin |
| Set up the power button | `bash install-surface11.sh power-button` | Tap to toggle the built-in display. Hold to open the Tablet Home power menu. |
| Set up Howdy | `bash install-surface11.sh howdy` | Install Howdy and its Dux camera preview and enrollment plugin. |
| Repair rotation | `bash install-surface11.sh rotation` | SensorProxy and Hyprland rotation |
| Repair Bluetooth | `bash install-surface11.sh bluetooth` | BlueZ and controller setup |

### Howdy Setup in Dux

In Dux Settings → Plugins, scan for plugins and enable **Howdy Setup**. Select
your IR camera, open **Preview / test**, then choose **Enroll face** and test
again. The plugin prepares the Surface IR stream each time it opens Howdy.
Dux displays a graphical authentication prompt. The terminal shows Howdy's
enrollment prompts and diagnostics. Sign-in activation requires separate PAM setup.

On another Arch-based computer with Howdy 2.6, Python and `v4l-utils` already
installed, run `bash input/howdySetup/install.sh` from this folder to install
just the Dux plugin. USB Video Class cameras appear in the camera picker.

### Tablet Home

After running the touch setup, enable **Tablet Home** in Dux Settings → Plugins
(Dux 2.1 or later). If the new plugin does not appear, restart Dux. After
updating an already enabled copy, reload it with
`dms ipc call plugins reload tabletHome`.

Fold back or detach the Surface cover to see the app grid over your desktop
wallpaper. Tablet Home hides the regular Dux bars, dock, and desktop widgets
while the tablet layout is active and restores them when you return to laptop
mode. The first page has a clock with a map shortcut for Dux's configured
weather location, local weather from Dux, a wallpaper photo
card, and a media card that shows battery status when there is no active track.
The cards reflow into two columns in portrait. Apps open above the grid.
Swipe sideways to change pages.

- Tap **Edit home → App library** to search installed apps and add one to the grid.
- Touch and hold an app, then drag it to reposition it. Nearby apps slide to
  make room. Hold it near a side edge to move across home pages. Dragging
  from the normal home screen returns to launch mode as soon as you let go.
- Drag an app onto the bottom bar to pin it. The bar holds six apps. Drag a
  pinned app within the bar to reorder it or onto the grid to unpin it.
- Use **Edit home** to make several changes and **Done** to return to launch
  mode. Tap a pinned icon in edit mode to select it, then tap **Unpin**.
- Tap the **×** on a wiggling app to remove its shortcut from the grid. Tap **Done** to leave edit mode.
  Dux saves changes as you make them.

An external keyboard can be used with the tablet layout. The desktop on-screen
keyboard still follows physical keyboard availability. The Dux-themed Qt Quick
keyboard appears in apps that support Wayland text input. It offers offline
English completions from the installed Hunspell dictionary and suppresses
suggestions in password and sensitive fields. Squeekboard is the automatic
fallback if the new keyboard cannot start. The Dux lock screen uses its own
keyboard. To opt out of the new desktop keyboard, set
`Environment=SURFACE11_KEYBOARD=squeekboard` in a user service override for
`surface11-touch.service`.

The transparent tablet status strip shows the time on the left. Tap the
Wi-Fi, Bluetooth, and volume indicators on the right to open Quick Settings.
The strip hides when a window is open. Pull in from the middle of the right
edge to open Quick Settings. The app launcher opens with its search field
focused and shows up to two rows of recently used apps. Search covers every
installed app. Tapping an app icon focuses its existing window on the
workspace where it is running. A minimized window reopens on the current
workspace. Apps without an open window start normally.

The touch setup turns off Dux's Hyprland Matugen export to avoid a full
compositor config reload on every wallpaper change. The shell and its keyboard
still follow the wallpaper palette. Hyprland keeps its last exported border
colors. Regular config reloads reapply cursor policy without cycling the touch
service.

The suggested layout starts with Zen, Sonora, Files and Calendar, followed by
installed utilities. Zen and Sonora lead the pinned bar. To apply the preset
to a customized layout, run `dms ipc call tablet-home applyPreset`. Extra
home-screen apps move to later pages and existing pins fill the remaining slots.

| Gesture | Action |
| --- | --- |
| Swipe down from the middle of the desktop | Open the searchable app drawer |
| Pull down from the top center | Open Notifications |
| Swipe inward from the middle of the right edge | Open Dux Quick Settings |
| Flick up from the bottom edge or pull past halfway up the screen | Minimize the current window |
| Swipe up deliberately from the bottom edge and release before halfway | The window follows your finger and settles into its Exposé card on release |
| Swipe up from the very bottom on the desktop | Open Exposé |
| Swipe a window card up | Close that window |
| Touch and hold the bottom handle | Open Exposé |
| Swipe down through the middle of normal Exposé | Close Exposé |
| Swipe up from the bottom again in Exposé | Pull up the workspace row and filter to the current workspace on release |
| Swipe down toward the bottom from the lower third in workspace mode | Return to normal Exposé |
| Swipe sideways in workspace mode or tap a workspace | Switch workspaces while keeping Exposé open |
| Touch and hold an app card, then drag it to a workspace | Move the window to that workspace |
| Hold a dragged card in the gap between numbered desktops | Preview and drop onto a new desktop, shifting subsequent desktop numbers |
| Swipe sideways along the bottom edge | Switch to the neighboring workspace |

Exposé shows all open windows over the wallpaper. Tap a card to expand its
window back onto the screen. Swipe up on a card in normal Exposé to close it.
Workspace mode shows only the current workspace's windows. Pull the workspace
row back down to return to the all-windows view. Use **+** in the workspace row
to create a workspace. Hidden windows use a Hyprland special workspace and are
moved back when tablet mode ends. Gestures use the Surface
touch observer from the touch setup. The three-finger horizontal swipe still
switches to the neighboring workspace directly.

### Camera processing

A working camera does **not** need a kernel rebuild or the full camera installer
to adjust image processing. `camera-quality` keeps the kernel, drivers, IPA,
resolution, formats, routing and publishers in place. It briefly restarts only
the camera manager and its publishers. Quit camera apps first; both lenses must
show a lit, varied scene for the before/after checks.

The `natural` profile keeps the existing luminance noise reduction and preserves
small color details by skipping the extra chroma median filter. `balanced` is
the original processing; `detail` disables median filtering entirely and may
show more noise. These are processing choices, not sensor calibration.

## Intel NPU

From this directory, on a fully updated Arch system:

```bash
bash install-surface11.sh npu
bash install-surface11.sh npu-check
```

The installer uses Arch’s Intel firmware, Level Zero userspace driver and NPU
compiler. The kernel driver is `intel_vpu`, which the Surface kernel config
enables for future builds. If the driver is already bound, you can install the
userspace packages without rebuilding the kernel.
[Arch package contents](https://archlinux.org/packages/extra/x86_64/intel-npu-driver/files/)

The check requires an accessible `/dev/accel/accel*` device and a passing Intel
Level Zero command submission test. Run it as your normal user in the host
desktop session. If it reports a permission error and the device belongs to the
`render` group, add your account with `sudo usermod -aG render "$(id -un)"`,
then log out and back in. If updated firmware requires a reboot, rerun
`npu-check` after rebooting.

## First installation

Copy this entire folder, including its subfolders, to a matching device:

```sh
bash install-surface11.sh install
```

This installs Bluetooth/tablet support and builds the pinned custom kernel if
needed. Reboot into the default **Surface Pro 11** entry, then run the same command again
for camera installation. It never reboots automatically or changes the boot default.
Use a fully upgraded Arch system with working sudo, build tools and disk space.
Secure Boot signing must already be handled if enabled.

## Custom kernel

The source pin and checksum live in `kernel/version.env`; Surface configuration
overrides live in `kernel/surface11.config`; ordered patches live in `patches/series`.
The base configuration comes from the running kernel to retain its drivers.

```sh
bash install-surface11.sh kernel-build  # compile only; dependencies must exist
bash install-surface11.sh kernel        # compile and install a separate boot entry
bash install-surface11.sh verify-boot   # read-only installed-file checks; sudo
```

`SURFACE11_BUILD_DIR` sets the build/cache location and `SURFACE11_BUILD_JOBS`
sets parallelism. By default an existing matching installed build tree is reused,
otherwise the cache is `~/surface-kernel-build`. Use the same location for build
and install. Boot another kernel before rebuilding the same release.

**Keep the installed kernel's build tree.** `/usr/lib/modules/<release>/build`
points to it and DKMS needs it for the camera loopback module. On the current
machine that tree is in `surface-kernel-build/` inside this folder. It is ignored
by Git, but is active infrastructure: do not delete or move it as cleanup.
Older versioned boot entries and the distro kernel remain available as fallbacks.

## Layout and detailed guides

| Location | Purpose |
| --- | --- |
| `install-surface11.sh` | Supported command dispatcher; start here |
| `kernel/`, `patches/` | Pinned kernel, config, build/install and driver patches |
| `camera/`, `wireplumber/` | Camera capture, processing, sharing and visibility |
| `input/`, `bluetooth/` | Tablet and Bluetooth setup |
| `tests/` | Hardware-free regression checks and explicit live diagnostics |
| `docs/` | Detailed operation, verification and recovery |

- [Kernel installation and patch details](docs/kernel.md)
- [Camera architecture, tests and recovery](docs/camera.md)
- [Tablet input and auto-rotation](docs/tablet.md)

Hardware-free camera checks: `bash tests/check-relay.sh` and
`python3 tests/check-relay-lifecycle.py`. Full camera repair is
`bash install-surface11.sh cameras`; reserve it for installation or actual faults.

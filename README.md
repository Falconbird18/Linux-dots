# Tempora Desktop
This is my in-progress hyprland settup. This includes an ags bar, a spotify theme using spicetify, and a starship config. This setup is still in development, and while in a usable state, is not perfect. Expect bugs!
- The name comes from the latin word "tempora", meaning "seasons" or "times."
## Features
- Custom icon theme based on [Microsoft Fluent UI System Icons](https://github.com/microsoft/fluentui-system-icons)
- Unique control panel
- AI assistant using either locally run models or google gemini
- 4 beautiful themes with light and dark mode
- (Mostly) Complete spotify theme
- Wallpaper switching
- Various useful tools such as screenshots, screensnips, and a color picker.

This is the state as of December 9th, 2024
  ![Current setup](https://github.com/user-attachments/assets/a0af4e89-e018-42b2-90ee-df8c8e606b5d)

  
## Installation and keeping laptops in sync

On a fully updated Arch installation, run the commands you need as your normal user.

| Task | Command |
| --- | --- |
| Install Hyprland, Dux Shell, shared settings and wallpapers | `./install.sh desktop` |
| Reload packages from `packages.conf` | `./install.sh sync` |
| Sync dotfiles and wallpapers on an existing desktop | `./install.sh configs` |
| Install selected app groups | `./install.sh apps everyday productivity` |
| Install Audacity 4 with its display-scaling launcher and the other Creative apps | `./install.sh apps creative` |
| Set up Miracast and WayVNC | `./install.sh sharing` |
| Set up network printing | `./install.sh printing` |
| Install and enable the keyd layout | `./install.sh keyboard` |
| Install MuseScore, its audio settings and Dragonfly reverbs | `./install.sh musescore` |
| Copy only the wallpapers | `./install.sh wallpapers` |
| Choose full setup, package sync, or configuration sync | `./install.sh` |

The installer asks for the device first, then the setup mode. Choose
**Surface Pro 11** or **HP Pavilion 15** to apply its saved display profile, or
**Auto** to let Hyprland choose preferred modes and scaling. The standalone
`configs` command uses the detected device profile. The `desktop` command
preserves an existing display layout.

The saved **HP Pavilion 15-eh3xxx** profile captures the active internal display:
1920×1080 at 60.164 Hz, 100% scaling, position 0×0, no rotation, SDR/sRGB,
10-bit output and VRR off. It lives in `profiles/hp-outputs.lua`. The Surface
profile keeps its 2880×1920 at 120 Hz, 200%, HDR layout in
`profiles/surface-outputs.lua`. Both allow additional monitors to use preferred
modes. Other uses automatic resolution and scaling. Keeping a layout uses the
detected device defaults if no installed display configuration exists.

Shared setup never builds a kernel. Run
`Surface-11-pro/install-surface11.sh` separately **only on the supported Intel
Surface Pro 11 for Business** for tablet features, cameras, or the Intel NPU. Follow the Surface guide when installing the camera kernel.
See [the Surface camera setup notes](Surface-11-pro/README.md) for prerequisites,
reproducibility, checks, and calibration limitations.

### Installer modes

- **Full setup** installs missing packages from `packages.conf`, then applies configuration and runs the setup steps.
- **Sync packages only** runs the package reload script and leaves configuration untouched.
- **Sync configuration only** applies the display profile, dotfiles, wallpapers, and setup for installed software. It skips package installation.

### Reload the Surface package setup

[`packages.conf`](packages.conf) lists packages marked explicitly installed on
the Surface and its Flatpak apps. Add the packages and apps you want. Pacman,
yay, and Flatpak resolve dependencies and runtimes during reload.
Optional dependencies you want should have their own entries. From the repo root:

```bash
./reload-packages.sh --dry-run
./reload-packages.sh
```

The installer runs without package confirmation prompts after you select a
setup mode. When system changes are needed, it authenticates with sudo once
and refreshes the normal sudo session while it runs. Use `--dry-run` to review
the plan before applying it. The reload lists requested installs and removal
candidates.

Native package sync is additive. It installs missing shared packages with
pacman’s dependency checks enabled. Unlisted pacman packages and their install
reasons are left in place. Bootloaders, kernels, initramfs tools, storage tools,
firmware, and CPU microcode belong to each machine’s OS installation. The shared
manifest records the Surface’s system packages as optional `local` entries.
Use `./install.sh sync --force --dry-run` to preview a retry that also considers
already-installed shared repository apps. `--force` keeps `--needed` and
dependency checks enabled. It does not refresh databases, run a system upgrade,
or retarget installed base tools and drivers. Resolve conflicts that require
changing system packages through the distribution’s package manager.

Flatpak sync still removes unlisted apps after the required packages and apps
are installed. Flatpak runtimes are kept. Run `./reload-packages.sh --check` to
verify required packages and Flatpak selections without making changes. Two
computers can use the same shared app selections while retaining their own
system packages.

### Update installed software

`./reload.sh` runs a full pacman repository upgrade and applies the package
manifest. It then checks managed AUR packages and Flatpak apps for updates.
Native upgrades can include the host kernel or other OS packages through
pacman’s normal upgrade transaction. Use ordinary `./install.sh sync` to install
missing packages without refreshing and upgrading the system.

```bash
./reload.sh --dry-run
./reload.sh
```

Reload retries recognized Dux package conflicts immediately. It finishes the
other installs before retrying AUR failures it could not resolve. Remaining
failures are reported by package name.

For Dux package renames, reload reads pacman's file-conflict output and
verifies the file owner with `pacman -Qoq`. It can remove an allowlisted
obsolete debug package, such as `greetd-dms-greeter-bin-debug`, before retrying
`dux-greeter-bin`. It can also migrate the obsolete standalone
`dsearch-bin` package. Unknown or manifest-listed owners are reported for
review. Pacman checks dependencies before each removal.

Local packages and locally installed Flatpak apps remain outside app updates.

### Base packages and machine drivers

[`packages/base.conf`](packages/base.conf) lists common Linux-dots tooling.
[`packages.conf`](packages.conf) lists shared apps. Graphics detection uses the
actual PCI devices to select Mesa and Vulkan userspace packages for Intel and
AMD GPUs, including on systems with more than one GPU. Reload reports a missing
AMD or Intel microcode package for the OS administrator to review. It leaves
kernel modules, bootloaders, initramfs and microcode to the installed OS.

Put extra repository drivers in
[`profiles/surface-drivers.conf`](profiles/surface-drivers.conf) or
[`profiles/hp-drivers.conf`](profiles/hp-drivers.conf) using `driver PACKAGE`.
For an individual machine, keep a separate driver list and apply it with:

```bash
./reload-packages.sh --device hp --drivers /path/to/drivers.conf --dry-run
```

The installer uses the device selected in its menu. Direct sync detects the
device unless you pass `--device auto|surface|hp` to the reload script. Selecting
`auto` uses hardware detection without model-specific extras. For NVIDIA and
other graphics setups, choose the OS kernel driver separately and list any
additional repository userspace packages with `driver PACKAGE`.

Use `repo NAME` for packages shared between computers. Use `endeavouros NAME`
for packages from the EndeavourOS repository, such as `endeavouros eos-hooks`.
Reload reads the distribution ID from `os-release` and skips these entries on
Arch and other distributions. Package-installing modes check for yay first.
When needed, they install it from a configured repository or build it from the
AUR on plain Arch. Yay is an installer prerequisite outside the manifest.

Use `foreign NAME` for a package outside the configured pacman repositories.
Reload builds the MuseScore VST3 package using the bundled recipe. It uses
yay for other packages marked `foreign`. Packages unavailable through yay
need their original installer or package archive.

Use `flatpak SCOPE REMOTE APP_ID` for an app, where the scope is `user` or
`system`. Append `//BRANCH` to select a branch explicitly. Reload adds
Flathub as needed. Declare additional repositories with
`flatpak-remote SCOPE NAME HTTPS_FLATPAKREPO_URL`. Reload adds missing remotes
before installing apps and leaves existing remotes in place. The shared
manifest declares Ladybird’s official user remote and user Flathub for its
runtime.

Use `local NAME` for a pacman package you install separately, such as
`local sonora-bin`, or `local-flatpak SCOPE APP_ID[//BRANCH]` for a Flatpak
you install from a local bundle. Reload keeps those entries where they are
already installed and skips them where they are absent. For example:

```text
local sonora-bin
local-flatpak user ai.storyteller.stencilcraft.nightly//stable
```

The standalone `apps` and `desktop` commands use the smaller group lists
in `packages/`. Full setup and package sync use `packages.conf`.

Append `--dry-run` to preview a command, for example
`./install.sh --dry-run`. Use `./install.sh --yes` to run full setup with the
detected display profile and skip both prompts, or run `./install.sh --help`
to see all commands. If input ends during guided setup, it cancels before making changes.

Missing AUR packages are built with yay. The desktop group uses Arch's `hyprland`
package and the Surface's installed `dux-shell-git` provider. Initial setup needs
internet and can take time to compile/download, especially creative/development
apps. Sudo authentication is still required for system changes. Conflicting or
architecture-incompatible packages may need manual resolution. Run
`sudo pacman -Syu` before initial setup; the installer does not refresh databases
partially or replace your login manager, bootloader, or login shell.

Desktop setup registers the window-resize plugin with a pacman hook. Surface
touch setup registers its observer with the same hook. After a Hyprland or
related library upgrade, pacman rebuilds the registered plugins against the
installed headers. The next Hyprland session loads the rebuilt libraries.
Configuration sync registers the resize plugin when the build dependencies are
available. The package updater registers existing plugins and refreshes their
build recipes after package upgrades.

If you previously ran only configuration setup, register the existing plugins
from the repository root to enable automatic rebuilds without reinstalling the
desktop.

```sh
bash Surface-11-pro/input/update-hyprland-plugins.sh install window-resize \
  "${XDG_CONFIG_HOME:-$HOME/.config}/hypr/plugins/window-resize.so"
# Run this on a Surface with touch support already set up.
bash Surface-11-pro/input/update-hyprland-plugins.sh install touch-observer \
  "$HOME/.local/lib/surface11/touch-observer.so"
```

Log out and back in after registering the plugins or upgrading Hyprland.
If a future Hyprland release changes the plugin API and a rebuild fails,
pacman reports the build error and the plugin source may need updating.

### Screen sharing

The installer’s screen sharing option installs FluxCast for Roku and other
Miracast displays, plus WayVNC and OpenSSH for remote access to Hyprland.

On the Roku, set **Settings → System → Screen mirroring → Screen mirroring mode**
to **Prompt**. Launch **Cast Screen (Miracast)** from the app menu, choose the
Roku in the terminal, and accept the request on the TV. When firewalld is
active during installation, the installer allows TCP 7236 in NetworkManager’s
`nm-shared` zone at runtime and across reboots. The launcher skips FluxCast’s
firewall probe so its short password prompt cannot interrupt startup.

For remote desktop sharing, run `wayvnc 127.0.0.1 5900` from a terminal in the
Hyprland session. On the client, run
`ssh -N -L 5900:127.0.0.1:5900 USER@HOST` and connect your VNC viewer to local
port 5900. This requires a working SSH login to the Hyprland host. On a host
where you want to accept SSH connections, start it with
`sudo systemctl enable --now sshd`. Stop sharing by closing WayVNC.

### Automatic time zone

On a NetworkManager desktop, install the dispatcher hook and run it once for
the current connection.

```sh
sudo install -o root -g root -m 0755 scripts/90-auto-timezone /etc/NetworkManager/dispatcher.d/90-auto-timezone
sudo /etc/NetworkManager/dispatcher.d/90-auto-timezone "" up
timedatectl status
```

The hook uses ipapi.co to estimate your time zone from your public IP address
when connectivity changes. A VPN or a mobile network can report a different
region. Failed lookups preserve the current time zone. NTP keeps the clock
synchronized separately.

### Network printing

Run `./install.sh printing` to install and enable CUPS and Avahi. On the
printer's network, run `lpstat -e` to list visible queues or open Print
Settings (`system-config-printer`).

If the queue is missing, use the campus IT-provided queue address. For a
driverless IPP or IPPS queue, add it with:

```sh
sudo lpadmin -p Campus-BW -E -v '<campus-provided IPP or IPPS URI>' -m everywhere
lpstat -p Campus-BW
```

On Grove City College's `GCC` Wi-Fi, PaperCut publishes **GCC Print BW** and
**GCC Print Color**. Add the queues directly if they do not appear in discovery:

```sh
sudo lpadmin -p GCC-Print-BW -D 'GCC Print BW' -E \
    -v 'ipp://papercut.gcc.edu:9163/printers/GCC%20Print%20BW' \
    -m everywhere -o printer-is-shared=false
sudo lpadmin -p GCC-Print-Color -D 'GCC Print Color' -E \
    -v 'ipp://papercut.gcc.edu:9163/printers/GCC%20Print%20Color' \
    -m everywhere -o printer-is-shared=false
lpstat -p GCC-Print-BW -p GCC-Print-Color
```

Campus-managed queues may require a sign-in or a separate print release step.
If campus IT provides web printing, use the college's portal to submit the job.

### Spotify Connect on home Wi-Fi

On the EndeavourOS setup with NetworkManager, firewalld, and Avahi, assign
the included firewall zone to the home Wi-Fi profile. It adds multicast DNS
to the stock public-zone services so Spotify can discover speakers on the
same network. The setting follows the saved Wi-Fi profile.

From the dotfiles directory, replace `HOME_WIFI_PROFILE` with the connection
name shown by `nmcli -f NAME,TYPE connection show --active`:

```bash
sudo systemctl enable --now avahi-daemon.service
sudo firewall-cmd --permanent --new-zone-from-file="$PWD/etc/firewalld/zones/spotify-lan.xml"
sudo firewall-cmd --reload
sudo nmcli connection modify id "HOME_WIFI_PROFILE" connection.zone spotify-lan
```

Import the zone once per machine. Check the active zone with
`firewall-cmd --get-active-zones` and reconnect to the home Wi-Fi if the
profile is still shown under its old zone. Run
`avahi-browse -rt _spotify-connect._tcp` to check speaker discovery, then
open the device picker in Spotify. To restore the default zone for the
profile, set `connection.zone` to an empty string.

### Terminal appearance

Kitty uses Space Mono (provided by the desktop group's
`ttf-google-fonts-typewolf` package), rounded tabs, and 90% background opacity.
Starship uses ANSI palette colors so it follows the terminal's Material You colors.
Config sync installs both configurations and removes the legacy AGS palette loader
from the bundled Fish config.

Enable Kitty theming in DMS to generate `~/.config/kitty/dank-theme.conf` and
`dank-tabs.conf`. Kitty loads these when present, with a bundled Material You
fallback before the first generation. Sync preserves DMS-generated files; opacity
and tab shape stay controlled by `kitty.conf`. Open a new terminal after syncing.
Config-only sync assumes the desktop fonts and terminal tools are already installed.

### Sync between laptops

Commit and push intended shared edits from one laptop, then on the other:

```bash
git pull --ff-only
./install.sh configs
```

The `configs` command applies the detected display profile and configures
installed software. To choose another profile, run `./install.sh` and select
the device and **Sync configuration only**.

The installer links `~/.config/hypr/dms` to `.config/hypr/dms` in the checkout.
When DMS saves a Hyprland setting, its Lua file is updated directly in the
checkout. Review those edits with `git diff -- .config/hypr/dms` and commit the
ones you want to share. Display changes go to the Git-ignored `outputs.lua`,
so each laptop should use its own checkout. Full setup and configuration sync
seed that file from the device profile or the automatic display settings.

On first sync, the checkout supplies shared files that exist in both places.
The previous live directory is backed up, and files present only in the live
directory are carried forward. Review any live edits you want to keep before
syncing, including local changes to `hyprland.lua`, which is installed by copy.

The centered resize handle fades in when you hover or touch near the app’s top edge
and fades out when the interaction ends. Click the handle with the primary mouse
button or hold it with a finger for 650 ms. The handle
expands and brightens, a rounded app bar rises from behind the window, the window preview shrinks to 75% of its original size,
and a system bar slides down. The handle and bars follow the DMS color palette.

On the built-in display in tablet mode, the bar shows **Float**, **Maximize**, and
**Minimize**. A floating window also shows **Pin**. Hold and drag the preview onto
an action, or hold and release the handle to open the bar and tap a button.
Release the preview away from a button to return it to its original size and
position.

The desktop bar offers **Fullscreen**, **Pin**, and **Maximize**. Drag the
preview onto a button and release to apply it. With the mouse, you can
drag from the initial press or click first and grab the preview afterward. Pin
toggles whether a floating window stays visible across workspaces. Drop elsewhere
after dragging to move the window as floating. Click outside the preview to
dismiss mouse resize mode, or lift your finger without dragging to dismiss touch
resize mode. An idle mouse preview closes after five seconds. Dismissing the
preview animates it back to the window’s original size and layout. The drop
buttons outline the window’s current state, and **Pinned** shows an unpin icon.

The desktop disables Hyprland group bars and Qt's Wayland window decorations.
Headers drawn as part of an app's own interface depend on that app's settings.

Hold the mouse pointer or a finger still near a window corner or the center of
the left or right side for 650 ms to reveal its inset resize handle. Moving before the handle
appears restarts the hold. Drag with the primary mouse button or with a finger to
resize the window as floating. Multiple touch contacts can hold different handles.
Maximized windows also support resizing. The pacman hook rebuilds the registered
resize plugin against the installed Hyprland version.

Both laptops use the DMS preferences in
`.config/dms/config.d/00-shared.json`. The installer links that directory from
the checkout and backs up a previous drop-in directory so its overrides do not
mask the shared settings. The file contains the Surface’s bar, dock, launcher,
theme, and widget preferences. The Surface tablet widget and hardware-specific
power settings stay in local DMS settings. Display resolution and scaling are
applied separately through the selected Hyprland display profile.

After syncing an active session, run `hyprctl reload` and `dms restart`.
DMS saves edits to shared keys back to the drop-in. Review those changes before
committing. Settings outside the drop-in stay in the local `settings.json`.

The installer copies other configurations and retains unrelated files.
Replaced files and symlinks are backed up under
`${XDG_STATE_HOME:-~/.local/state}/dotfiles/backups`; the location is printed.
`./install.sh configs --dry-run` previews the configuration sync. Config paths respect `XDG_CONFIG_HOME` and
`XDG_DATA_HOME`. Selected wallpapers go to
`${XDG_DATA_HOME:-~/.local/share}/backgrounds/Tempora`. Keyd's previous system
configuration is backed up separately. Restart affected apps or log in again;
the script does not reload the live Hyprland session automatically.

### MuseScore and Dragonfly

Quit MuseScore before installing or syncing. The installer merges only its
bundled audio keys into `MuseScore/MuseScore4.ini`, keeping your scores, other
preferences and MIDI settings. It selects **ALSA → pulse**, routed through
`alsa-plugins` to `pipewire-pulse`. This avoids the default ALSA/PipeWire device
reopen that hung on the HP. Both bridges are installed automatically.

The `~/.local/bin/mscore` wrapper uses `/usr/bin/mscore` from the installed
`musescore-bin` package. `install-musescore.sh` has been removed. The wrapper
no longer uses the private `~/.local/share/musescore-official` download; any
previous copy remains on disk but is unused. The Arch repository `musescore`
build may lack VST3 hosting, so shared setup uses the package-managed official
binary instead. Fish adds `~/.local/bin` to PATH for the wrapper and app menu.

In Wayland sessions the wrapper defaults to XWayland (`xcb`) because Dragonfly
editors use X11 windows. Both Qt platform variables are set consistently.
Hyprland uses native pixels for XWayland and publishes X11 DPI based on the
largest active display scale. X11 shares those settings across monitors. GTK
widget scaling on X11 uses whole numbers. To test native Wayland, launch
MuseScore with `MU_QT_QPA_PLATFORM=wayland mscore`.

Full setup backs up the plugin registry, registers all installed Dragonfly VST3
effects with a 30-second limit per effect, and verifies they are enabled.
Registration does not automatically apply reverb to scores. Open Mixer (`F10`),
select **Dragonfly Hall Reverb** in an Audio FX slot or Aux channel, adjust sends,
and save the score. Plugin registration alone does not prove audible playback
or editor compatibility on every machine.

### DMS plugins

Dux Shell 2.2 uses the Dux Qt Runtime and retains the `Quickshell` QML imports
used by the bundled plugins. The Surface touch and autorotation helpers run
on the same runtime through `dms qs`.

Desktop installation restores the pinned revisions of Calculator, Cast, Phone
Connect (DankKDEConnect), Dux Theme Sync, Quick Capture, and Virtual Keyboard
from `packages/dms-plugins.lock.json`. Enable the plugins you want in DMS
Settings → Plugins. The desktop package lists include `cast-helper` from the
AUR for Cast and `ydotool` from Arch Extra for Virtual Keyboard.

Virtual Keyboard also needs the `ydotoold` daemon and access to
`/dev/uinput`. With that access configured, start the Arch user service with
`systemctl --user enable --now ydotool.service`.

### Phone

The setup and desktop installers include the **Phone** DMS plugin. Search for
**Phone** in the DMS launcher. The launcher enables the plugin on first use.

Open KDE Connect on Android while both devices are on the same network. Select
the phone in the DMS panel and click **Pair with phone**. Accept the request in
KDE Connect on Android. Use the same panel to send files, share your clipboard,
or ring the phone. To send a file from Android, choose KDE Connect from the
Android share sheet.

Click **Set up mirroring** and on Android open **Developer options → Wireless
debugging → Pair device with pairing code**. If Phone discovers the pairing
screen, enter just the six-digit code and click **Pair & mirror**. Otherwise,
enter the pairing address shown alongside the code. If automatic connection is
unavailable, Phone asks for the address from the main Wireless debugging
screen. If the computer is already authorized on Android, click **Already
paired?** to go straight to that address. A USB cable and USB debugging also
work.

The mirror slides in from the right and stays visible as you switch workspaces.
Phone turns off the Android display during mirroring while keeping the session
active. If Android is locked when you start, unlock it to use your apps.
Press **Left Alt+Shift+O** in the mirror or use the phone’s power button to
turn the handset display back on. Click or drag to tap or swipe, type with the
desktop keyboard, and hold **Ctrl** while dragging to pinch or rotate. The dot
cursor uses XWayland in the mirror window. Press **Super+Q** while the mirror is
focused, or click **End mirroring** in Phone, to end the session. If the keyboard
layout looks wrong, press **Left Alt+K** in the mirror to open Android’s physical
keyboard settings.

## Sonora on Arch Linux

Run `./install-sonora.sh` from this checkout as your normal user. It downloads
the latest stable release from [Falconbird18/Sonora](https://github.com/Falconbird18/Sonora/releases),
verifies the binary against GitHub's SHA-256 digest, and repackages the official
Debian binary as `sonora-bin` for pacman. No Rust or Node build is needed.

Install prerequisites if needed:

```bash
sudo pacman -S --needed base-devel curl python libarchive
./install-sonora.sh
```

The installer uses makepkg to install runtime dependencies and the package,
with sudo requested when needed. It includes the upstream app menu entry,
icons and license, and selects native Wayland in Wayland sessions for sharp
HiDPI rendering. X11 sessions remain supported.

Rerun the installer to update, or choose a release with
`./install-sonora.sh --tag V1.2.2`. Use `--build-only` to build without installing
(runtime dependencies must already be installed). Packages are saved under
`${XDG_CACHE_HOME:-$HOME/.cache}/sonora-installer`.

The selected release must provide a `.deb` for your architecture and a GitHub
SHA-256 digest. The current V1.2.2 release provides x86_64 binaries only; the
installer also recognizes arm64 releases if those are published later.

Launch with `sonora` or the app menu. Remove with `sudo pacman -Rns sonora-bin`;
your app data is retained.

## Credits
Thanks to [PoSayDone](https://github.com/PoSayDone) for the base ags widget. 

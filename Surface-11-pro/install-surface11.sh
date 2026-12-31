#!/usr/bin/env bash
# Single entry point for the currently supported Intel Surface Pro 11 fixes.
# Run as the logged-in desktop user; individual privileged steps request sudo.
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
fail() { echo "ERROR: $*" >&2; exit 1; }
usage() {
  cat <<'HELP'
Usage: bash install-surface11.sh [install|status|cameras|camera-policy|quality|camera-quality|bluetooth|npu|npu-check|kernel|kernel-build|kernel-cleanup|verify-boot|rotation|touch|power-button|howdy|undo-cameras]
  install       Default: repair Bluetooth/tablet setup; build kernel or cameras.
  status        Show hardware, kernel, Bluetooth, camera and tablet services.
  cameras       Install/repair standard webcams on the patched custom kernel.
  camera-policy Repair duplicate IPU7 camera listings without rebuilding.
  bluetooth     Install/repair Intel PCIe Bluetooth and enable BlueZ at boot.
  npu           Install Intel NPU firmware, userspace driver and compiler, then check.
  npu-check     Verify NPU access and submit a Level Zero test command.
  rotation      Install/repair smooth Hyprland auto-rotation independently.
  touch         Install/repair tablet keyboard, touchscreen navigation and Dux Tablet Home.
  power-button  Tap to toggle the built-in display, hold to open the power menu.
  howdy         Install Howdy and its Dux setup plugin.
  camera-quality [natural|balanced|detail|recording]
                Update only image processing, with live checks and rollback.
  quality       Measure exposure stability/clipping on both shared app routes.
  kernel        Build/install the patched kernel while booted into another kernel.
  kernel-build  Build only, using existing dependencies; no privileged changes.
  kernel-cleanup [--dry-run]
                Keep the Surface and stock Arch kernels on /efi.
  verify-boot   Read-only checks of installed boot files; requires sudo.
  undo-cameras  Remove the webcam bridge, keeping kernel drivers and packages.

Supports only Intel Surface Pro 11 for Business SKU 2103 on Arch-based Linux.
Keep the entire Surface-11-pro folder, including patches/ and helper scripts.
After a kernel change, reboot into the default Surface Pro 11 entry and run
this same command again. It will continue with the camera setup. Never automatically reboots.
HELP
}
mode=${1:-install}
case "$mode" in -h|--help|help) usage; exit 0;; esac
[[ $# -le 1 || ( $# == 2 && ( $mode == camera-quality || ( $mode == kernel-cleanup && $2 == --dry-run ) ) ) ]] ||
  fail 'See --help for command arguments.'
case "$mode" in install|status|cameras|camera-policy|quality|camera-quality|bluetooth|npu|npu-check|kernel|kernel-build|kernel-cleanup|verify-boot|rotation|touch|power-button|howdy|undo-cameras) ;; *) usage >&2; exit 2;; esac
[[ $EUID -ne 0 ]] || fail 'Run as your desktop user, not with sudo before the whole command.'
[[ $(uname -m) == x86_64 ]] || fail 'This is the Intel installer; Snapdragon/ARM models are unsupported.'
vendor=$(cat /sys/class/dmi/id/sys_vendor)
sku=$(cat /sys/class/dmi/id/product_sku)
[[ $vendor == 'Microsoft Corporation' && $sku == Surface_Pro_11th_Edition_With_Intel_For_Business_2103 ]] ||
  fail "Unsupported hardware: $vendor / $sku. Model-specific patches will not be applied."
command -v pacman >/dev/null || fail 'This installer currently supports Arch-based distributions only.'
case "$mode" in
  npu|npu-check) exec bash "$SCRIPT_DIR/npu/setup-npu.sh" "$mode" ;;
esac
command -v systemctl >/dev/null || fail 'systemd is required.'
for helper in \
  camera/set-camera-quality.sh \
  kernel/surface11.config \
  kernel/version.env \
  kernel/maintain-boot.sh \
  kernel/verify-boot.sh \
  bluetooth/setup-bluetooth.sh \
  input/build-touch-observer.sh \
  input/update-hyprland-plugins.sh \
  input/99-linux-dots-hyprland-plugins.hook \
  input/touch-observer.cpp \
  input/touch-effects.py \
  input/touch-effects.qml \
  input/setup-touch.sh \
  input/keyboard/build.sh \
  input/keyboard/wayland-keyboard.cpp \
  input/tabletHome/TabletKeyboard.qml \
  input/setup-power-button.sh \
  input/surface11-power-button.py \
  input/surface11-touch.py \
  input/tabletHome/plugin.json \
  input/tabletHome/TabletHome.qml \
  input/tabletHome/TabletHomeSettings.qml \
  input/tabletHome/TabletOverview.qml \
  input/tabletHome/TabletMinimizeEffect.qml \
  input/tabletHome/tablet-minimize.vert.qsb \
  input/tabletHome/TabletMotion.qml \
  input/tabletHome/TabletBackdrop.qml \
  input/tabletHome/TabletLock.qml \
  input/tabletHome/TabletLockCover.qml \
  input/tabletHome/TabletPowerMenu.qml \
  input/tabletHome/WindowThumbnail.qml \
  input/tabletHome/TabletGlyph.qml \
  input/tabletHome/TabletIconButton.qml \
  input/tabletHome/TabletWidget.qml \
  input/tabletHome/TabletAppTile.qml \
  input/tabletHome/TabletAppGrid.qml \
  input/tabletHome/TabletTileDragArea.qml \
  input/tabletDesktopWeather/plugin.json \
  input/tabletDesktopWeather/Weather.qml \
  input/tabletDesktopWallpaper/plugin.json \
  input/tabletDesktopWallpaper/Wallpaper.qml \
  input/tabletDesktopMedia/plugin.json \
  input/tabletDesktopMedia/Media.qml \
  input/tabletHome/pin.py \
  input/tabletHome/screenshot.py \
  input/tabletHome/HomeButton.qml \
  input/touch.lua \
  input/setup-autorotation.sh \
  input/rotation.lua \
  input/patch-virtual-keyboard.py \
  input/81-surface11-accelerometer.rules \
  input/surface11-autorotate.py \
  input/rotation-transition.qml \
  kernel/build-linux-kernel.sh \
  kernel/apply-kernel-patches.sh \
  kernel/ensure-camera-module.sh \
  camera/setup-system-cameras.sh \
  camera/surface-camera-relay.sh \
  camera/publish-surface-camera.sh \
  camera/check-camera-routing.py \
  camera/check-camera-quality.py \
  camera/build-imx681-ipa.sh \
  camera/surface-camera-ipa-env.sh \
  camera/surface-camera-publisher.c \
  camera/reprobe-front-sensor.sh \
  camera/surface-camera-relay.c \
  camera/check-shared-camera.py \
  camera/loopback-writer.h \
  tests/check-v4l2-buffers.c \
  patches/v4l2loopback-capture-queue.patch \
; do
  [[ -f $SCRIPT_DIR/$helper ]] || fail "Missing $helper; keep the entire installer folder together."
done
while IFS= read -r patch; do
  [[ -s $SCRIPT_DIR/patches/$patch ]] || fail "Missing patches/$patch; keep the entire installer folder together."
done < "$SCRIPT_DIR/patches/series"
# The source pin is shared by builds and validation.
source "$SCRIPT_DIR/kernel/version.env"
target="$KERNEL_VERSION$CUSTOM_SUFFIX"
running=$(uname -r)
echo "Detected: $(cat /sys/class/dmi/id/product_name)"
echo "Running kernel: $running; target: $target"
case "$mode" in
  status)
    echo "Installed target build tree: $(readlink -f "/usr/lib/modules/$target/build" 2>/dev/null || true)"
    echo 'Keep that directory: DKMS uses it for the camera module.'
    bash "$SCRIPT_DIR/bluetooth/setup-bluetooth.sh" check || true
    bash "$SCRIPT_DIR/npu/setup-npu.sh" npu-check || true
    dkms status || true
    for number in 42 43; do
      if [[ -f /sys/class/video4linux/video$number/name ]]; then
        echo "/dev/video$number: $(cat "/sys/class/video4linux/video$number/name")"
      fi
    done
    systemctl --user --no-pager status surface11-cameras.service surface11-autorotate.service surface11-touch.service surface11-power-button.service || true
    ;;
  bluetooth) bash "$SCRIPT_DIR/bluetooth/setup-bluetooth.sh" install ;;
  camera-policy) bash "$SCRIPT_DIR/camera/setup-system-cameras.sh" policy ;;
  kernel-build) bash "$SCRIPT_DIR/kernel/build-linux-kernel.sh" build ;;
  kernel-cleanup) sudo bash "$SCRIPT_DIR/kernel/maintain-boot.sh" "${@:2}" ;;
  verify-boot) sudo bash "$SCRIPT_DIR/kernel/verify-boot.sh" ;;
  touch) bash "$SCRIPT_DIR/input/setup-touch.sh" install ;;
  power-button) bash "$SCRIPT_DIR/input/setup-power-button.sh" ;;
  howdy)
    if ! pacman -Qq howdy >/dev/null 2>&1; then
      # The AUR dlib recipe builds CPU and CUDA packages together by default.
      if ! pacman -Q python-dlib >/dev/null 2>&1; then
        (
          work=$(mktemp -d)
          trap 'rm -rf -- "$work"' EXIT
          git clone --depth 1 https://aur.archlinux.org/python-dlib.git "$work/python-dlib"
          cd "$work/python-dlib"
          grep -qx '_build_cuda=1' PKGBUILD || fail 'The AUR python-dlib recipe changed. Check its CPU-only build option.'
          sed -i 's/^_build_cuda=1$/_build_cuda=0/' PKGBUILD
          makepkg -si --needed
        )
      fi
      if command -v paru >/dev/null; then
        paru -S --needed howdy
      elif command -v yay >/dev/null; then
        yay -S --needed howdy
      else
        fail 'Install paru or yay to install Howdy from the AUR.'
      fi
    fi
    pacman -Qq howdy >/dev/null || fail 'The Howdy package was not installed.'
    if ! pacman -Qq v4l-utils >/dev/null 2>&1; then
      sudo pacman -S --needed v4l-utils
    fi
    bash "$SCRIPT_DIR/input/howdySetup/install.sh"
    ;;
  rotation) bash "$SCRIPT_DIR/input/setup-autorotation.sh" install ;;
  camera-quality) bash "$SCRIPT_DIR/camera/set-camera-quality.sh" "${2:-natural}" ;;
  quality) bash "$SCRIPT_DIR/camera/setup-system-cameras.sh" quality ;;
  undo-cameras) bash "$SCRIPT_DIR/camera/setup-system-cameras.sh" undo ;;
  install|cameras|kernel)
    if [[ $mode == install ]]; then
      bash "$SCRIPT_DIR/bluetooth/setup-bluetooth.sh" install
      bash "$SCRIPT_DIR/input/setup-autorotation.sh" install
      bash "$SCRIPT_DIR/input/setup-touch.sh" install
      bash "$SCRIPT_DIR/input/setup-power-button.sh"
    fi
    if [[ $mode == kernel || ( $mode == install && $running != "$target" ) ]]; then
      [[ $running != "$target" ]] || fail 'Boot another kernel before rebuilding the same release.'
      mountpoint -q /efi || fail 'Mount your systemd-boot EFI partition at /efi before building.'
      sudo test -d /efi/loader || fail 'The current installer requires systemd-boot at /efi.'
      sudo pacman -S --needed linux-firmware sof-firmware alsa-ucm-conf alsa-utils
      bash "$SCRIPT_DIR/kernel/build-linux-kernel.sh"
      echo
      echo "Kernel installed. Reboot into the default $CUSTOM_BOOT_TITLE entry ($target)."
      printf 'Then run the SAME installer again: bash %q install\n' "$SCRIPT_DIR/install-surface11.sh"
      echo 'Camera compatibility setup is still pending until after that reboot.'
      exit 0
    fi
    if [[ $mode == install ]]; then
      sudo bash "$SCRIPT_DIR/kernel/maintain-boot.sh"
    fi
    [[ $running == *"$CUSTOM_SUFFIX" ]] || fail "Boot a Surface11 camera kernel first, or run install to build $target."
    modinfo imx681 >/dev/null || fail 'The IMX681 sensor module is missing from this custom kernel.'
    echo 'Fully quit camera apps and Discord from its tray menu before continuing.'
    sudo pacman -S --needed linux-firmware sof-firmware alsa-ucm-conf alsa-utils
    bash "$SCRIPT_DIR/camera/setup-system-cameras.sh" install
    bash "$SCRIPT_DIR/camera/setup-system-cameras.sh" check
    echo 'Camera checks passed. Test Surface Front Camera and Surface Rear Camera using normal app launchers.'
    echo 'App behavior, audio, reboot/reopen and image quality still need checking on each machine.'
    ;;
esac

#!/usr/bin/env bash
# Set the Surface boot default and retire obsolete manually installed Surface kernels.
set -euo pipefail
shopt -s nullglob
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/version.env"
target="$KERNEL_VERSION$CUSTOM_SUFFIX"
running=$(uname -r)
esp=/efi
entries="$esp/loader/entries"
target_entry="$entries/$target.conf"
fail() { echo "ERROR: $*" >&2; exit 1; }

[[ $EUID == 0 ]] || fail 'Kernel maintenance requires sudo.'
mountpoint -q "$esp" && [[ -d $entries ]] || fail 'Mount the systemd-boot ESP at /efi.'
exec 9>/run/lock/surface11-kernel-maintenance.lock
flock 9

entry_is_bootable() {
    local entry=$1 image=$2 initrd
    local -a initrds
    [[ -s $image && -s $entry ]] || return 1
    [[ $(awk '$1 == "linux" { print $2 }' "$entry") == "${image#"$esp"}" ]] || return 1
    mapfile -t initrds < <(awk '$1 == "initrd" { print $2 }' "$entry")
    (( ${#initrds[@]} > 0 )) || return 1
    for initrd in "${initrds[@]}"; do
        [[ $initrd == /* && -s $esp$initrd ]] || return 1
    done
}

entry_is_bootable "$target_entry" "$esp/vmlinuz-linux-$target" ||
    fail "The installed $target boot entry is incomplete."
[[ -s /usr/lib/modules/$target/modules.dep ]] || fail "Missing modules for $target."

# The package's current image must have a usable loader entry before cleanup.
base_image=
for image in /usr/lib/modules/*/vmlinuz; do
    if [[ $(pacman -Qqo "$image" 2>/dev/null) == linux ]]; then
        base_image=$image
        break
    fi
done
[[ -n $base_image ]] || fail 'Install the stock Arch linux package first.'
base_entry=
for entry in "$entries"/*.conf; do
    image=$(awk '$1 == "linux" { print $2 }' "$entry")
    if [[ $image == /* ]] && entry_is_bootable "$entry" "$esp$image" &&
        cmp -s "$base_image" "$esp$image"; then
        base_entry=$entry
        break
    fi
done
[[ -n $base_entry ]] || fail 'No complete systemd-boot entry for the installed Arch linux image.'

sed -i -E "s/^title[[:space:]].*/title   $CUSTOM_BOOT_TITLE/" "$target_entry"
bootctl --esp-path="$esp" set-default "${target_entry##*/}"

# Retire only the release families produced by this installer. A running old
# release stays available until the installer is rerun after the reboot.
for modules in /usr/lib/modules/*-surface11-{camera1,custom}; do
    release=${modules##*/}
    [[ $release =~ ^[0-9]+\.[0-9]+\.[0-9]+-surface11-(camera1|custom)$ ]] || continue
    [[ $release != "$target" && ! -e $modules/pkgbase && ! -L $modules ]] || continue
    if [[ $release == "$running" ]]; then
        echo "Keeping running kernel $release until after reboot. Rerun install or kernel-cleanup then."
        continue
    fi

    if command -v dkms >/dev/null; then
        registrations=$(dkms status -k "$release")
        while IFS=, read -r module_version kernel arch_status; do
            [[ $kernel == " $release" && $module_version == */* ]] || continue
            arch=${arch_status# }
            dkms remove "$module_version" -k "$release/${arch%%:*}"
        done <<< "$registrations"
    fi

    # Older installers used a fixed entry ID. Identify it by its kernel image.
    for entry in "$entries/$release.conf" "$entries"/surface11-*.conf; do
        [[ -f $entry ]] || continue
        image=$(awk '$1 == "linux" { print $2 }' "$entry")
        case "$image" in
            "/vmlinuz-linux-$release"|"/vmlinuz-$release") rm -- "$entry" ;;
        esac
    done
    rm -f -- "$esp"/{vmlinuz-,initramfs-,System.map-,config-}{linux-,}"$release" \
        "$esp"/initramfs-{linux-,}"$release".img
    rm -rf -- "$modules"
    echo "Removed obsolete Surface kernel $release."
done
echo "Default: $CUSTOM_BOOT_TITLE. Stock Arch fallback: ${base_entry##*/}."

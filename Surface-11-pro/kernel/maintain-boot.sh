#!/usr/bin/env bash
# Keep the pinned Surface kernel and one stock Arch kernel on the systemd-boot ESP.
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
mode=${1:-apply}
[[ $# -le 1 && ( $mode == apply || $mode == --dry-run || $mode == --pacman-hook ) ]] ||
    fail 'Usage: maintain-boot.sh [--dry-run]'

[[ $EUID == 0 ]] || fail 'Kernel maintenance requires sudo.'
mountpoint -q "$esp" && [[ -d $entries ]] || fail 'Mount the systemd-boot ESP at /efi.'
exec 9>/run/lock/surface11-kernel-maintenance.lock
flock 9

esp_path() {
    [[ $1 == /* && $1 != *//* && /${1#/}/ != */../* && /${1#/}/ != */./* ]]
}

entry_is_bootable() {
    local entry=$1 image=$2 initrd
    local -a initrds
    [[ -f $image && -s $image && -s $entry ]] || return 1
    [[ $(awk '$1 == "linux" { print $2 }' "$entry") == "${image#"$esp"}" ]] || return 1
    mapfile -t initrds < <(awk '$1 == "initrd" { print $2 }' "$entry")
    (( ${#initrds[@]} > 0 )) || return 1
    for initrd in "${initrds[@]}"; do
        esp_path "$initrd" && [[ -f $esp$initrd && -s $esp$initrd ]] || return 1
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
    if esp_path "$image" && entry_is_bootable "$entry" "$esp$image" &&
        cmp -s "$base_image" "$esp$image"; then
        base_entry=$entry
        # Prefer the regular Arch entry if dracut also generated a fallback entry.
        [[ ${entry##*/} == *-fallback.conf || ${entry##*/} == *-fallback+*.conf ]] || break
    fi
done
[[ -n $base_entry ]] || fail 'No complete systemd-boot entry for the installed Arch linux image.'

declare -A keep_assets=() obsolete_assets=() kernel_dirs=()
obsolete_entries=()
for entry in "$entries"/*.conf; do
    if [[ $entry == "$target_entry" || $entry == "$base_entry" ]] ||
        ! awk '$1 == "linux" || ($1 == "efi" && tolower($2) ~ /^\/efi\/linux\//) { found = 1 } END { exit !found }' "$entry"; then
        while read -r path; do
            if esp_path "$path"; then keep_assets["${path,,}"]=1; fi
        done < <(awk '$1 ~ /^(linux|initrd|efi|devicetree|devicetree-overlay)$/ { for (i = 2; i <= NF; i++) print $i }' "$entry")
        continue
    fi
    obsolete_entries+=("$entry")
    while read -r path; do
        esp_path "$path" || continue
        case "${path,,}" in
            /efi/linux/*) ;;
            /efi/*) continue ;;
            /intel-ucode.img|/amd-ucode.img) continue ;;
        esac
        obsolete_assets["$esp$path"]=1
    done < <(awk '$1 == "linux" || $1 == "initrd" || $1 == "efi" { print $2 }' "$entry")
done

# Also find orphaned images from manual builds, kernel-install, and type #2 entries.
for asset in "$esp"/{vmlinuz*,initramfs*,initrd*,System.map-*,config-linux*,config-[0-9]*} \
    "$esp"/EFI/Linux/*.[eE][fF][iI]; do
    if [[ -f $asset ]]; then obsolete_assets["$asset"]=1; fi
done
for asset in "$esp"/*/*/{linux,vmlinuz,initrd,initrd-*}; do
    [[ -f $asset ]] || continue
    dir=${asset%/*}
    # kernel-install stores these under /<entry-token>/<kernel-release>/.
    [[ ${dir##*/} =~ ^[0-9]+\.[0-9]+([.-]|$) ]] || continue
    kernel_dirs["$dir"]=1
done
for dir in "${!kernel_dirs[@]}"; do
    for asset in "$dir"/{linux,vmlinuz,initrd*,microcode*}; do
        if [[ -f $asset ]]; then obsolete_assets["$asset"]=1; fi
    done
done
for asset in "$esp"/{System.map-,config-}{linux-,}"$target"; do
    path=${asset#"$esp"}
    keep_assets["${path,,}"]=1
done

if [[ $mode == apply ]]; then
    sed -i -E "s/^title[[:space:]].*/title   $CUSTOM_BOOT_TITLE/" "$target_entry"
    bootctl --esp-path="$esp" set-default "${target_entry##*/}"
fi
remove() {
    local option=$1 path=$2
    if [[ $mode == --dry-run ]]; then
        printf 'Would remove %s\n' "$path"
    else
        rm "$option" -- "$path"
        printf 'Removed %s\n' "$path"
    fi
}
for entry in "${obsolete_entries[@]}"; do
    remove -f "$entry"
done
for asset in "${!obsolete_assets[@]}"; do
    path=${asset#"$esp"}
    [[ -z ${keep_assets["${path,,}"]+x} && -f $asset ]] || continue
    remove -f "$asset"
done
for dir in "$esp"/surface11-backups/*; do
    [[ -d $dir && ${dir##*/} =~ ^[0-9]{8}-[0-9]{6}$ ]] || continue
    remove -r "$dir"
done
if [[ $mode != --dry-run ]]; then
    for dir in "${!kernel_dirs[@]}" "$esp/surface11-backups"; do
        rmdir --ignore-fail-on-non-empty -- "$dir" 2>/dev/null || true
    done
fi
printf 'Retained Linux entries: %s and %s\n' "${target_entry##*/}" "${base_entry##*/}"
df -h "$esp"
[[ $mode == apply ]] || exit 0

# Keep a running release's modules available until the next reboot.
for modules in /usr/lib/modules/*-surface11-{camera1,custom}; do
    release=${modules##*/}
    [[ $release =~ ^[0-9]+\.[0-9]+\.[0-9]+-surface11-(camera1|custom)$ ]] || continue
    [[ $release != "$target" && ! -e $modules/pkgbase && ! -L $modules ]] || continue
    if [[ $release == "$running" ]]; then
        echo "Keeping modules for running kernel $release. Rerun kernel-cleanup after reboot to remove them."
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

    rm -rf -- "$modules"
    echo "Removed obsolete Surface kernel $release."
done

# Run after the distribution's 90-kernel-install.hook using a root-owned copy.
installed=/usr/local/lib/surface11-kernel
install -Dm755 "$SCRIPT_DIR/maintain-boot.sh" "$installed/maintain-boot.sh"
install -Dm644 "$SCRIPT_DIR/version.env" "$installed/version.env"
install -d -m755 /etc/pacman.d/hooks
install -m644 /dev/stdin /etc/pacman.d/hooks/99-surface11-kernel-cleanup.hook <<'EOF'
[Trigger]
Type = Path
Operation = Install
Operation = Upgrade
Operation = Remove
Target = usr/lib/dracut/*
Target = usr/lib/firmware/*
Target = usr/src/*/dkms.conf
Target = usr/lib/modules/*/updates/*
Target = usr/lib/modules/*/extra/*
Target = usr/lib/modules/*/extramodules/*
Target = usr/lib/systemd/systemd
Target = usr/bin/cryptsetup
Target = usr/bin/lvm

[Trigger]
Type = Path
Operation = Install
Operation = Upgrade
Target = usr/lib/modules/*/vmlinuz

[Action]
Description = Keeping the Surface kernel and the current stock Arch fallback...
When = PostTransaction
Exec = /usr/local/lib/surface11-kernel/maintain-boot.sh --pacman-hook
EOF
echo "Default: $CUSTOM_BOOT_TITLE. Stock Arch fallback: ${base_entry##*/}."

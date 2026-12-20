detect_device_profile() {
    local model
    model=$(cat /sys/class/dmi/id/product_name 2>/dev/null || true)
    case "$model" in
        *Surface*Pro*11*) printf '%s\n' surface ;;
        *HP*Pavilion*15*) printf '%s\n' hp ;;
        *) printf '%s\n' auto ;;
    esac
}

detect_graphics_packages() {
    local device vendor class
    local -A packages=()
    for device in "$1"/*; do
        [[ -r $device/class && -r $device/vendor ]] || continue
        read -r class < "$device/class" || continue
        [[ $class == 0x03* ]] || continue
        read -r vendor < "$device/vendor" || continue
        case "$vendor" in
            0x8086) packages[mesa]=1; packages[vulkan-intel]=1 ;;
            0x1002) packages[mesa]=1; packages[vulkan-radeon]=1 ;;
        esac
    done
    if ((${#packages[@]})); then printf 'driver %s\n' "${!packages[@]}" | sort; fi
}

is_host_package() {
    case "$1" in
        base|linux|linux-*|grub|grub-*|limine|refind|efibootmgr|efitools|        amd-ucode|intel-ucode|dracut|mkinitcpio|mkinitcpio-*|booster|kernel-install-*|        nvidia|nvidia-open|*-dkms|systemd|systemd-*|cryptsetup|device-mapper|lvm2|mdadm|dmraid|        btrfs-progs|e2fsprogs|f2fs-tools|jfsutils|nilfs-utils|xfsprogs|dosfstools|sudo)
            return 0 ;;
        *) return 1 ;;
    esac
}

recommended_microcode() {
    local key value
    while IFS=: read -r key value; do
        if [[ $key != vendor_id* ]]; then continue; fi
        case "$value" in
            *AuthenticAMD*) printf '%s
' amd-ucode ;;
            *GenuineIntel*) printf '%s
' intel-ucode ;;
        esac
        return
    done < /proc/cpuinfo
}

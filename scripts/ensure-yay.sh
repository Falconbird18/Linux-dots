# Called after selecting a package-installing mode, before installing its targets.
ensure_yay() {
    local preview=$1
    if command -v yay >/dev/null; then return; fi
    command -v pacman >/dev/null || { echo 'Package setup requires pacman.' >&2; return 1; }

    if pacman -Si -- yay >/dev/null 2>&1; then
        if $preview; then
            echo 'Would install the yay prerequisite from the configured repositories.'
            return
        fi
        sudo pacman -S --needed --noconfirm -- yay || return
    else
        if $preview; then
            echo 'Would install git and base-devel as needed and build the yay prerequisite from the AUR.'
            return
        fi
        if ((EUID == 0)); then
            echo 'Run as your normal user to build yay from the AUR.' >&2
            return 1
        fi
        sudo pacman -S --needed --noconfirm -- git base-devel || return
        (
            build_dir=$(mktemp -d) || exit 1
            trap 'rm -rf -- "$build_dir"' EXIT
            git clone --depth 1 https://aur.archlinux.org/yay.git "$build_dir/yay" || exit 1
            cd -- "$build_dir/yay" || exit 1
            makepkg --syncdeps --install --needed --noconfirm
        ) || return
    fi
    command -v yay >/dev/null || { echo 'yay is still unavailable after installation.' >&2; return 1; }
}

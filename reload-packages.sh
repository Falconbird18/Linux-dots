#!/usr/bin/env bash
set -euo pipefail

repo_dir=$(cd -- "$(dirname -- "$0")" && pwd)
manifest=$repo_dir/packages.conf
dry_run=false
force=false
usage() {
    echo 'Usage: ./reload-packages.sh [--dry-run] [--force] [--config FILE]'
    echo '  --force    Upgrade the system with pacman dependency checks disabled.'
}

while (($#)); do
    case "$1" in
        --dry-run) dry_run=true ;;
        --force) force=true ;;
        --config)
            if (($# < 2)); then usage >&2; exit 2; fi
            manifest=$2
            shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

run() {
    if $dry_run; then
        printf 'Would run'
        printf ' %q' "$@"
        printf '\n'
    else
        "$@"
    fi
}

os_id=$(
    unset ID
    if [[ -r /etc/os-release ]]; then
        source /etc/os-release
    elif [[ -r /usr/lib/os-release ]]; then
        source /usr/lib/os-release
    fi
    printf '%s' "${ID:-}"
)

command -v pacman >/dev/null || { echo 'This command requires pacman.' >&2; exit 1; }
installed_packages=$(pacman -Qq)
declare -A installed=()
while read -r package; do
    if [[ -n $package ]]; then installed[$package]=1; fi
done <<< "$installed_packages"
declare -a native=() foreign=() flatpaks=()
wants_local_vst3_host=false
wants_dragonfly=false
line_number=0
while read -r kind name remote ref extra || [[ -n $kind ]]; do
    ((line_number += 1))
    case "$kind" in
        ''|\#*) continue ;;
        repo|endeavouros|foreign)
            if [[ $name =~ ^[a-zA-Z0-9@_+.][a-zA-Z0-9@_+.-]*$ && -z $remote ]]; then
                if [[ $kind == endeavouros ]]; then
                    if [[ $os_id == endeavouros && ! ${installed[$name]+present} ]]; then
                        native+=("endeavouros/$name")
                    fi
                    continue
                fi
                if [[ $kind == foreign && $name == musescore-vst3-host ]]; then
                    wants_local_vst3_host=true
                fi
                if [[ $kind == repo && $name == dragonfly-reverb-vst3 ]]; then
                    wants_dragonfly=true
                elif [[ ! ${installed[$name]+present} ]]; then
                    if [[ $kind == repo ]]; then native+=("$name"); else foreign+=("$name"); fi
                fi
                continue
            fi ;;
        flatpak)
            if [[ $name =~ ^(user|system)$ && $remote =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ &&
                  $ref =~ ^[a-zA-Z0-9_.-]+(/[a-zA-Z0-9_]*/[a-zA-Z0-9_.-]+)?$ &&
                  $ref != -* && -z $extra ]]; then
                if ! flatpak info "--$name" "$ref" >/dev/null 2>&1; then
                    flatpaks+=("$name $remote $ref")
                fi
                continue
            fi ;;
    esac
    printf '%s:%s: invalid package entry\n' "$manifest" "$line_number" >&2
    exit 2
done < "$manifest"

if $wants_dragonfly && ! $wants_local_vst3_host && [[ ! ${installed[dragonfly-reverb-vst3]+present} ]]; then
    native+=(dragonfly-reverb-vst3)
fi
printf 'Package changes requested by %s\n' "$manifest"
if $force; then
    echo '  Refresh repository databases and upgrade the whole system.'
    echo '  Warning: pacman will skip all dependency checks. Reviewing removals is especially important because they can leave installed software unusable.'
fi
if ((${#native[@]})); then
    printf '  Install repository package %s\n' "${native[@]}"
fi
if $wants_dragonfly && $wants_local_vst3_host && [[ ! ${installed[dragonfly-reverb-vst3]+present} ]]; then
    echo '  Install repository package dragonfly-reverb-vst3 after its MuseScore provider.'
fi
if ((${#foreign[@]})); then
    printf '  Install foreign package %s\n' "${foreign[@]}"
fi
if ((${#flatpaks[@]})); then
    printf '  Install Flatpak %s\n' "${flatpaks[@]}"
fi
if ! $force && ((${#native[@]} + ${#foreign[@]} + ${#flatpaks[@]} == 0)) &&
    { ! $wants_dragonfly || [[ ${installed[dragonfly-reverb-vst3]+present} ]]; }; then
    echo '  All requested packages are already installed.'
fi

pacman_operation=-S
pacman_dependency_options=()
if $force; then
    pacman_operation=-Syyu
    pacman_dependency_options=(-dd)
fi
if $force || ((${#native[@]})); then
    if ! run sudo pacman "$pacman_operation" "${pacman_dependency_options[@]}" --needed -- "${native[@]}"; then
        if ! $force; then
            echo 'If pacman reported a version conflict, a full system upgrade may resolve it. See --help for the force option and its effect on dependency checks.' >&2
        fi
        exit 1
    fi
fi

failed=0
for package in "${foreign[@]}"; do
    if pacman -Qq "$package" >/dev/null 2>&1; then continue; fi
    case "$package" in
        sonora-bin)
            run "$repo_dir/install-sonora.sh" || failed=1 ;;
        musescore-vst3-host)
            if $dry_run; then
                echo 'Would build packages/musescore-vst3-host/PKGBUILD'
            elif ! (
                build_dir=$(mktemp -d) || exit 1
                trap 'rm -r -- "$build_dir"' EXIT
                cp -- "$repo_dir/packages/musescore-vst3-host/PKGBUILD" "$build_dir/" || exit 1
                cd -- "$build_dir" || exit 1
                makepkg --syncdeps --install
            ); then
                failed=1
            fi ;;
        *)
            if command -v yay >/dev/null; then
                run yay -S --needed -- "$package" || failed=1
            elif command -v paru >/dev/null; then
                run paru -S --needed -- "$package" || failed=1
            elif $dry_run; then
                run yay -S --needed -- "$package"
            else
                printf 'Missing %s. Install an AUR helper or supply the original package.\n' "$package" >&2
                failed=1
            fi ;;
    esac
done

# Install the selected VST3 provider before pacman resolves the reverb's dependency.
if $wants_dragonfly && $wants_local_vst3_host && [[ ! ${installed[dragonfly-reverb-vst3]+present} ]]; then
    if $dry_run || pacman -Qq musescore-vst3-host >/dev/null 2>&1; then
        run sudo pacman -S "${pacman_dependency_options[@]}" --needed -- dragonfly-reverb-vst3 || failed=1
    else
        echo 'Install musescore-vst3-host before reloading Dragonfly Reverb.' >&2
        failed=1
    fi
fi

for entry in "${flatpaks[@]}"; do
    read -r scope remote ref <<< "$entry"
    if flatpak info "--$scope" "$ref" >/dev/null 2>&1; then continue; fi
    if [[ $remote == flathub ]]; then
        run flatpak remote-add "--$scope" --if-not-exists flathub \
            https://flathub.org/repo/flathub.flatpakrepo || { failed=1; continue; }
    fi
    run flatpak install "--$scope" "$remote" "$ref" || failed=1
done

if ((failed)); then
    echo 'Some entries could not be installed. Check the errors above and rerun after resolving them.' >&2
fi
exit "$failed"

#!/usr/bin/env bash
set -euo pipefail

repo_dir=$(cd -- "$(dirname -- "$0")" && pwd)
manifest=$repo_dir/packages.conf
dry_run=false
force=false
check=false
usage() {
    echo 'Usage: ./reload-packages.sh [--dry-run | --check] [--force] [--config FILE]'
    echo 'Sync packages and remove unlisted explicit packages and Flatpak apps.'
    echo '  --check    Verify the installed selections without making changes.'
    echo '  --force    Upgrade the system with pacman dependency checks disabled.'
}

while (($#)); do
    case "$1" in
        --dry-run) dry_run=true ;;
        --check) check=true ;;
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
declare -A desired_packages=() local_packages=() remote_urls=()
declare -a native=() foreign=() flatpaks=() desired_flatpaks=() local_flatpaks=()
declare -a declared_remotes=() missing_remotes=()
wants_local_vst3_host=false
wants_dragonfly=false
line_number=0
while read -r kind name remote ref extra || [[ -n $kind ]]; do
    ((line_number += 1))
    case "$kind" in
        ''|\#*) continue ;;
        repo|endeavouros|foreign|local)
            if [[ $name =~ ^[a-zA-Z0-9@_+.][a-zA-Z0-9@_+.-]*$ && -z $remote ]]; then
                if [[ $kind == local ]]; then
                    local_packages[$name]=1
                    continue
                fi
                if [[ $kind == endeavouros ]]; then
                    if [[ $os_id == endeavouros ]]; then
                        desired_packages[$name]=1
                        if [[ ! ${installed[$name]+present} ]]; then native+=("endeavouros/$name"); fi
                    fi
                    continue
                fi
                desired_packages[$name]=1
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
        flatpak-remote)
            if [[ $name =~ ^(user|system)$ && $remote =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ &&
                  $ref =~ ^https://[^[:space:]]+\.flatpakrepo$ && -z $extra &&
                  ! ${remote_urls["$name/$remote"]+present} ]]; then
                remote_urls["$name/$remote"]=$ref
                declared_remotes+=("$name $remote $ref")
                continue
            fi ;;
        flatpak|local-flatpak)
            # Local entries omit the remote. Both forms use the same app ref syntax.
            if [[ $kind == local-flatpak && -z $ref ]]; then
                ref=$remote
                remote=
            fi
            if [[ $name =~ ^(user|system)$ &&
                  $ref =~ ^[a-zA-Z0-9_.-]+(/[a-zA-Z0-9_]*/[a-zA-Z0-9_.-]+)?$ &&
                  $ref != -* && -z $extra ]]; then
                if [[ $kind == local-flatpak && -z $remote ]]; then
                    local_flatpaks+=("$kind $name $ref")
                    continue
                elif [[ $kind == flatpak && $remote =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]]; then
                    desired_flatpaks+=("$kind $name $ref")
                    if ! flatpak info "--$name" "$ref" >/dev/null 2>&1; then
                        flatpaks+=("$name $remote $ref")
                    fi
                    continue
                fi
            fi ;;
    esac
    printf '%s:%s: invalid package entry\n' "$manifest" "$line_number" >&2
    exit 2
done < "$manifest"

# Recompute the removal plan after installing, so new dependencies are protected.
plan_removals() {
    local phase=$1 explicit package entry kind scope ref full_ref apps
    local -a candidates=()
    local -A keep_flatpaks=() explicit_names=()
    package_removals=()
    mark_explicit=()
    mark_dependency=()
    user_flatpak_removals=()
    system_flatpak_removals=()

    if [[ $phase == apply ]] && ((${#desired_packages[@]})); then
        if ! pacman -Qq -- "${!desired_packages[@]}" >/dev/null; then
            echo 'Some manifest packages are missing. No removals were attempted.' >&2
            return 1
        fi
    fi
    explicit=$(pacman -Qeq)
    while read -r package; do
        if [[ -z $package ]]; then continue; fi
        explicit_names[$package]=1
        if [[ ! ${desired_packages[$package]+present} && ! ${local_packages[$package]+present} ]]; then
            candidates+=("$package")
        fi
    done <<< "$explicit"
    for package in "${!desired_packages[@]}"; do
        if [[ ! ${explicit_names[$package]+present} ]] &&
            { [[ $phase != preview ]] || [[ ${installed[$package]+present} ]]; }; then
            mark_explicit+=("$package")
        fi
    done
    if ((${#candidates[@]})); then
        mark_dependency=("${candidates[@]}")
    fi
    if ((${#candidates[@]})); then
        # -Ru excludes targets required by installed packages outside the transaction.
        local removable
        removable=$(pacman -Ru --print --print-format '%n' -- "${candidates[@]}")
        if [[ -n $removable ]]; then
            mapfile -t package_removals <<< "$removable"
            local -A removable_names=()
            for package in "${package_removals[@]}"; do removable_names[$package]=1; done
            mark_dependency=()
            for package in "${candidates[@]}"; do
                if [[ ! ${removable_names[$package]+present} ]]; then mark_dependency+=("$package"); fi
            done
        fi
    fi

    if ! command -v flatpak >/dev/null; then
        if [[ $phase == apply ]] && ((${#desired_flatpaks[@]})); then
            echo 'Flatpak is unavailable. The manifest’s apps could not be verified.' >&2
            return 1
        fi
        return 0
    fi
    for entry in "${desired_flatpaks[@]}" "${local_flatpaks[@]}"; do
        read -r kind scope ref <<< "$entry"
        if full_ref=$(flatpak info "--$scope" --show-ref "$ref" 2>/dev/null); then
            keep_flatpaks["$scope $full_ref"]=1
        elif [[ $phase == apply && $kind == flatpak ]]; then
            printf 'Missing Flatpak %s (%s). No removals were attempted.\n' "$ref" "$scope" >&2
            return 1
        fi
    done
    for scope in user system; do
        apps=$(flatpak list "--$scope" --app --columns=ref)
        while read -r ref; do
            if [[ -n $ref && ! ${keep_flatpaks["$scope app/$ref"]+present} ]]; then
                if [[ $scope == user ]]; then
                    user_flatpak_removals+=("app/$ref")
                else
                    system_flatpak_removals+=("app/$ref")
                fi
            fi
        done <<< "$apps"
    done
}

declare -a package_removals=() user_flatpak_removals=() system_flatpak_removals=()
declare -a mark_explicit=() mark_dependency=()

plan_flatpak_remotes() {
    local entry scope remote url names
    local -A configured=()
    missing_remotes=()
    if ((${#declared_remotes[@]} == 0)); then return; fi
    if command -v flatpak >/dev/null; then
        for scope in user system; do
            names=$(flatpak remotes "--$scope" --columns=name)
            while read -r remote; do
                if [[ -n $remote ]]; then configured["$scope/$remote"]=1; fi
            done <<< "$names"
        done
    fi
    for entry in "${declared_remotes[@]}"; do
        read -r scope remote url <<< "$entry"
        if [[ ! ${configured["$scope/$remote"]+present} ]]; then missing_remotes+=("$entry"); fi
    done
}

verify_selections() {
    plan_flatpak_remotes
    if ((${#missing_remotes[@]})); then
        printf 'Missing Flatpak remote: %s\n' "${missing_remotes[@]}" >&2
        return 1
    fi
    plan_removals apply
    if ((${#package_removals[@]} + ${#user_flatpak_removals[@]} + ${#system_flatpak_removals[@]} +
         ${#mark_explicit[@]} + ${#mark_dependency[@]})); then
        echo 'Installed explicitly selected packages or Flatpak apps differ from the manifest.' >&2
        return 1
    fi
    echo 'Explicit pacman packages and Flatpak apps match the manifest for this distribution.'
}

if $check; then
    verify_selections
    exit
fi

plan_removals preview
plan_flatpak_remotes
if $wants_dragonfly && ! $wants_local_vst3_host && [[ ! ${installed[dragonfly-reverb-vst3]+present} ]]; then
    native+=(dragonfly-reverb-vst3)
fi
printf 'Package changes requested by %s\n' "$manifest"
if $force; then
    echo '  Refresh repository databases and upgrade the whole system.'
    echo '  Warning: pacman will skip all dependency checks. This can leave installed software unusable.'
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
if ((${#missing_remotes[@]})); then
    printf '  Add Flatpak remote %s\n' "${missing_remotes[@]}"
fi
if ((${#flatpaks[@]})); then
    printf '  Install Flatpak %s\n' "${flatpaks[@]}"
fi
if ((${#package_removals[@]})); then
    printf '  Removal candidate (pacman): %s\n' "${package_removals[@]}"
fi
if ((${#mark_explicit[@]})); then
    printf '  Mark as explicitly installed: %s\n' "${mark_explicit[@]}"
fi
if ((${#mark_dependency[@]})); then
    printf '  Keep as a required dependency: %s\n' "${mark_dependency[@]}"
fi
if ((${#user_flatpak_removals[@]})); then
    printf '  Removal candidate (user Flatpak): %s\n' "${user_flatpak_removals[@]}"
fi
if ((${#system_flatpak_removals[@]})); then
    printf '  Removal candidate (system Flatpak): %s\n' "${system_flatpak_removals[@]}"
fi
if ! $force && ((${#native[@]} + ${#foreign[@]} + ${#flatpaks[@]} + ${#missing_remotes[@]} == 0)) &&
    { ! $wants_dragonfly || [[ ${installed[dragonfly-reverb-vst3]+present} ]]; }; then
    echo '  All requested packages are already installed.'
fi

# User Flatpaks need no sudo. Run system Flatpak changes via sudo so they
# share the installer’s authentication instead of opening a Polkit prompt.
run_flatpak() {
    local scope=$1
    shift
    if [[ $scope == system ]]; then run sudo flatpak "$@"; else run flatpak "$@"; fi
}

if ! $dry_run; then
    needs_sudo=$force
    if ((${#native[@]} + ${#foreign[@]} + ${#package_removals[@]} +
         ${#mark_explicit[@]} + ${#mark_dependency[@]} + ${#system_flatpak_removals[@]})); then
        needs_sudo=true
    fi
    if $wants_dragonfly && [[ ! ${installed[dragonfly-reverb-vst3]+present} ]]; then needs_sudo=true; fi
    for entry in "${missing_remotes[@]}" "${flatpaks[@]}"; do
        if [[ $entry == 'system '* ]]; then needs_sudo=true; break; fi
    done
    if $needs_sudo; then
        source "$repo_dir/scripts/sudo-session.sh"
        start_sudo_session
    fi
fi

pacman_operation=-S
pacman_dependency_options=()
if $force; then
    pacman_operation=-Syyu
    pacman_dependency_options=(-dd)
fi
if $force || ((${#native[@]})); then
    if ! run sudo pacman "$pacman_operation" "${pacman_dependency_options[@]}" --needed --noconfirm -- "${native[@]}"; then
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
            run "$repo_dir/install-sonora.sh" --noconfirm || failed=1 ;;
        musescore-vst3-host)
            if $dry_run; then
                echo 'Would build packages/musescore-vst3-host/PKGBUILD'
            elif ! (
                build_dir=$(mktemp -d) || exit 1
                trap 'rm -r -- "$build_dir"' EXIT
                cp -- "$repo_dir/packages/musescore-vst3-host/PKGBUILD" "$build_dir/" || exit 1
                cd -- "$build_dir" || exit 1
                makepkg --syncdeps --install --needed --noconfirm
            ); then
                failed=1
            fi ;;
        *)
            if command -v yay >/dev/null; then
                run yay -S --needed --noconfirm -- "$package" || failed=1
            elif command -v paru >/dev/null; then
                run paru -S --needed --noconfirm -- "$package" || failed=1
            elif $dry_run; then
                run yay -S --needed --noconfirm -- "$package"
            else
                printf 'Missing %s. Install an AUR helper or supply the original package.\n' "$package" >&2
                failed=1
            fi ;;
    esac
done

# Install the selected VST3 provider before pacman resolves the reverb's dependency.
if $wants_dragonfly && $wants_local_vst3_host && [[ ! ${installed[dragonfly-reverb-vst3]+present} ]]; then
    if $dry_run || pacman -Qq musescore-vst3-host >/dev/null 2>&1; then
        run sudo pacman -S "${pacman_dependency_options[@]}" --needed --noconfirm -- dragonfly-reverb-vst3 || failed=1
    else
        echo 'Install musescore-vst3-host before reloading Dragonfly Reverb.' >&2
        failed=1
    fi
fi

for entry in "${missing_remotes[@]}"; do
    read -r scope remote url <<< "$entry"
    run_flatpak "$scope" remote-add "--$scope" --if-not-exists "$remote" "$url"
done

for entry in "${flatpaks[@]}"; do
    read -r scope remote ref <<< "$entry"
    if flatpak info "--$scope" "$ref" >/dev/null 2>&1; then continue; fi
    if [[ $remote == flathub && ! ${remote_urls["$scope/$remote"]+present} ]]; then
        run_flatpak "$scope" remote-add "--$scope" --if-not-exists flathub \
            https://flathub.org/repo/flathub.flatpakrepo || { failed=1; continue; }
    fi
    run_flatpak "$scope" install --noninteractive "--$scope" "$remote" "$ref" || failed=1
done

if ((failed)); then
    echo 'Some entries could not be installed. Check the errors above and rerun after resolving them.' >&2
    exit "$failed"
fi
if $dry_run; then exit 0; fi

plan_removals apply
if ((${#package_removals[@]})); then
    sudo pacman -Ru --noconfirm -- "${package_removals[@]}"
fi
if ((${#user_flatpak_removals[@]})); then
    run_flatpak user uninstall --noninteractive --user -- "${user_flatpak_removals[@]}"
fi
if ((${#system_flatpak_removals[@]})); then
    run_flatpak system uninstall --noninteractive --system -- "${system_flatpak_removals[@]}"
fi

# Verify removals before changing install reasons so remaining packages are
# still reported as differences if a removal did not take effect.
plan_removals apply
if ((${#package_removals[@]} + ${#user_flatpak_removals[@]} + ${#system_flatpak_removals[@]})); then
    echo 'Some unlisted packages or Flatpak apps remain. Rerun sync to review them.' >&2
    exit 1
fi
if ((${#mark_explicit[@]})); then
    sudo pacman -D --asexplicit -- "${mark_explicit[@]}"
fi
if ((${#mark_dependency[@]})); then
    sudo pacman -D --asdeps -- "${mark_dependency[@]}"
fi
verify_selections

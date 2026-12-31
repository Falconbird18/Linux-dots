#!/usr/bin/env bash
set -euo pipefail

repo_dir=$(cd -- "$(dirname -- "$0")" && pwd)
manifest=$repo_dir/packages.conf
dry_run=false
force=false
update=false
device=
drivers_file=
check=false
usage() {
    echo 'Usage: ./reload-packages.sh [--dry-run | --check] [--force | --update] [--config FILE]'
    echo '                           [--device auto|surface|hp] [--drivers FILE]'
    echo 'Install missing shared packages and sync Flatpak apps.'
    echo '  --update   Run a full repository upgrade and update managed AUR and Flatpak apps.'
    echo '  --force    Retry managed app packages, including newer repository versions.'
    echo '  --check    Verify the installed selections without making changes.'
}

while (($#)); do
    case "$1" in
        --dry-run) dry_run=true ;;
        --check) check=true ;;
        --force) force=true ;;
        --update) update=true ;;
        --config|--device|--drivers)
            if (($# < 2)) || [[ -z $2 ]]; then usage >&2; exit 2; fi
            case "$1" in
                --config) manifest=$2 ;;
                --device) device=$2 ;;
                --drivers) drivers_file=$2 ;;
            esac
            shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

if $update && { $force || $check; }; then
    echo '--update cannot be combined with --force or --check.' >&2
    exit 2
fi
source "$repo_dir/scripts/hardware-profile.sh"
if [[ -z $device ]]; then device=$(detect_device_profile); fi
case "$device" in
    auto|surface|hp) ;;
    *) echo "Unknown device profile: $device" >&2; exit 2 ;;
esac

package_files=("$repo_dir/packages/base.conf" "$manifest")
if [[ $device != auto ]]; then package_files+=("$repo_dir/profiles/$device-drivers.conf"); fi
if [[ -n $drivers_file ]]; then package_files+=("$drivers_file"); fi
for file in "${package_files[@]}"; do
    [[ -f $file && -r $file ]] || { printf 'Cannot read package file: %s\n' "$file" >&2; exit 2; }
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
declare -A installed=() upgradeable=()
while read -r package; do
    if [[ -n $package ]]; then installed[$package]=1; fi
done <<< "$installed_packages"
if $force; then
    upgrade_status=0
    upgrades=$(pacman -Quq) || upgrade_status=$?
    if ((upgrade_status > 1)); then exit "$upgrade_status"; fi
    while read -r package; do
        if [[ -n $package ]]; then upgradeable[$package]=1; fi
    done <<< "$upgrades"
fi
declare -A desired_packages=() remote_urls=()
declare -a native=() selected_drivers=() drivers=() foreign=() flatpaks=() flatpak_updates=() desired_flatpaks=() local_flatpaks=()
declare -a declared_remotes=() missing_remotes=()
declare -A local_packages=()
# Allowlisted debug-package renames. Never remove a shell or login greeter.
declare -A debug_predecessors=(
    [dux-search-bin]='dsearch-bin-debug dsearch-git-debug'
    [dux-calendar-bin]='dankcalendar-bin-debug dankcalendar-git-debug'
    [dux-greeter-bin]='greetd-dms-greeter-bin-debug greetd-dms-greeter-git-debug dms-greeter-bin-debug'
    [dux-shell-git]='dms-shell-debug dms-shell-git-debug'
)
wants_local_vst3_host=false
wants_dragonfly=false
read_package_file() {
    local file=$1 mode=${2:-manifest} line_number=0 kind name remote ref extra
    while read -r kind name remote ref extra || [[ -n $kind ]]; do
        ((line_number += 1))
        if [[ $mode == drivers && $kind != driver && $kind != local &&
              -n $kind && $kind != \#* ]]; then
            printf '%s:%s: driver files accept driver NAME or local NAME.\n' "$file" "$line_number" >&2
            exit 2
        fi
        case "$kind" in
            ''|\#*) continue ;;
            repo|endeavouros|foreign|driver|local)
                if [[ $name =~ ^[a-zA-Z0-9@_+.][a-zA-Z0-9@_+.-]*$ && -z $remote ]]; then
                    if [[ $kind == local ]]; then
                        local_packages[$name]=1
                        continue
                    fi
                    if is_host_package "$name"; then
                        printf '%s:%s: %s is managed by the host OS; use local %s.\n' "$file" "$line_number" "$name" "$name" >&2
                        exit 2
                    fi
                    if [[ ${desired_packages[$name]+present} ]]; then continue; fi
                    if [[ $kind == driver ]]; then
                        selected_drivers+=("$name")
                        desired_packages[$name]=1
                        if [[ ! ${installed[$name]+present} ]]; then drivers+=("$name"); fi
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
                    elif [[ $kind == repo ]]; then
                        if [[ ! ${installed[$name]+present} ]] ||
                        [[ $file == "$manifest" && ${upgradeable[$name]+present} ]]; then
                            native+=("$name")
                        fi
                    elif [[ ! ${installed[$name]+present} ]] ||
                        { $update && [[ $name != musescore-vst3-host && $name != sonora-bin ]]; }; then
                        foreign+=("$name")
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
                        elif $update; then
                            flatpak_updates+=("$name $ref")
                        fi
                        continue
                    fi
                fi ;;
        esac
        printf '%s:%s: invalid package entry\n' "$file" "$line_number" >&2
        exit 2
    done
}

# Driver entries take precedence if the same package is also an app target.
read_package_file 'Detected graphics' drivers < <(detect_graphics_packages /sys/bus/pci/devices)
for file in "${package_files[@]:2}"; do read_package_file "$file" drivers < "$file"; done
for file in "${package_files[@]:0:2}"; do read_package_file "$file" < "$file"; done

# Check requested system packages before reconciling Flatpak apps.
plan_flatpak_removals() {
    local phase=$1 entry kind scope ref full_ref apps
    local -A keep_flatpaks=()
    user_flatpak_removals=()
    system_flatpak_removals=()

    if [[ $phase == apply ]] && ((${#desired_packages[@]})); then
        if ! pacman -Qq -- "${!desired_packages[@]}" >/dev/null; then
            echo 'Some manifest packages are missing. No Flatpak removals were attempted.' >&2
            return 1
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

declare -a user_flatpak_removals=() system_flatpak_removals=()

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
    if ! command -v yay >/dev/null; then
        echo 'The yay prerequisite is missing. Run package sync to install it.' >&2
        return 1
    fi
    plan_flatpak_remotes
    if ((${#missing_remotes[@]})); then
        printf 'Missing Flatpak remote: %s\n' "${missing_remotes[@]}" >&2
        return 1
    fi
    plan_flatpak_removals apply
    if ((${#user_flatpak_removals[@]} + ${#system_flatpak_removals[@]})); then
        echo 'Unlisted Flatpak apps remain installed.' >&2
        return 1
    fi
    echo 'All required packages are present and Flatpak apps match the manifest.'
}

if $check; then
    verify_selections
    exit
fi

plan_flatpak_removals preview
plan_flatpak_remotes
if $wants_dragonfly && ! $wants_local_vst3_host && [[ ! ${installed[dragonfly-reverb-vst3]+present} ]]; then
    native+=(dragonfly-reverb-vst3)
fi
printf 'Package changes requested by %s (device profile: %s)\n' "$manifest" "$device"
microcode=$(recommended_microcode)
if [[ -n $microcode && ! ${installed[$microcode]+present} ]]; then
    printf '  Host OS recommendation: review microcode package %s. Reload leaves boot files alone.\n' "$microcode"
fi
if $update; then
    echo '  Run a full pacman repository upgrade, then check managed AUR packages and Flatpak apps for updates.'
fi
if $force; then echo '  Include available upgrades for shared repository apps.'; fi
if $dry_run && ((${#selected_drivers[@]})); then
    printf '  Selected driver: %s\n' "${selected_drivers[@]}"
fi
if ((${#drivers[@]})); then
    printf '  Install driver package %s\n' "${drivers[@]}"
fi
if ((${#native[@]})); then
    printf '  Install repository package %s\n' "${native[@]}"
fi
if $wants_dragonfly && $wants_local_vst3_host && [[ ! ${installed[dragonfly-reverb-vst3]+present} ]]; then
    echo '  Install repository package dragonfly-reverb-vst3 after its MuseScore provider.'
fi
if ((${#foreign[@]})); then
    if $update; then
        printf '  Install or update foreign package %s\n' "${foreign[@]}"
    else
        printf '  Install foreign package %s\n' "${foreign[@]}"
    fi
fi
if [[ ${desired_packages[dux-search-bin]+present} && ${installed[dsearch-bin]+present} &&
      ! ${desired_packages[dsearch-bin]+present} && ! ${local_packages[dsearch-bin]+present} ]]; then
    echo '  Replace dsearch-bin with dux-search-bin if pacman reports the known Dux Search conflict.'
fi
if ((${#missing_remotes[@]})); then
    printf '  Add Flatpak remote %s\n' "${missing_remotes[@]}"
fi
if ((${#flatpaks[@]})); then
    printf '  Install Flatpak %s\n' "${flatpaks[@]}"
fi
if ((${#user_flatpak_removals[@]})); then
    printf '  Removal candidate (user Flatpak): %s\n' "${user_flatpak_removals[@]}"
fi
if ((${#system_flatpak_removals[@]})); then
    printf '  Removal candidate (system Flatpak): %s\n' "${system_flatpak_removals[@]}"
fi
if ! $update && ((${#native[@]} + ${#drivers[@]} + ${#foreign[@]} + ${#flatpaks[@]} + ${#missing_remotes[@]} == 0)) &&
    { ! $wants_dragonfly || [[ ${installed[dragonfly-reverb-vst3]+present} ]]; } &&
    command -v yay >/dev/null; then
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
    needs_sudo=$update
    if ! command -v yay >/dev/null; then needs_sudo=true; fi
    if ((${#native[@]} + ${#drivers[@]} + ${#foreign[@]} + ${#system_flatpak_removals[@]})); then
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

source "$repo_dir/scripts/ensure-yay.sh"
# Finish the repository upgrade before building against any refreshed databases.
if ! $update; then ensure_yay "$dry_run"; fi
pacman_operation=-S
if $update; then pacman_operation=-Syu; fi
if $update || ((${#native[@]} + ${#drivers[@]})); then
    if ! run sudo pacman "$pacman_operation" --needed --noconfirm -- "${native[@]}" "${drivers[@]}"; then
        echo 'Pacman could not install the requested packages. Resolve the reported conflict before retrying.' >&2
        exit 1
    fi
fi

if $update; then ensure_yay "$dry_run"; fi

# Collect pacman's reported blockers. A file conflict is eligible for automatic
# recovery only when the package database confirms the old debug package owns it.
record_foreign_conflicts() {
    local package=$1 log=$2 line incoming path owner actual_owner blocker allowlist predecessor= left right
    local file_conflict='^([^:[:space:]]+): (/.+) exists in filesystem \(owned by ([^ )]+)\)'
    local runtime_conflict='^:: ([^[:space:]]+) and ([^[:space:]]+) are in conflict([[:space:]]|$)'
    local -A candidates=()
    local unrelated_conflict=false
    if [[ $package == dux-search-bin &&
          ! ${desired_packages[dsearch-bin]+present} && ! ${local_packages[dsearch-bin]+present} ]]; then
        predecessor=$(pacman -Q -- dsearch-bin 2>/dev/null) || predecessor=
        predecessor=${predecessor/ /-}
    fi
    allowlist=" ${debug_predecessors[$package]:-} "
    while IFS= read -r line; do
        if [[ $line =~ $file_conflict ]]; then
            incoming=${BASH_REMATCH[1]}
            path=${BASH_REMATCH[2]}
            owner=${BASH_REMATCH[3]}
            printf 'Pacman reports %s is owned by %s (incoming package: %s).\n' "$path" "$owner" "$incoming" >&2
            if [[ $incoming == "$package-debug" && $path == /usr/lib/debug/* &&
                  $allowlist == *" $owner "* ]] &&
                actual_owner=$(pacman -Qoq -- "$path" 2>/dev/null) && [[ $actual_owner == "$owner" ]] &&
                [[ ! ${desired_packages[$owner]+present} && ! ${local_packages[$owner]+present} ]]; then
                candidates[$owner]=$path
            else
                unrelated_conflict=true
            fi
        elif [[ $line =~ $runtime_conflict ]]; then
            left=${BASH_REMATCH[1]}
            right=${BASH_REMATCH[2]}
            if [[ -n $predecessor ]] &&
                { [[ $left == "$package-"* && $right == "$predecessor" ]] ||
                  [[ $right == "$package-"* && $left == "$predecessor" ]]; }; then
                candidates[dsearch-bin]=''
            else
                unrelated_conflict=true
            fi
        fi
    done < "$log"

    if ! $unrelated_conflict; then
        for blocker in "${!candidates[@]}"; do
            foreign_blockers["$package/$blocker"]=${candidates[$blocker]}
        done
    fi
}

install_foreign_package() {
    local package=$1 log key status=0
    if $dry_run; then
        run yay -S --needed --noconfirm -- "$package"
        return
    fi
    for key in "${!foreign_blockers[@]}"; do
        if [[ $key == "$package/"* ]]; then unset 'foreign_blockers[$key]'; fi
    done
    log=$(mktemp) || return
    LC_ALL=C yay -S --needed --noconfirm --color never -- "$package" 2>&1 | tee "$log" || status=$?
    if ((status)); then record_foreign_conflicts "$package" "$log"; fi
    rm -f -- "$log"
    return "$status"
}

remove_foreign_blockers() {
    local package=$1 key blocker path actual_owner
    local -a removals=()
    for key in "${!foreign_blockers[@]}"; do
        [[ $key == "$package/"* && ! ${removed_blockers[$key]+present} ]] || continue
        blocker=${key#*/}
        path=${foreign_blockers[$key]}
        pacman -Qq -- "$blocker" >/dev/null 2>&1 || continue
        if [[ -n $path ]]; then
            actual_owner=$(pacman -Qoq -- "$path" 2>/dev/null) || continue
            [[ $actual_owner == "$blocker" ]] || continue
        fi
        removals+=("$blocker")
        removed_blockers[$key]=1
    done
    if ((${#removals[@]} == 0)); then return 1; fi
    printf 'Removing obsolete packages before retrying %s: %s\n' "$package" "${removals[*]}"
    if ! sudo pacman -R --noconfirm -- "${removals[@]}"; then
        echo 'Pacman refused the removal. Its dependency checks are still enabled.' >&2
        return 1
    fi
}

retry_foreign_conflicts() {
    local package=$1
    # A runtime conflict can hide a split debug package conflict on the next attempt.
    while remove_foreign_blockers "$package"; do
        if install_foreign_package "$package"; then
            printf 'Resolved package conflicts for %s.\n' "$package"
            return 0
        fi
    done
    return 1
}

failed=0
declare -A foreign_blockers=() removed_blockers=()
retry_foreign=()
failed_foreign=()
for package in "${foreign[@]}"; do
    if ! $update && pacman -Qq "$package" >/dev/null 2>&1; then continue; fi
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
            if ! install_foreign_package "$package" && ! retry_foreign_conflicts "$package"; then
                printf 'Deferring %s until the other package installs have run.\n' "$package" >&2
                retry_foreign+=("$package")
            fi ;;
    esac
done

# Install the selected VST3 provider before pacman resolves the reverb's dependency.
if $wants_dragonfly && $wants_local_vst3_host && [[ ! ${installed[dragonfly-reverb-vst3]+present} ]]; then
    if $dry_run || pacman -Qq musescore-vst3-host >/dev/null 2>&1; then
        run sudo pacman -S --needed --noconfirm -- dragonfly-reverb-vst3 || failed=1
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

for entry in "${flatpak_updates[@]}"; do
    read -r scope ref <<< "$entry"
    run_flatpak "$scope" update --noninteractive "--$scope" "$ref" || failed=1
done

for package in "${retry_foreign[@]}"; do
    if install_foreign_package "$package" || retry_foreign_conflicts "$package"; then continue; fi
    printf 'yay failed for %s after retry. See the build output above.\n' "$package" >&2
    failed_foreign+=("$package")
    failed=1
done

# Migrate standalone plugins and refresh the managed recipes after package updates.
if $update; then
    for plugin in window-resize touch-observer; do
        run bash "$repo_dir/Surface-11-pro/input/update-hyprland-plugins.sh" sync-existing "$plugin" || failed=1
    done
fi

if ((${#failed_foreign[@]})); then
    printf 'Foreign packages that failed: %s\n' "${failed_foreign[*]}" >&2
fi

if ((failed)); then
    echo 'Some packages or Hyprland plugins could not be installed or updated. Resolve the errors above before retrying.' >&2
    exit "$failed"
fi
if $dry_run; then exit 0; fi

plan_flatpak_removals apply
if ((${#user_flatpak_removals[@]})); then
    run_flatpak user uninstall --noninteractive --user -- "${user_flatpak_removals[@]}"
fi
if ((${#system_flatpak_removals[@]})); then
    run_flatpak system uninstall --noninteractive --system -- "${system_flatpak_removals[@]}"
fi

verify_selections

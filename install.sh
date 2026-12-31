#!/usr/bin/env bash
set -euo pipefail
shopt -s dotglob nullglob
REPO_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
DRY_RUN=false
FORCE_PACKAGES=false
ACCEPT_DEFAULTS=false
SETUP=guided
INSTALL_CONFIGS=true
CONFIGS_ONLY=false
INSTALL_DESKTOP=true
INSTALL_SCREEN_SHARING=true
INSTALL_PRINTING=false
INSTALL_KEYD=true
INSTALL_MUSESCORE=true
INSTALL_MUSESCORE_REVERB=true
INSTALL_WALLPAPERS=true
APP_GROUPS=()
usage() {
    cat <<'HELP'
Usage: ./install.sh [setup|desktop|sync|configs|apps GROUP...|sharing|printing|keyboard|musescore|wallpapers] [--dry-run] [--yes] [--force]
  setup       Choose full setup, package sync, or configuration sync (default)
  desktop     Install the desktop, sync shared settings, and copy wallpapers
  sync        Install missing shared packages and sync Flatpak apps
  configs     Sync shared settings and wallpapers, including MuseScore settings
  apps        Install groups: everyday productivity creative development gaming
  sharing     Install Miracast and WayVNC and configure the Miracast firewall
  printing    Install and enable CUPS and network printer discovery
  keyboard    Install and enable the keyd layout
  musescore   Install MuseScore, audio settings, and Dragonfly reverbs
  wallpapers  Copy the bundled wallpapers
  --dry-run   Preview changes
  --force     Retry shared app packages during full setup or package sync
  --yes       Accept detected settings and suggested defaults in guided setup
  --help      Show help

Surface hardware setup: bash Surface-11-pro/install-surface11.sh --help
HELP
}
args=()
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=true ;;
        --force) FORCE_PACKAGES=true ;;
        --yes) ACCEPT_DEFAULTS=true ;;
        --help|-h) usage; exit 0 ;;
        -*) printf 'Unknown option: %s\n' "$arg" >&2; usage >&2; exit 2 ;;
        *) args+=("$arg") ;;
    esac
done
if ((${#args[@]})); then
    SETUP=${args[0]}
    args=("${args[@]:1}")
fi
case "$SETUP" in
    setup) SETUP=guided ;;
    guided|desktop|sync|configs|apps|sharing|printing|keyboard|musescore|wallpapers) ;;
    *) usage >&2; exit 2 ;;
esac
if [[ $SETUP == apps ]]; then
    ((${#args[@]})) || { echo 'Select at least one app group.' >&2; exit 2; }
    for group in "${args[@]}"; do
        case "$group" in
            everyday|productivity|creative|development|gaming) ;;
            *) printf 'Unknown app group: %s\n' "$group" >&2; exit 2 ;;
        esac
    done
elif ((${#args[@]})); then
    usage >&2
    exit 2
fi
if [[ $EUID == 0 && $DRY_RUN == false ]]; then
    echo 'Run as your normal user; sudo is requested only for system changes.' >&2
    exit 1
fi
PACKAGE_RELOAD=("$REPO_DIR/reload-packages.sh")
if $DRY_RUN; then PACKAGE_RELOAD+=(--dry-run); fi
if $FORCE_PACKAGES; then PACKAGE_RELOAD+=(--force); fi
if [[ $SETUP == sync ]]; then
    exec "${PACKAGE_RELOAD[@]}"
fi
CONFIG_HOME=${XDG_CONFIG_HOME:-$HOME/.config}
DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
STATE_HOME=${XDG_STATE_HOME:-$HOME/.local/state}
for dir in "$HOME" "$CONFIG_HOME" "$DATA_HOME" "$STATE_HOME"; do
    [[ $dir == /* ]] || { echo "Expected an absolute path: $dir" >&2; exit 1; }
done
[[ -d $REPO_DIR/.config ]] || { echo 'Missing .config in checkout.' >&2; exit 1; }
source "$REPO_DIR/scripts/hardware-profile.sh"
PROFILE=$(detect_device_profile)
if [[ $PROFILE == auto ]]; then PROFILE=other; fi
source "$REPO_DIR/scripts/setup-menu.sh"
if [[ $SETUP == guided ]]; then
    configure_setup
fi
reload_profile=$PROFILE
if [[ $reload_profile == other ]]; then reload_profile=auto; fi
PACKAGE_RELOAD+=(--device "$reload_profile")
source "$REPO_DIR/profiles/$PROFILE.sh"
if [[ $SETUP == guided || $SETUP == configs ]]; then
    DISPLAY_SETTINGS=$PROFILE_DISPLAY
    INSTALL_PRINTING=true
    if [[ $SETUP == configs ]]; then CONFIGS_ONLY=true; fi
else
    DISPLAY_SETTINGS=keep
    INSTALL_DESKTOP=false INSTALL_CONFIGS=false INSTALL_SCREEN_SHARING=false
    INSTALL_KEYD=false INSTALL_MUSESCORE=false INSTALL_MUSESCORE_REVERB=false
    INSTALL_WALLPAPERS=false
    APP_GROUPS=()
    case "$SETUP" in
        desktop) INSTALL_DESKTOP=true INSTALL_CONFIGS=true INSTALL_WALLPAPERS=true ;;
        apps) APP_GROUPS=("${args[@]}") ;;
        sharing) INSTALL_SCREEN_SHARING=true ;;
        printing) INSTALL_PRINTING=true ;;
        keyboard) INSTALL_KEYD=true ;;
        musescore) INSTALL_MUSESCORE=true INSTALL_MUSESCORE_REVERB=true ;;
        wallpapers) CONFIGS_ONLY=true INSTALL_WALLPAPERS=true ;;
    esac
fi
INSTALL_AUDACITY_LAUNCHER=false
for group in "${APP_GROUPS[@]}"; do
    if [[ $group == creative ]]; then INSTALL_AUDACITY_LAUNCHER=true; fi
done
if $INSTALL_CONFIGS && pacman -Q audacity4-bin >/dev/null 2>&1; then
    INSTALL_AUDACITY_LAUNCHER=true
fi
BACKUP_DIR=
ACTION=Installing
if $DRY_RUN; then ACTION='Would install'; fi
backup() {
    local dest=$1 relative=$2
    if $DRY_RUN; then
        printf 'Would back up: %s\n' "$dest"
        return
    fi
    if [[ -z $BACKUP_DIR ]]; then
        mkdir -p -- "$STATE_HOME/dotfiles/backups"
        BACKUP_DIR=$(mktemp -d "$STATE_HOME/dotfiles/backups/$(date +%Y%m%d-%H%M%S)-XXXXXX")
    fi
    mkdir -p -- "$(dirname -- "$BACKUP_DIR/$relative")"
    mv -- "$dest" "$BACKUP_DIR/$relative"
}
# Merge without following destination symlinks; retain unrelated live settings.
install_musescore_settings() {
    local src=$1 dest=$2 relative=$3 merged
    if $DRY_RUN; then
        printf 'Would merge MuseScore audio settings: %s\n' "$dest"
        return
    fi
    merged=$(mktemp)
    # Only the bundled [io] keys override live preferences. Keep other keys,
    # sections, and comments, including the user's theme and recent projects.
    if ! awk '
        FILENAME == ARGV[1] {
            if ($0 ~ /^[^#;[][^=]*=/) {
                key=$0; sub(/=.*/, "", key)
                values[key]=$0; order[++count]=key
            }
            next
        }
        /^\[/ {
            in_io=($0 ~ /^\[io\][[:space:]]*$/)
            print
            if (in_io && !found++) {
                for (i=1; i<=count; i++) print values[order[i]]
            }
            next
        }
        in_io {
            key=$0; sub(/=.*/, "", key)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
            if (key in values && index($0, "=")) next
        }
        { print }
        END {
            if (!found) {
                print "\n[io]"
                for (i=1; i<=count; i++) print values[order[i]]
            }
        }
    ' "$src" "$dest" > "$merged"; then
        rm -f -- "$merged"
        return 1
    fi
    if cmp -s -- "$merged" "$dest"; then
        rm -f -- "$merged"
        return
    fi
    chmod --reference="$dest" "$merged"
    backup "$dest" "$relative"
    cp -p -- "$merged" "$dest"
    rm -f -- "$merged"
    printf 'Merged MuseScore audio settings: %s\n' "$dest"
}
install_linked_config_dir() {
    local src=$1 dest=$2 relative=$3 child
    if [[ $src -ef $dest ]]; then
        printf 'Already installed: %s\n' "$dest"
        return
    fi
    # Old DMS drop-ins can override the shared settings. Back up that
    # directory as-is instead of copying host overrides into the checkout.
    local -a carry_forward=()
    if [[ $relative != config/dms/config.d ]]; then carry_forward=("$dest"/*); fi
    for child in "${carry_forward[@]}"; do
        [[ -e $src/${child##*/} || -L $src/${child##*/} ]] && continue
        [[ $relative == config/hypr/dms && ${child##*/} == outputs.lua ]] && continue
        if $DRY_RUN; then
            printf 'Would carry forward local file: %s\n' "$child"
        else
            cp -a -- "$child" "$src/"
        fi
    done
    if [[ -e $dest || -L $dest ]]; then backup "$dest" "$relative"; fi
    if $DRY_RUN; then
        printf 'Would link: %s -> %s\n' "$dest" "$src"
    elif ln -sT -- "$src" "$dest"; then
        printf 'Linked: %s -> %s\n' "$dest" "$src"
    else
        if [[ ! -e $dest && ! -L $dest && -n $BACKUP_DIR && ( -e $BACKUP_DIR/$relative || -L $BACKUP_DIR/$relative ) ]]; then
            mv -T -- "$BACKUP_DIR/$relative" "$dest"
        fi
        return 1
    fi
}
install_entry() {
    local src=$1 dest=$2 relative=$3 child outputs
    if ! $INSTALL_SCREEN_SHARING; then
        case "$relative" in
            local/share/applications/fluxcast-miracast.desktop) return ;;
        esac
    fi
    if ! $INSTALL_MUSESCORE; then
        case "$relative" in
            config/MuseScore|local/bin/mscore|local/share/applications/org.musescore.MuseScore.desktop) return ;;
        esac
    fi
    case "$relative" in
        local/bin/audacity4|local/share/applications/org.audacityteam.Audacity4portable.desktop)
            $INSTALL_AUDACITY_LAUNCHER || return 0 ;;
        config/hypr/dms)
            if [[ $DISPLAY_SETTINGS == keep && -f $dest/outputs.lua ]]; then
                outputs=$(realpath -e -- "$dest/outputs.lua")
                printf 'Keeping device display settings: %s\n' "$dest/outputs.lua"
            else
                outputs=$REPO_DIR/profiles/$DISPLAY_SETTINGS-outputs.lua
            fi
            # `outputs.lua` is local to this checkout. DMS writes it beside the shared Lua files.
            install_entry "$outputs" "$src/outputs.lua" checkout/hypr/dms/outputs.lua
            install_linked_config_dir "$src" "$dest" "$relative"
            return
            ;;
        config/dms/config.d)
            install_linked_config_dir "$src" "$dest" "$relative"
            return
            ;;
    esac
    if [[ $src -ef $dest ]]; then
        printf 'Already installed: %s\n' "$dest"
        return
    fi
    if [[ $relative == config/MuseScore/MuseScore4.ini && -f $dest && ! -L $dest ]]; then
        install_musescore_settings "$src" "$dest" "$relative"
        return
    fi
    if [[ -d $src && ! -L $src ]]; then
        if [[ -L $dest || ( -e $dest && ! -d $dest ) ]]; then
            backup "$dest" "$relative"
        fi
        if ! $DRY_RUN; then mkdir -p -- "$dest"; fi
        for child in "$src"/*; do
            install_entry "$child" "$dest/${child##*/}" "$relative/${child##*/}"
        done
    else
        if [[ -f $src && ! -L $src && -f $dest && ! -L $dest ]] && cmp -s -- "$src" "$dest" && [[ $(stat -c %a -- "$src") == "$(stat -c %a -- "$dest")" ]]; then
            return
        fi
        if [[ -L $src && -L $dest ]] && [[ $(readlink -- "$src") == "$(readlink -- "$dest")" ]]; then
            return
        fi
        if [[ -e $dest || -L $dest ]]; then backup "$dest" "$relative"; fi
        printf '%s: %s\n' "$ACTION" "$dest"
        if ! $DRY_RUN; then cp -a -- "$src" "$dest"; fi
    fi
}
# Prevent a running app from overwriting the merged audio preferences.
if $INSTALL_MUSESCORE && ! $DRY_RUN && { pgrep -x mscore >/dev/null || pgrep -x mscore4portable >/dev/null; }; then
    echo 'Quit MuseScore before installing or syncing its audio settings.' >&2
    exit 1
fi
if $FORCE_PACKAGES && [[ $SETUP != guided ]]; then
    echo '--force is available for full setup and package sync.' >&2
    exit 2
fi
if ! $DRY_RUN && { ! $CONFIGS_ONLY || [[ $SETUP == configs ]]; }; then
    source "$REPO_DIR/scripts/sudo-session.sh"
    start_sudo_session
fi
if ! $CONFIGS_ONLY; then
    if [[ $SETUP == guided ]]; then
        heading 'Syncing packages from packages.conf'
        "${PACKAGE_RELOAD[@]}"
        if ! $DRY_RUN; then
            if pacman -Q audacity4-bin >/dev/null 2>&1; then
                INSTALL_AUDACITY_LAUNCHER=true
            fi
        fi
    else
        source "$REPO_DIR/scripts/ensure-yay.sh"
        ensure_yay "$DRY_RUN"
        source "$REPO_DIR/scripts/packages.sh"
        install_packages
    fi
fi
if [[ $SETUP == guided || $SETUP == configs ]] && ! $DRY_RUN; then
    if ! command -v dms >/dev/null; then INSTALL_DESKTOP=false; fi
    if ! command -v keyd >/dev/null; then INSTALL_KEYD=false; fi
    if ! pacman -Qq cups avahi >/dev/null 2>&1; then INSTALL_PRINTING=false; fi
    if ! pacman -Qq dragonfly-reverb-vst3 >/dev/null 2>&1 || [[ ! -x /usr/bin/mscore ]]; then
        INSTALL_MUSESCORE_REVERB=false
    fi
    if pacman -Qq pipewire pipewire-pulse wireplumber >/dev/null 2>&1; then
        systemctl --user enable --now pipewire.socket pipewire-pulse.socket wireplumber.service
    fi
    if $INSTALL_DESKTOP; then systemctl --user enable dms.service; fi
fi
if $INSTALL_PRINTING; then
    heading 'Setting up network printing'
    if $DRY_RUN; then
        echo 'Would enable and start Avahi and CUPS.'
    else
        sudo systemctl enable --now avahi-daemon.service cups.service
    fi
fi
if $INSTALL_SCREEN_SHARING; then
    heading 'Setting up Miracast'
    if $DRY_RUN; then
        echo 'Would allow 7236/tcp in the nm-shared zone if firewalld is active.'
    elif systemctl is-active --quiet firewalld; then
        sudo firewall-cmd --permanent --zone=nm-shared --add-port=7236/tcp
        sudo firewall-cmd --zone=nm-shared --add-port=7236/tcp
    fi
fi
if [[ $DISPLAY_SETTINGS == keep && ! -f $CONFIG_HOME/hypr/dms/outputs.lua ]]; then
    DISPLAY_SETTINGS=$PROFILE_DISPLAY
fi
install_user_files() {
    local relative=$1 dest=$2
    if ! $DRY_RUN; then mkdir -p -- "$(dirname -- "$dest")"; fi
    install_entry "$REPO_DIR/$relative" "$dest" "${relative#.}"
}
if $INSTALL_CONFIGS; then
    heading 'Installing configuration'
    install_user_files .config "$CONFIG_HOME"
    resize_plugin="$CONFIG_HOME/hypr/plugins/window-resize.so"
    if $DRY_RUN; then
        printf 'Would set up the Hyprland resize plugin at %s\n' "$resize_plugin"
        echo 'Would register it and any installed touch observer with the pacman rebuild hook.'
    elif $CONFIGS_ONLY && { ! command -v c++ >/dev/null || ! pkg-config --exists hyprland json-c; }; then
        echo 'Skipping the Hyprland resize plugin build. Its build dependencies are missing.'
    else
        bash "$REPO_DIR/Surface-11-pro/input/update-hyprland-plugins.sh" install window-resize "$resize_plugin"
        bash "$REPO_DIR/Surface-11-pro/input/update-hyprland-plugins.sh" sync-existing touch-observer
    fi
    for src in "$REPO_DIR"/.local/bin "$REPO_DIR"/.local/share/applications; do
        [[ -d $src ]] || continue
        case "${src##*/}" in
            bin) install_user_files .local/bin "$HOME/.local/bin" ;;
            applications) install_user_files .local/share/applications "$DATA_HOME/applications" ;;
        esac
    done
else
    if $INSTALL_AUDACITY_LAUNCHER; then
        install_user_files .local/bin/audacity4 "$HOME/.local/bin/audacity4"
        install_user_files .local/share/applications/org.audacityteam.Audacity4portable.desktop \
            "$DATA_HOME/applications/org.audacityteam.Audacity4portable.desktop"
    fi
    if $INSTALL_MUSESCORE; then
        install_user_files .config/MuseScore "$CONFIG_HOME/MuseScore"
        install_user_files .local/bin/mscore "$HOME/.local/bin/mscore"
        install_user_files .local/share/applications/org.musescore.MuseScore.desktop \
            "$DATA_HOME/applications/org.musescore.MuseScore.desktop"
    fi
    if $INSTALL_SCREEN_SHARING; then
        install_user_files .local/share/applications/fluxcast-miracast.desktop \
            "$DATA_HOME/applications/fluxcast-miracast.desktop"
    fi
fi
if $INSTALL_DESKTOP; then
    heading 'Restoring DMS plugins'
    if $DRY_RUN; then
        echo 'Would restore DMS plugins from packages/dms-plugins.lock.json.'
    else
        dms plugins restore "$REPO_DIR/packages/dms-plugins.lock.json"
    fi
fi
if $INSTALL_WALLPAPERS && [[ -d $REPO_DIR/wallpapers ]]; then
    install_entry "$REPO_DIR/wallpapers" "$DATA_HOME/backgrounds/Tempora" backgrounds/Tempora
fi
if $INSTALL_KEYD; then
    if $DRY_RUN; then
        echo 'Would back up /etc/keyd/default.conf, install the keyboard layout, and enable/reload keyd.'
    else
        sudo mkdir -p /etc/keyd
        if sudo test -e /etc/keyd/default.conf || sudo test -L /etc/keyd/default.conf; then
            keyd_backup=$(sudo mktemp -d /etc/keyd/dotfiles-backup-XXXXXX)
            sudo cp -a /etc/keyd/default.conf "$keyd_backup/default.conf"
            printf 'Keyboard backup: %s/default.conf\n' "$keyd_backup"
        fi
        sudo cp -- "$REPO_DIR/etc/keyd/default.conf" /etc/keyd/default.conf
        sudo usermod -aG keyd "$(id -un)"
        sudo systemctl enable --now keyd
        sudo keyd reload
        echo 'Log out and back in to apply keyd group membership.'
    fi
fi
if ! $DRY_RUN && { $INSTALL_CONFIGS || $INSTALL_MUSESCORE || $INSTALL_SCREEN_SHARING || $INSTALL_AUDACITY_LAUNCHER; } &&
    command -v update-desktop-database >/dev/null && [[ -d $DATA_HOME/applications ]]; then
    echo 'Updating desktop entry database (10 second limit)...'
    if ! timeout 10s update-desktop-database "$DATA_HOME/applications"; then
        echo 'Desktop database update failed or timed out; configs are installed.' >&2
    fi
fi
[[ -z $BACKUP_DIR ]] || printf 'Backups: %s\n' "$BACKUP_DIR"
if $INSTALL_MUSESCORE_REVERB; then
    source "$REPO_DIR/scripts/musescore-audio.sh"
    register_reverbs
    echo 'MuseScore 4.6+: restart, open Mixer (F10), and select Dragonfly Hall Reverb in an Audio FX slot.'
    echo 'For shared reverb, use an Aux channel and adjust instrument sends; save the score to retain the effect.'
fi
heading 'Setup complete'
if $INSTALL_CONFIGS && ! $DRY_RUN; then
    echo 'Run dms restart to apply the shared DMS settings in an active session.'
    echo 'Restart affected apps or run hyprctl reload to apply Hyprland changes.'
    echo 'Log in again to pick up session environment changes.'
fi

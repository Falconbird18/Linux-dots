# Interactive setup UI, kept separate from file and package installation.
ACCENT= RESET= BOLD=
if [[ -t 1 && -z ${NO_COLOR:-} && ${TERM:-dumb} != dumb ]]; then
    ACCENT=$'\033[36m'; BOLD=$'\033[1m'; RESET=$'\033[0m'
fi
heading() { printf '\n%s%s%s\n' "$ACCENT$BOLD" "$*" "$RESET"; }
# Assign directly so prompts remain visible and answers survive in this shell.
choose() {
    local variable=$1 prompt=$2 default=$3 allowed=$4 answer
    while true; do
        printf '%s [%s]: ' "$prompt" "$default"
        if ! read -r answer; then
            echo 'Input ended. No installation started; use --yes to accept defaults.' >&2
            exit 2
        fi
        answer=${answer:-$default}
        case " $allowed " in
            *" $answer "*) printf -v "$variable" '%s' "$answer"; return ;;
        esac
        printf 'Please choose one of: %s\n' "$allowed"
    done
}
ask_yes_no() {
    local variable=$1 prompt=$2 default=${3:-y} answer
    while true; do
        printf '%s [%s]: ' "$prompt" "$([[ $default == y ]] && echo Y/n || echo y/N)"
        if ! read -r answer; then echo 'Input ended. No installation started.' >&2; exit 2; fi
        case "${answer:-$default}" in
            y|Y|yes|YES) printf -v "$variable" true; return ;;
            n|N|no|NO) printf -v "$variable" false; return ;;
            *) echo 'Please enter yes or no.' ;;
        esac
    done
}
configure_setup() {
    local choice default=3 confirmed
    heading 'Tempora · Your Arch workspace'
    printf 'Shared setup for Surface, HP and other computers.\n'
    case "$PROFILE" in surface) default=1 ;; hp) default=2 ;; esac
    if ! $ACCEPT_DEFAULTS; then
        printf '\n  1  Full setup — sync packages and configuration\n  2  Sync packages only\n  3  Sync configuration only\n'
        choose choice 'Installation' 1 '1 2 3'
        case "$choice" in
            2) exec "${PACKAGE_RELOAD[@]}" ;;
            3) CONFIGS_ONLY=true ;;
        esac
        heading 'Device'
        printf '  1  Surface Pro 11\n  2  HP Pavilion 15\n  3  Other computer\n'
        choose choice 'Device' "$default" '1 2 3'
        case "$choice" in 1) PROFILE=surface ;; 2) PROFILE=hp ;; 3) PROFILE=other ;; esac
    fi
    source "$REPO_DIR/profiles/$PROFILE.sh"
    DISPLAY_SETTINGS=$PROFILE_DISPLAY
    [[ ! -f $CONFIG_HOME/hypr/dms/outputs.lua ]] || DISPLAY_SETTINGS=keep
    if ! $ACCEPT_DEFAULTS; then
        heading 'Display'
        printf '  1  Keep this computer’s layout (use device defaults if none exists)\n'
        printf '  2  Apply saved %s display profile\n  3  Automatic modes and scaling\n' "$PROFILE"
        choose choice 'Display settings' 1 '1 2 3'
        case "$choice" in
            1) ;;
            2) DISPLAY_SETTINGS=$PROFILE_DISPLAY ;;
            3) DISPLAY_SETTINGS=auto ;;
        esac
    fi
    if $CONFIGS_ONLY; then
        INSTALL_KEYD=false
        INSTALL_MUSESCORE_REVERB=false
        INSTALL_DESKTOP=false
        INSTALL_SCREEN_SHARING=false
    elif ! $ACCEPT_DEFAULTS; then
        heading 'Configuration options'
        ask_yes_no INSTALL_DESKTOP 'Restore DMS plugins and enable the DMS service?'
        ask_yes_no INSTALL_SCREEN_SHARING 'Configure Roku/Miracast casting and WayVNC?'
        ask_yes_no INSTALL_KEYD 'Install and enable your keyd keyboard layout?'
        ask_yes_no INSTALL_MUSESCORE 'Apply MuseScore audio settings and register Dragonfly reverbs?'
        INSTALL_MUSESCORE_REVERB=$INSTALL_MUSESCORE
    fi
    if ! $ACCEPT_DEFAULTS; then
        ask_yes_no INSTALL_WALLPAPERS 'Copy the bundled wallpapers?'
    fi
    heading 'Review'
    printf '  Device:        %s\n  Display:       %s\n' "$PROFILE" "$DISPLAY_SETTINGS"
    printf '  Configs only:  %s\n  Desktop:       %s\n  Keyboard:      %s\n' "$CONFIGS_ONLY" "$INSTALL_DESKTOP" "$INSTALL_KEYD"
    printf '  Screen sharing: %s\n' "$INSTALL_SCREEN_SHARING"
    printf '  MuseScore FX:  %s\n  Wallpapers:    %s\n' "$INSTALL_MUSESCORE_REVERB" "$INSTALL_WALLPAPERS"
    if ! $CONFIGS_ONLY; then
        printf '  Packages:      packages.conf\n'
    fi
    printf '  Preview only:  %s\n' "$DRY_RUN"
    printf '\nExisting files are backed up before replacement. Surface hardware setup stays separate.\n'
    if ! $ACCEPT_DEFAULTS; then
        ask_yes_no confirmed 'Continue with these choices?'
        if ! $confirmed; then echo 'Cancelled. Nothing changed.'; exit 0; fi
    fi
}

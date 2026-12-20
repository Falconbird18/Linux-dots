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
configure_setup() {
    local choice default=3 reload_profile
    if $ACCEPT_DEFAULTS; then return; fi

    heading 'Tempora · Your Arch workspace'
    case "$PROFILE" in surface) default=1 ;; hp) default=2 ;; esac
    printf '  1  Surface Pro 11\n  2  HP Pavilion 15\n  3  Auto\n'
    choose choice 'Device' "$default" '1 2 3'
    case "$choice" in
        1) PROFILE=surface ;;
        2) PROFILE=hp ;;
        3) PROFILE=other ;;
    esac

    printf '\n  1  Full setup\n  2  Sync packages only\n  3  Sync configuration only\n'
    choose choice 'Installation' 1 '1 2 3'
    case "$choice" in
        2)
            reload_profile=$PROFILE
            if [[ $reload_profile == other ]]; then reload_profile=auto; fi
            exec "${PACKAGE_RELOAD[@]}" --device "$reload_profile" ;;
        3) SETUP=configs ;;
    esac
}

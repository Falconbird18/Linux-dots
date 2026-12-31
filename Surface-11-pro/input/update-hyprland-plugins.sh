#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
plugin_dir=/usr/local/lib/linux-dots/hyprland-plugins
hook=99-linux-dots-hyprland-plugins.hook
action=${1:-}
plugin=${2:-}

if [[ $action != rebuild ]]; then
    case "$plugin" in
        window-resize) recipe=$script_dir/../../plugins/window-resize/build.sh ;;
        touch-observer) recipe=$script_dir/build-touch-observer.sh ;;
        *) echo 'Expected plugin name: window-resize or touch-observer.' >&2; exit 2 ;;
    esac
    library=$plugin_dir/$plugin.so
fi

case "$action" in
    sync-existing)
        case "$plugin" in
            window-resize) output=${XDG_CONFIG_HOME:-$HOME/.config}/hypr/plugins/window-resize.so ;;
            touch-observer) output=$HOME/.local/lib/surface11/touch-observer.so ;;
        esac
        if [[ -f $output || -L $output ]]; then
            exec bash "$script_dir/update-hyprland-plugins.sh" install "$plugin" "$output"
        fi
        ;;
    install|local)
        output=${3:?Expected a plugin output path}
        [[ $EUID -ne 0 && $output == /* ]] || exit 2
        if [[ $action == local ]]; then
            # Keep an existing system-managed link through config-only setup.
            if [[ ! -L $output || $(readlink -- "$output") != "$library" ]]; then
                bash "$recipe" "$output"
            fi
        else
            sudo /usr/bin/env -i PATH=/usr/bin /usr/bin/bash "$script_dir/update-hyprland-plugins.sh" register "$plugin"
            mkdir -p -- "$(dirname -- "$output")"
            ln -sfnT -- "$library" "$output"
        fi
        ;;
    register|rebuild)
        [[ $EUID == 0 ]] || exit 2
        install -d -m 755 -- "$plugin_dir"
        exec 9>"$plugin_dir/.lock"
        flock 9

        if [[ $action == register ]]; then
            staging=$(mktemp -d "$plugin_dir/.register.XXXXXX")
            trap 'rm -rf -- "$staging"' EXIT
            install -m 644 -- "$recipe" "$staging/build.sh"
            install -m 644 -- "$(dirname -- "$recipe")/$plugin.cpp" "$staging/$plugin.cpp"
            bash "$staging/build.sh" "$staging/$plugin.so"

            install -d -m 755 -- "$plugin_dir/$plugin"
            mv -fT -- "$staging/build.sh" "$plugin_dir/$plugin/build.sh"
            mv -fT -- "$staging/$plugin.cpp" "$plugin_dir/$plugin/$plugin.cpp"
            mv -fT -- "$staging/$plugin.so" "$library"

            install -m 644 -- "$script_dir/update-hyprland-plugins.sh" "$staging/update.sh"
            mv -fT -- "$staging/update.sh" "$plugin_dir/update.sh"
            install -Dm644 -- "$script_dir/$hook" "/etc/pacman.d/hooks/$hook"
        elif command -v Hyprland >/dev/null; then
            status=0
            for plugin in window-resize touch-observer; do
                recipe=$plugin_dir/$plugin/build.sh
                [[ -f $recipe ]] || continue
                printf 'Rebuilding %s against the installed Hyprland headers\n' "$plugin"
                if ! bash "$recipe" "$plugin_dir/$plugin.so"; then
                    printf 'Failed to rebuild %s. Kept the previous library.\n' "$plugin" >&2
                    status=1
                fi
            done
            exit "$status"
        fi
        ;;
    *) echo 'Usage: update-hyprland-plugins.sh {install|local} PLUGIN OUTPUT | sync-existing PLUGIN' >&2; exit 2 ;;
esac

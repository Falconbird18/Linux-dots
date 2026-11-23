#!/usr/bin/env bash
set -euo pipefail
[[ $EUID -ne 0 ]] || { echo 'Run as the Dux desktop user.' >&2; exit 1; }
source_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
plugin_dir="${XDG_CONFIG_HOME:-$HOME/.config}/dms/plugins/howdySetup"
helper=/usr/local/lib/dux-howdy/surface-camera.py
if ! cmp -s "$source_dir/surface-camera.py" "$helper"; then
    pkexec --disable-internal-agent /usr/bin/install -Dm644 "$source_dir/surface-camera.py" "$helper"
fi
for file in HowdySetup.qml HowdySettings.qml setup.py plugin.json; do
    install -Dm644 "$source_dir/$file" "$plugin_dir/$file"
done
echo 'Open Dux Settings > Plugins, scan for plugins, and enable Howdy Setup.'

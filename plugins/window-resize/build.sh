#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
output=${1:?Expected plugin output path}
mkdir -p "$(dirname -- "$output")"
# Always replace the inode atomically: never truncate a library loaded by Hyprland.
temporary=$(mktemp "${output}.XXXXXX")
trap 'rm -f -- "$temporary"' EXIT
read -r -a flags <<< "$(pkg-config --cflags hyprland json-c)"
read -r -a libraries <<< "$(pkg-config --libs json-c)"
# Let Hyprland release the library after an unload or a failed ABI check.
c++ -std=c++23 -O2 -shared -fPIC -fno-gnu-unique "${flags[@]}" "$SCRIPT_DIR/window-resize.cpp" "${libraries[@]}" -o "$temporary"
chmod 755 "$temporary"
mv -f -- "$temporary" "$output"

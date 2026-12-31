#!/usr/bin/env bash
set -euo pipefail
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
output=${1:?Expected a keyboard helper output path}
mkdir -p -- "$(dirname -- "$output")"
temporary=$(mktemp "${output}.XXXXXX")
trap 'rm -f -- "$temporary"' EXIT
c++ -std=c++20 -O2 -Wall -Wextra "$script_dir/wayland-keyboard.cpp" \
    -lwayland-client -lxkbcommon -o "$temporary"
chmod 755 "$temporary"
mv -fT -- "$temporary" "$output"

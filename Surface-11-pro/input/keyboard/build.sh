#!/usr/bin/env bash
set -euo pipefail
source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
output=${1:?Expected keyboard helper output path}
mkdir -p "$(dirname -- "$output")"
build_dir=$(mktemp -d "$(dirname -- "$output")/.keyboard-build.XXXXXX")
trap 'rm -rf -- "$build_dir"' EXIT
for protocol in input-method-unstable-v2 virtual-keyboard-unstable-v1; do
    wayland-scanner client-header "$source_dir/$protocol.xml" "$build_dir/$protocol.h"
    wayland-scanner private-code "$source_dir/$protocol.xml" "$build_dir/$protocol.c"
done
cc -std=c17 -O2 -Wall -Wextra -Werror -I"$build_dir" \
    $(pkg-config --cflags wayland-client xkbcommon) "$source_dir/keyboard.c" "$build_dir"/*.c \
    $(pkg-config --libs wayland-client xkbcommon) -o "$build_dir/keyboard"
mv -f -- "$build_dir/keyboard" "$output"

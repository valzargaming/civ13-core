#!/bin/bash
# Build the native batch offload shim (32-bit, loaded by Dream Daemon) and helper (64-bit).
#
#   bash tools/native_ops/build.sh linux     # bin/linux/libnative_ops.so (i386) + native_ops_helper (x86_64)
#   bash tools/native_ops/build.sh windows   # bin/windows/native_ops.dll (x86) + native_ops_helper.exe (x64), mingw-w64
#
# Environment:
#   WITH_ZLIB=auto|0|1   Enable -DUSE_ZLIB -lz when zlib.h is available for the target (default: auto).
#
# Outputs go to tools/native_ops/bin/, which is not committed. Linux needs
# gcc-multilib for -m32; Windows cross builds need mingw-w64.
set -eo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
src="$here/src"
target="${1:-linux}"
with_zlib="${WITH_ZLIB:-auto}"
out="$here/bin/$target"
mkdir -p "$out"

cflags=(-O2 -Wall -Wextra -Werror -std=c99 -D_DEFAULT_SOURCE -D_GNU_SOURCE)

has_zlib() {
	local cc="$1"
	printf '#include <zlib.h>\n' | "$cc" -E -x c - >/dev/null 2>&1
}

helper_zlib_flags() {
	local cc="$1"
	case "$with_zlib" in
	0)
		return 0
		;;
	1)
		echo "-DUSE_ZLIB"
		;;
	auto)
		if has_zlib "$cc"; then
			echo "-DUSE_ZLIB"
		fi
		;;
	*)
		echo "invalid WITH_ZLIB=$with_zlib (expected auto|0|1)" >&2
		exit 2
		;;
	esac
}

case "$target" in
linux)
	zlib_def="$(helper_zlib_flags gcc)"
	helper_libs=(-lm)
	if [[ -n "$zlib_def" ]]; then
		cflags_helper=("${cflags[@]}" "$zlib_def")
		helper_libs+=(-lz)
	else
		cflags_helper=("${cflags[@]}")
	fi
	gcc "${cflags[@]}" -m32 -shared -fPIC -fvisibility=hidden -o "$out/libnative_ops.so" "$src/native_ops_shim.c" -ldl
	gcc "${cflags_helper[@]}" -o "$out/native_ops_helper" "$src/native_ops_helper.c" "${helper_libs[@]}"
	;;
windows)
	zlib_def="$(helper_zlib_flags x86_64-w64-mingw32-gcc)"
	helper_libs=(-lm -lpsapi)
	if [[ -n "$zlib_def" ]]; then
		cflags_helper=("${cflags[@]}" "$zlib_def")
		helper_libs+=(-lz)
	else
		cflags_helper=("${cflags[@]}")
	fi
	i686-w64-mingw32-gcc "${cflags[@]}" -shared -static-libgcc -Wl,--no-insert-timestamp -o "$out/native_ops.dll" "$src/native_ops_shim.c"
	x86_64-w64-mingw32-gcc "${cflags_helper[@]}" -static -Wl,--no-insert-timestamp -o "$out/native_ops_helper.exe" "$src/native_ops_helper.c" "${helper_libs[@]}"
	;;
*)
	echo "usage: $0 linux|windows" >&2
	exit 2
	;;
esac
ls -l "$out"

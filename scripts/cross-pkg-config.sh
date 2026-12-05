#!/usr/bin/env bash
DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
unset PKG_CONFIG_PATH
export PKG_CONFIG_DIR=""
export PKG_CONFIG_LIBDIR="${SYSROOT_DIR}/usr/lib/pkgconfig:${SYSROOT_DIR}/usr/share/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="${SYSROOT_DIR}"
exec /usr/bin/pkg-config "$@"

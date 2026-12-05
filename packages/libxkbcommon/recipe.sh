PKG_NAME="libxkbcommon"
PKG_VER="1.7.0"
PKG_DESC="Keymap handling library for Wayland compositors"
PKG_DEPS="wayland"
PKG_TARBALL="libxkbcommon-${PKG_VER}.tar.xz"
PKG_URL="https://xkbcommon.org/download/libxkbcommon-${PKG_VER}.tar.xz"
PKG_SHA256="65782f0a10a4b455af9c6baab5a40e2f9075e931523989163c4f3167f684162c"

build_pkg() {
    local stage="$1"
    meson setup build \
        --prefix=/usr \
        --cross-file="$DISTRO_ROOT/config/meson-cross.txt" \
        -Denable-x11=false \
        -Denable-docs=false \
        -Denable-wayland=true
    ninja -C build
    DESTDIR="$stage" ninja -C build install
    DESTDIR="$SYSROOT_DIR" ninja -C build install
}

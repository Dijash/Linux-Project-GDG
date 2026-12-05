PKG_NAME="foot"
PKG_VER="1.19.0"
PKG_DESC="Fast, lightweight Wayland terminal emulator"
PKG_DEPS="wayland libxkbcommon"
PKG_TARBALL="foot-${PKG_VER}.tar.gz"
PKG_URL="https://codeberg.org/dnkl/foot/archive/${PKG_VER}.tar.gz"
PKG_SHA256="65c504d1f5973d985a8f0873308012c70f6f836b1525a15505e8623930b79c11"

build_pkg() {
    local stage="$1"
    meson setup build \
        --prefix=/usr \
        --cross-file="$DISTRO_ROOT/config/meson-cross.txt" \
        -Ddocs=disabled \
        -Dthemes=false
    ninja -C build
    DESTDIR="$stage" ninja -C build install
}

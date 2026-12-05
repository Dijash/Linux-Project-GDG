PKG_NAME="libdrm"
PKG_VER="2.4.124"
PKG_DESC="Userspace interface to kernel DRM services"
PKG_DEPS=""
PKG_TARBALL="libdrm-${PKG_VER}.tar.xz"
PKG_URL="https://dri.freedesktop.org/libdrm/libdrm-${PKG_VER}.tar.xz"
PKG_SHA256="ac733bb6bc78b4a42c5ff7be362aa4ef7b70b0f1b05b2e0c4f8f5a6f3a8f28f9"

build_pkg() {
    local stage="$1"
    meson setup build \
        --prefix=/usr \
        --cross-file="$DISTRO_ROOT/config/meson-cross.txt" \
        -Dudev=false \
        -Dtests=false
    ninja -C build
    DESTDIR="$stage" ninja -C build install
    DESTDIR="$SYSROOT_DIR" ninja -C build install
}

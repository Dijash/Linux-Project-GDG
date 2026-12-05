PKG_NAME="wayland"
PKG_VER="1.23.0"
PKG_DESC="Wayland display server protocol and core libraries"
PKG_DEPS=""
PKG_TARBALL="wayland-${PKG_VER}.tar.xz"
PKG_URL="https://gitlab.freedesktop.org/wayland/wayland/-/releases/${PKG_VER}/downloads/wayland-${PKG_VER}.tar.xz"
PKG_SHA256="05b3e1574d3e67626b5974f862f36b5b427c7ceeb965cb36a4e6c2d342e45ab2"

build_pkg() {
    local stage="$1"
    meson setup build \
        --prefix=/usr \
        --cross-file="$DISTRO_ROOT/config/meson-cross.txt" \
        -Ddocumentation=false \
        -Dtests=false
    ninja -C build
    DESTDIR="$stage" ninja -C build install
    DESTDIR="$SYSROOT_DIR" ninja -C build install
}

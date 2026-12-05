PKG_NAME="seatd"
PKG_VER="0.9.1"
PKG_DESC="Minimal seat management daemon and library"
PKG_DEPS=""
PKG_TARBALL="seatd-${PKG_VER}.tar.gz"
PKG_URL="https://git.sr.ht/~kennylevinsen/seatd/archive/${PKG_VER}.tar.gz"
PKG_SHA256="8199d78516724c0b151e341be9a6139c035fc3a3d8832c48c6f89f86998a1e72"

build_pkg() {
    local stage="$1"
    meson setup build \
        --prefix=/usr \
        --cross-file="$DISTRO_ROOT/config/meson-cross.txt" \
        -Dexamples=disabled \
        -Dman-pages=disabled
    ninja -C build
    DESTDIR="$stage" ninja -C build install
    DESTDIR="$SYSROOT_DIR" ninja -C build install
}

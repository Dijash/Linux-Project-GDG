PKG_NAME="weston"
PKG_VER="14.0.1"
PKG_DESC="Reference Wayland compositor"
PKG_DEPS="wayland libdrm libxkbcommon seatd"
PKG_TARBALL="weston-${PKG_VER}.tar.xz"
PKG_URL="https://gitlab.freedesktop.org/wayland/weston/-/releases/${PKG_VER}/downloads/weston-${PKG_VER}.tar.xz"
PKG_SHA256="55a6085d3d3f93649e6b3f0b5314548096444b1950e69a5c71d29223c7f57f61"

build_pkg() {
    local stage="$1"
    meson setup build \
        --prefix=/usr \
        --cross-file="$DISTRO_ROOT/config/meson-cross.txt" \
        -Dbackend-drm=true \
        -Dbackend-wayland=false \
        -Dbackend-x11=false \
        -Dxwayland=false \
        -Dsystemd=false \
        -Dpipewire=false \
        -Dremoting=false
    ninja -C build
    DESTDIR="$stage" ninja -C build install
}

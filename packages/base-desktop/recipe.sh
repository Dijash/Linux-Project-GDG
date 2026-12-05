PKG_NAME="base-desktop"
PKG_VER="0.1.0-1"
PKG_DESC="Swiss-Grid Monochrome desktop configs, gpanel, and welcome-banner"
PKG_DEPS=""
PKG_LOCAL=1

build_pkg() {
    local stage="$1"
    install -d "$stage/etc/labwc" "$stage/etc/sway" "$stage/etc/xdg/foot" "$stage/usr/bin"
    cp -a "$DISTRO_ROOT/rootfs-overlay/etc/labwc"/. "$stage/etc/labwc/"
    cp -a "$DISTRO_ROOT/rootfs-overlay/etc/sway/config" "$stage/etc/sway/config"
    cp -a "$DISTRO_ROOT/rootfs-overlay/etc/xdg/foot/foot.ini" "$stage/etc/xdg/foot/foot.ini"
    install -m 0755 "$DISTRO_ROOT/rootfs-overlay/usr/bin/welcome-banner" "$stage/usr/bin/welcome-banner"
    if [[ -x "$DISTRO_ROOT/build/rootfs-native/usr/bin/gpanel" ]]; then
        install -m 0755 "$DISTRO_ROOT/build/rootfs-native/usr/bin/gpanel" "$stage/usr/bin/gpanel"
    fi
}

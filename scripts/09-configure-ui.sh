#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"
SOURCES_DIR="$DISTRO_ROOT/sources"
TOOLS_DIR="$DISTRO_ROOT/tools"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
BUILD_DIR="$DISTRO_ROOT/build/ui"
NATIVE_ROOTFS="$DISTRO_ROOT/build/rootfs-native"
OVERLAY_DIR="$DISTRO_ROOT/rootfs-overlay"
IMAGES_DIR="$DISTRO_ROOT/images"
DISK_IMG="$IMAGES_DIR/disk.img"
MNT_ROOT="$DISTRO_ROOT/build/mnt-root"
MESON_CROSS="$DISTRO_ROOT/config/meson-cross.txt"
JOBS="$(nproc)"
LOOP_DEV=""

export PATH="$TOOLS_DIR/bin:/usr/local/bin:/usr/bin:/bin"

SWAYBG_VER="1.2.1"
SWAYBG_SHA256="6af1fdf0e57b1cc5345febed786b761fea0e170943a82639f94cfaed7df84f8f"
BEMENU_VER="0.6.23"
BEMENU_SHA256="7cd336fb827b50a12c398a5daf6d2e6a07e291217116e725e7f1e021d9e0cdd9"

cleanup() {
    set +e
    if mountpoint -q "$MNT_ROOT" 2>/dev/null; then
        sudo umount "$MNT_ROOT"
    fi
    if [[ -n "$LOOP_DEV" ]]; then
        sudo losetup -d "$LOOP_DEV" 2>/dev/null || true
    fi
}
trap cleanup EXIT

build_swaybg() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/swaybg" ]]; then
        echo "[SKIP] swaybg already installed"
        return 0
    fi
    echo "[UI] Cross-compiling swaybg-${SWAYBG_VER}..."
    echo "$SWAYBG_SHA256  $SOURCES_DIR/swaybg-${SWAYBG_VER}.tar.gz" | sha256sum -c - >/dev/null
    local src="$BUILD_DIR/swaybg-${SWAYBG_VER}"
    rm -rf "$src" && mkdir -p "$src"
    tar -xf "$SOURCES_DIR/swaybg-${SWAYBG_VER}.tar.gz" -C "$src" --strip-components=1
    pushd "$src" >/dev/null
    meson setup build --prefix=/usr --cross-file="$MESON_CROSS" \
        --build.pkg-config-path="$TOOLS_DIR/lib/pkgconfig" \
        -Dgdk-pixbuf=disabled -Dman-pages=disabled
    ninja -C build -j"$JOBS"
    DESTDIR="$NATIVE_ROOTFS" ninja -C build install
    popd >/dev/null
    rm -rf "$src"
}

build_bemenu() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/bemenu-run" ]]; then
        echo "[SKIP] bemenu already installed"
        return 0
    fi
    echo "[UI] Cross-compiling bemenu-${BEMENU_VER} (wayland renderer)..."
    echo "$BEMENU_SHA256  $SOURCES_DIR/bemenu-${BEMENU_VER}.tar.gz" | sha256sum -c - >/dev/null
    local src="$BUILD_DIR/bemenu-${BEMENU_VER}"
    rm -rf "$src" && mkdir -p "$src"
    tar -xf "$SOURCES_DIR/bemenu-${BEMENU_VER}.tar.gz" -C "$src" --strip-components=1
    pushd "$src" >/dev/null
    local pc="$DISTRO_ROOT/scripts/cross-pkg-config.sh"
    local cflags="-O2 --sysroot=$SYSROOT_DIR $($pc --cflags wayland-client pangocairo xkbcommon)"
    local ldflags="--sysroot=$SYSROOT_DIR -L$SYSROOT_DIR/usr/lib -Wl,-rpath-link,$SYSROOT_DIR/usr/lib"
    make -j"$JOBS" \
        CC="${DISTRO_TGT}-gcc" \
        AR="${DISTRO_TGT}-ar" \
        PREFIX=/usr \
        WAYLAND_SCANNER="$TOOLS_DIR/bin/wayland-scanner" \
        PKG_CONFIG="$pc" \
        CFLAGS="$cflags" \
        LDFLAGS="$ldflags" \
        clients wayland
    make DESTDIR="$NATIVE_ROOTFS" PREFIX=/usr install-base install-wayland
    popd >/dev/null
    rm -rf "$src"
}

build_gpanel() {
    echo "[UI] Compiling Swiss-Grid top panel (gpanel)..."
    mkdir -p "$BUILD_DIR/gpanel" "$NATIVE_ROOTFS/usr/bin"
    local proto_xml="$DISTRO_ROOT/src/wlr-layer-shell-unstable-v1.xml"
    local xdg_xml="$SYSROOT_DIR/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml"
    local scanner="$TOOLS_DIR/bin/wayland-scanner"
    local pc="$DISTRO_ROOT/scripts/cross-pkg-config.sh"

    "$scanner" client-header "$xdg_xml"   "$BUILD_DIR/gpanel/xdg-shell-client-protocol.h"
    "$scanner" private-code  "$xdg_xml"   "$BUILD_DIR/gpanel/xdg-shell-protocol.c"
    "$scanner" client-header "$proto_xml" "$BUILD_DIR/gpanel/wlr-layer-shell-unstable-v1-client-protocol.h"
    "$scanner" private-code  "$proto_xml" "$BUILD_DIR/gpanel/wlr-layer-shell-unstable-v1-protocol.c"

    "${DISTRO_TGT}-gcc" -O2 -Wall -Wextra \
        --sysroot="$SYSROOT_DIR" \
        -I"$BUILD_DIR/gpanel" \
        $("$pc" --cflags wayland-client cairo pangocairo) \
        "$DISTRO_ROOT/src/gpanel.c" \
        "$BUILD_DIR/gpanel/xdg-shell-protocol.c" \
        "$BUILD_DIR/gpanel/wlr-layer-shell-unstable-v1-protocol.c" \
        $("$pc" --libs wayland-client cairo pangocairo) \
        -Wl,-rpath-link,"$SYSROOT_DIR/usr/lib" \
        -o "$NATIVE_ROOTFS/usr/bin/gpanel"
}

apply_ui_configs() {
    echo "[UI] Applying Swiss-Grid Monochrome theme and user configs..."
    chmod 0755 "$OVERLAY_DIR/usr/bin/welcome-banner"
    mkdir -p "$NATIVE_ROOTFS/home/user/.config/labwc" "$NATIVE_ROOTFS/etc/xdg/labwc"
    cp -a "$OVERLAY_DIR"/. "$NATIVE_ROOTFS/"
    cp -a "$OVERLAY_DIR/etc/labwc"/. "$NATIVE_ROOTFS/home/user/.config/labwc/"
}

sync_to_disk() {
    if [[ ! -f "$DISK_IMG" ]]; then
        echo "Error: Missing $DISK_IMG" >&2
        exit 1
    fi
    echo "[DISK] Attaching $DISK_IMG via losetup..."
    LOOP_DEV="$(sudo losetup --find --show --partscan "$DISK_IMG")"
    [[ -n "$LOOP_DEV" ]] || { echo "Error: losetup failed" >&2; exit 1; }
    sudo partprobe "$LOOP_DEV" 2>/dev/null || true
    sleep 0.5
    local part_root="${LOOP_DEV}p3"
    mkdir -p "$MNT_ROOT"
    sudo mount "$part_root" "$MNT_ROOT"

    sudo rsync -a --delete \
        --exclude='/boot' --exclude='/mnt' --exclude='/dev' --exclude='/proc' --exclude='/sys' \
        "$NATIVE_ROOTFS"/ "$MNT_ROOT/"

    sudo cp "$IMAGES_DIR/bzImage" "$MNT_ROOT/boot/vmlinuz"
    sudo cp "$IMAGES_DIR/initramfs.cpio.gz" "$MNT_ROOT/boot/initramfs.cpio.gz"
    sudo chown -R 0:0 "$MNT_ROOT"
    sudo chown -R 1000:1000 "$MNT_ROOT/home/user"
    sudo chmod 0600 "$MNT_ROOT/etc/shadow"
    sudo chmod 0700 "$MNT_ROOT/root/.ssh"
    sudo chmod 0600 "$MNT_ROOT/root/.ssh/authorized_keys"
    sudo chmod 1777 "$MNT_ROOT/tmp"
    sudo chmod 4755 "$MNT_ROOT/usr/bin/passwd" "$MNT_ROOT/usr/bin/su"
    sudo ldconfig -r "$MNT_ROOT"
    sync
    echo "[OK] Synced UI rootfs onto $DISK_IMG"
}

main() {
    mkdir -p "$BUILD_DIR"
    build_swaybg
    build_bemenu
    build_gpanel
    apply_ui_configs

    if [[ "${1:-}" != "--no-sync" ]]; then
        sync_to_disk
    fi
    "$DISTRO_ROOT/scripts/07-build-live-iso.sh"
}

main "$@"

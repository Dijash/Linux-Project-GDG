#!/usr/bin/env bash
# ==============================================================================
# Stage 11: Desktop Polish (nano + nnn + updated gpanel + wallpaper + ISO)
# ==============================================================================
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SOURCES_DIR="${SOURCES_DIR:-$DISTRO_ROOT/sources}"
BUILD_DIR="${BUILD_DIR:-$DISTRO_ROOT/build}"
SYSROOT_DIR="${SYSROOT_DIR:-$BUILD_DIR/sysroot}"
NATIVE_ROOTFS="${NATIVE_ROOT:-$BUILD_DIR/rootfs-native}"
OVERLAY_DIR="${OVERLAY_DIR:-$DISTRO_ROOT/rootfs-overlay}"
IMAGES_DIR="${IMAGES_DIR:-$DISTRO_ROOT/images}"
TOOLS_DIR="${TOOLS_DIR:-$DISTRO_ROOT/tools}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-linux-musl}"
DISK_IMG="${DISK_IMG:-$IMAGES_DIR/disk.img}"
MNT_ROOT="${MNT_ROOT:-/mnt/custom-linux-root}"
JOBS="${JOBS:-$(nproc)}"

NANO_VER="8.2"
NANO_URL="https://ftpmirror.gnu.org/nano/nano-${NANO_VER}.tar.xz"
NANO_SHA256="d5ad07dd862facae03051c54c6535e54c7ed7407318783fcad1ad2d7076fffeb"

NNN_VER="5.0"
NNN_URL="https://github.com/jarun/nnn/archive/refs/tags/v${NNN_VER}.tar.gz"
NNN_SHA256="31e8fd85f3dd7ab2bf0525c3c0926269a1e6d35a5343a6714315642370d8605a"

LOOP_DEV=""
cleanup() {
    set +e
    if mountpoint -q "$MNT_ROOT" 2>/dev/null; then
        sudo umount -R "$MNT_ROOT"
    fi
    if [[ -n "$LOOP_DEV" ]]; then
        sudo losetup -d "$LOOP_DEV" 2>/dev/null || true
    fi
}
trap cleanup EXIT

download_and_verify() {
    local url="$1" file="$2" sha="$3"
    if [[ ! -f "$file" ]]; then
        curl -fL --retry 3 -o "$file" "$url"
    fi
    echo "$sha  $file" | sha256sum -c -
}

build_nano() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/nano" ]]; then
        echo "[POLISH] nano already installed, skipping."
        return
    fi
    echo "[POLISH] Cross-compiling nano-${NANO_VER}..."
    local work="$BUILD_DIR/nano-${NANO_VER}"
    rm -rf "$work"
    tar -xf "$SOURCES_DIR/nano-${NANO_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$work" >/dev/null

    CC="${DISTRO_TGT}-gcc" \
    CFLAGS="-O2 --sysroot=$SYSROOT_DIR" \
    CPPFLAGS="-I$SYSROOT_DIR/usr/include -I$SYSROOT_DIR/usr/include/ncursesw" \
    LDFLAGS="-L$SYSROOT_DIR/usr/lib --sysroot=$SYSROOT_DIR" \
    ac_cv_func_malloc_0_nonnull=yes \
    ac_cv_func_realloc_0_nonnull=yes \
    ./configure \
        --host="$DISTRO_TGT" \
        --prefix=/usr \
        --disable-nls \
        --disable-speller \
        --disable-justify \
        --disable-histories

    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install-strip
    popd >/dev/null
}

build_nnn() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/nnn" ]]; then
        echo "[POLISH] nnn already installed, skipping."
        return
    fi
    echo "[POLISH] Cross-compiling nnn-${NNN_VER}..."
    local work="$BUILD_DIR/nnn-${NNN_VER}"
    rm -rf "$work"
    tar -xf "$SOURCES_DIR/nnn-${NNN_VER}.tar.gz" -C "$BUILD_DIR"
    pushd "$work" >/dev/null

    make -j"$JOBS" \
        CC="${DISTRO_TGT}-gcc" \
        O_NORL=1 \
        CFLAGS_OPTIMIZATION="-O2 --sysroot=$SYSROOT_DIR" \
        CPPFLAGS="-DNORL -I$SYSROOT_DIR/usr/include -I$SYSROOT_DIR/usr/include/ncursesw" \
        LDFLAGS="-L$SYSROOT_DIR/usr/lib --sysroot=$SYSROOT_DIR -lncursesw -lpthread"

    make DESTDIR="$NATIVE_ROOTFS" PREFIX=/usr install
    "${DISTRO_TGT}-strip" "$NATIVE_ROOTFS/usr/bin/nnn"
    popd >/dev/null
}

rebuild_gpanel() {
    echo "[POLISH] Rebuilding interactive gpanel..."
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
    "${DISTRO_TGT}-strip" "$NATIVE_ROOTFS/usr/bin/gpanel"
}

stage_configs() {
    echo "[POLISH] Staging runtime libs and rootfs-overlay into $NATIVE_ROOTFS..."
    mkdir -p "$NATIVE_ROOTFS/usr/lib"
    cp -a "$SYSROOT_DIR/usr/lib/libncurses"*.so* "$NATIVE_ROOTFS/usr/lib/"
    chmod 0644 "$NATIVE_ROOTFS/etc/sudoers" 2>/dev/null || true
    mkdir -p "$NATIVE_ROOTFS/home/user/.config/labwc" "$NATIVE_ROOTFS/home/user/.config/sway" "$NATIVE_ROOTFS/etc/sway"
    cp -a "$OVERLAY_DIR"/. "$NATIVE_ROOTFS/"
    cp -a "$OVERLAY_DIR/etc/labwc"/. "$NATIVE_ROOTFS/home/user/.config/labwc/"
    cp -a "$OVERLAY_DIR/etc/sway/config" "$NATIVE_ROOTFS/home/user/.config/sway/config"
    chmod 4755 "$NATIVE_ROOTFS/usr/bin/sudo"
    chmod 0440 "$NATIVE_ROOTFS/etc/sudoers"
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
    sudo chmod 0440 "$MNT_ROOT/etc/sudoers"
    sudo chmod 0700 "$MNT_ROOT/root/.ssh"
    sudo chmod 0600 "$MNT_ROOT/root/.ssh/authorized_keys"
    sudo chmod 1777 "$MNT_ROOT/tmp"
    sudo chmod 4755 "$MNT_ROOT/usr/bin/sudo" "$MNT_ROOT/usr/bin/passwd" "$MNT_ROOT/usr/bin/su"
    sudo ldconfig -r "$MNT_ROOT"
    sync
    echo "[OK] Synced desktop polish onto $DISK_IMG"
}

main() {
    mkdir -p "$SOURCES_DIR" "$BUILD_DIR"
    download_and_verify "$NANO_URL" "$SOURCES_DIR/nano-${NANO_VER}.tar.xz" "$NANO_SHA256"
    download_and_verify "$NNN_URL"  "$SOURCES_DIR/nnn-${NNN_VER}.tar.gz"  "$NNN_SHA256"

    build_nano
    build_nnn
    rebuild_gpanel
    stage_configs

    if [[ "${1:-}" != "--no-sync" ]]; then
        sync_to_disk
    fi
    "$DISTRO_ROOT/scripts/07-build-live-iso.sh"
}

main "$@"

#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"
SOURCES_DIR="$DISTRO_ROOT/sources"
TOOLS_DIR="$DISTRO_ROOT/tools"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
BUILD_DIR="$DISTRO_ROOT/build/ux"
NATIVE_ROOTFS="$DISTRO_ROOT/build/rootfs-native"
OVERLAY_DIR="$DISTRO_ROOT/rootfs-overlay"
IMAGES_DIR="$DISTRO_ROOT/images"
DISK_IMG="$IMAGES_DIR/disk.img"
MNT_ROOT="$DISTRO_ROOT/build/mnt-root"
MESON_CROSS="$DISTRO_ROOT/config/meson-cross.txt"
JOBS="$(nproc)"
LOOP_DEV=""

export PATH="$TOOLS_DIR/bin:/usr/local/bin:/usr/bin:/bin"

SUDO_VER="1.9.16p2"
SUDO_URL="https://www.sudo.ws/dist/sudo-${SUDO_VER}.tar.gz"
SUDO_SHA256="976aa56d3e3b2a75593307864288addb748c9c136e25d95a9cc699aafa77239c"

JSONC_VER="0.18"
JSONC_URL="https://s3.amazonaws.com/json-c_releases/releases/json-c-${JSONC_VER}.tar.gz"
JSONC_SHA256="876ab046479166b869afc6896d288183bbc0e5843f141200c677b3e8dfb11724"

SWAY_VER="1.10"
SWAY_URL="https://github.com/swaywm/sway/releases/download/${SWAY_VER}/sway-${SWAY_VER}.tar.gz"
SWAY_SHA256="7472a7f11150212e0bed0bd0af9f591c9caac9f9ea87c35486e475a21f5ce81f"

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

download_and_verify() {
    local url="$1" dest="$2" sha256="$3"
    if [[ -f "$dest" ]] && echo "$sha256  $dest" | sha256sum -c - >/dev/null 2>&1; then
        echo "[OK] Verified $(basename "$dest")"
        return 0
    fi
    rm -f "$dest"
    curl -fL --retry 3 -o "$dest" "$url"
    echo "$sha256  $dest" | sha256sum -c - >/dev/null
}

build_sudo() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/sudo" ]]; then
        echo "[SKIP] sudo already installed"
        return 0
    fi
    echo "[UX] Cross-compiling sudo-${SUDO_VER}..."
    local src="$BUILD_DIR/sudo-${SUDO_VER}"
    rm -rf "$src" && mkdir -p "$src"
    tar -xf "$SOURCES_DIR/sudo-${SUDO_VER}.tar.gz" -C "$src" --strip-components=1
    pushd "$src" >/dev/null
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --sysconfdir=/etc \
        --libexecdir=/usr/lib \
        --with-rundir=/run/sudo \
        --with-vardir=/var/db/sudo \
        --without-pam \
        --without-sendmail \
        --disable-openssl \
        --disable-nls \
        ac_cv_func_getentropy=yes \
        --with-passprompt="[sudo] password for %p: "
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" INSTALL_OWNER="" install
    popd >/dev/null
    rm -rf "$src"
}

build_jsonc() {
    if [[ -f "$SYSROOT_DIR/usr/lib/libjson-c.so" ]]; then
        echo "[SKIP] json-c already installed"
        return 0
    fi
    echo "[UX] Cross-compiling json-c-${JSONC_VER}..."
    local src="$BUILD_DIR/json-c-${JSONC_VER}"
    rm -rf "$src" && mkdir -p "$src"
    tar -xf "$SOURCES_DIR/json-c-${JSONC_VER}.tar.gz" -C "$src" --strip-components=1
    pushd "$src" >/dev/null
    cmake -B build \
        -DCMAKE_SYSTEM_NAME=Linux \
        -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
        -DCMAKE_C_COMPILER="${TOOLS_DIR}/bin/${DISTRO_TGT}-gcc" \
        -DCMAKE_SYSROOT="$SYSROOT_DIR" \
        -DCMAKE_INSTALL_PREFIX=/usr \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DBUILD_SHARED_LIBS=ON \
        -DBUILD_TESTING=OFF \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5
    cmake --build build -j"$JOBS"
    DESTDIR="$SYSROOT_DIR" cmake --install build
    DESTDIR="$NATIVE_ROOTFS" cmake --install build
    popd >/dev/null
    rm -rf "$src"
}

build_sway() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/sway" ]]; then
        echo "[SKIP] sway already installed"
        return 0
    fi
    echo "[UX] Cross-compiling sway-${SWAY_VER}..."
    local src="$BUILD_DIR/sway-${SWAY_VER}"
    rm -rf "$src" && mkdir -p "$src"
    tar -xf "$SOURCES_DIR/sway-${SWAY_VER}.tar.gz" -C "$src" --strip-components=1
    pushd "$src" >/dev/null
    meson setup build --prefix=/usr --cross-file="$MESON_CROSS" \
        --build.pkg-config-path="$TOOLS_DIR/lib/pkgconfig" \
        -Dgdk-pixbuf=disabled \
        -Dman-pages=disabled \
        -Dtray=disabled \
        -Dwerror=false
    ninja -C build -j"$JOBS"
    DESTDIR="$NATIVE_ROOTFS" ninja -C build install
    popd >/dev/null
    rm -rf "$src"
}

rebuild_gpanel() {
    echo "[UX] Rebuilding interactive gpanel (with workspaces 1..5, APPS, PWR)..."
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

stage_ux_configs() {
    chmod 0755 "$OVERLAY_DIR/usr/bin/welcome-banner"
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
    echo "[OK] Synced Sway + sudo + UX upgrades onto $DISK_IMG"
}

main() {
    mkdir -p "$SOURCES_DIR" "$BUILD_DIR"
    download_and_verify "$SUDO_URL"  "$SOURCES_DIR/sudo-${SUDO_VER}.tar.gz"   "$SUDO_SHA256"
    download_and_verify "$JSONC_URL" "$SOURCES_DIR/json-c-${JSONC_VER}.tar.gz" "$JSONC_SHA256"
    download_and_verify "$SWAY_URL"  "$SOURCES_DIR/sway-${SWAY_VER}.tar.gz"   "$SWAY_SHA256"

    build_sudo
    build_jsonc
    build_sway
    rebuild_gpanel
    stage_ux_configs

    if [[ "${1:-}" != "--no-sync" ]]; then
        sync_to_disk
    fi
    "$DISTRO_ROOT/scripts/07-build-live-iso.sh"
}

main "$@"

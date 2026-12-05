#!/usr/bin/env bash
# ==============================================================================
# Stage 13: OOBE Splash, makepkg/AUR Dev Stack, DBus/ALSA, and VS Code Repo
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
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"
DISK_IMG="${DISK_IMG:-$IMAGES_DIR/disk.img}"
MNT_ROOT="${MNT_ROOT:-/mnt/custom-linux-root}"
JOBS="${JOBS:-$(nproc)}"

export PATH="$TOOLS_DIR/bin:$PATH"

PATCH_VER="2.7.6"
PATCH_SHA256="ac610bda97abe0d9f6b7c963255a11dcb196c25e337c61f94e4778d632f1d8fd"

PKGCONF_VER="2.3.0"
PKGCONF_SHA256="3a9080ac51d03615e7c1910a0a2a8df08424892b5f13b0628a204d3fcce0ea8b"

FAKEROOT_VER="1.37.1.1"
FAKEROOT_SHA256="86b0b75bf319ca42e525c098675b6ed10a06b76e69ec9ccf20ef5e03883b3a14"

MAKE_VER="4.4.1"
MAKE_SHA256="dd16fb1d67bfab79a72f5e8390735c49e3e8e70b4945a15ab1f81ddb78658fb3"

GIT_VER="2.47.1"
GIT_SHA256="f3d8f9bb23ae392374e91cd9d395970dabc5b9c5ee72f39884613cd84a6ed310"

DBUS_VER="1.14.10"
DBUS_SHA256="ba1f21d2bd9d339da2d4aa8780c09df32fea87998b73da24f49ab9df1e36a50f"

ALSA_VER="1.2.13"
ALSA_SHA256="8c4ff37553cbe89618e187e4c779f71a9bb2a8b27b91f87ed40987cc9233d8f6"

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

build_splash() {
    echo "[OOBE] Building malik-splash framebuffer binary..."
    mkdir -p "$NATIVE_ROOTFS/usr/bin"
    "${DISTRO_TGT}-gcc" -O2 -Wall -Wextra \
        --sysroot="$SYSROOT_DIR" \
        "$DISTRO_ROOT/src/malik-splash.c" \
        -o "$NATIVE_ROOTFS/usr/bin/malik-splash"
    "${DISTRO_TGT}-strip" "$NATIVE_ROOTFS/usr/bin/malik-splash"
}

build_patch() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/patch" ]]; then echo "[SKIP] patch"; return; fi
    echo "[DEV] Cross-compiling patch-${PATCH_VER}..."
    echo "$PATCH_SHA256  $SOURCES_DIR/patch-${PATCH_VER}.tar.xz" | sha256sum -c -
    local src="$BUILD_DIR/patch-${PATCH_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/patch-${PATCH_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure --host="$DISTRO_TGT" --prefix=/usr
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install-strip
    popd >/dev/null
    rm -rf "$src"
}

build_pkgconf() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/pkgconf" ]]; then echo "[SKIP] pkgconf"; return; fi
    echo "[DEV] Cross-compiling pkgconf-${PKGCONF_VER}..."
    echo "$PKGCONF_SHA256  $SOURCES_DIR/pkgconf-${PKGCONF_VER}.tar.xz" | sha256sum -c -
    local src="$BUILD_DIR/pkgconf-${PKGCONF_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/pkgconf-${PKGCONF_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure --host="$DISTRO_TGT" --prefix=/usr --disable-static
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install-strip
    ln -sf pkgconf "$NATIVE_ROOTFS/usr/bin/pkg-config"
    popd >/dev/null
    rm -rf "$src"
}

build_fakeroot() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/fakeroot" ]]; then echo "[SKIP] fakeroot"; return; fi
    echo "[DEV] Cross-compiling fakeroot-${FAKEROOT_VER}..."
    echo "$FAKEROOT_SHA256  $SOURCES_DIR/fakeroot_${FAKEROOT_VER}.orig.tar.gz" | sha256sum -c -
    local src="$BUILD_DIR/fakeroot-${FAKEROOT_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/fakeroot_${FAKEROOT_VER}.orig.tar.gz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ac_cv_func_capset=no \
    ac_cv_header_sys_capability_h=no \
    ./configure --host="$DISTRO_TGT" --prefix=/usr --disable-static --with-ipc=sysv
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install-strip
    popd >/dev/null
    rm -rf "$src"
}

build_make() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/make" ]]; then echo "[SKIP] make"; return; fi
    echo "[DEV] Cross-compiling make-${MAKE_VER}..."
    echo "$MAKE_SHA256  $SOURCES_DIR/make-${MAKE_VER}.tar.gz" | sha256sum -c -
    local src="$BUILD_DIR/make-${MAKE_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/make-${MAKE_VER}.tar.gz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure --host="$DISTRO_TGT" --prefix=/usr --without-guile
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install-strip
    popd >/dev/null
    rm -rf "$src"
}

build_git() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/git" ]]; then echo "[SKIP] git"; return; fi
    echo "[DEV] Cross-compiling git-${GIT_VER}..."
    echo "$GIT_SHA256  $SOURCES_DIR/git-${GIT_VER}.tar.xz" | sha256sum -c -
    local src="$BUILD_DIR/git-${GIT_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/git-${GIT_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    make -j"$JOBS" \
        CC="${DISTRO_TGT}-gcc" \
        AR="${DISTRO_TGT}-ar" \
        prefix=/usr \
        NO_TCLTK=YesPlease \
        NO_GETTEXT=YesPlease \
        NO_PERL=YesPlease \
        NO_PYTHON=YesPlease \
        CURL_CONFIG=no \
        CURL_LDFLAGS="-lcurl" \
        CFLAGS="-O2 --sysroot=$SYSROOT_DIR -I$SYSROOT_DIR/usr/include" \
        LDFLAGS="--sysroot=$SYSROOT_DIR -L$SYSROOT_DIR/usr/lib -Wl,-rpath-link,$SYSROOT_DIR/usr/lib" \
        FREAD_READS_DIRECTORIES=UnfortunatelyYes \
        SNPRINTF_RETURNS_BOGUS=UnfortunatelyYes \
        all
    make DESTDIR="$NATIVE_ROOTFS" \
        CC="${DISTRO_TGT}-gcc" \
        AR="${DISTRO_TGT}-ar" \
        prefix=/usr \
        NO_TCLTK=YesPlease \
        NO_GETTEXT=YesPlease \
        NO_PERL=YesPlease \
        NO_PYTHON=YesPlease \
        CURL_CONFIG=no \
        CURL_LDFLAGS="-lcurl" \
        install
    "${DISTRO_TGT}-strip" "$NATIVE_ROOTFS/usr/bin/git" 2>/dev/null || true
    popd >/dev/null
    rm -rf "$src"
}

build_dbus() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/dbus-daemon" ]]; then echo "[SKIP] dbus"; return; fi
    echo "[RUNTIME] Cross-compiling dbus-${DBUS_VER}..."
    echo "$DBUS_SHA256  $SOURCES_DIR/dbus-${DBUS_VER}.tar.xz" | sha256sum -c -
    local src="$BUILD_DIR/dbus-${DBUS_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/dbus-${DBUS_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    PKG_CONFIG="$DISTRO_ROOT/scripts/cross-pkg-config.sh" \
    CPPFLAGS="-I$SYSROOT_DIR/usr/include" \
    LDFLAGS="-L$SYSROOT_DIR/usr/lib -Wl,-rpath-link,$SYSROOT_DIR/usr/lib" \
    ./configure \
        --host="$DISTRO_TGT" \
        --prefix=/usr \
        --sysconfdir=/etc \
        --localstatedir=/var \
        --disable-tests \
        --disable-doxygen-docs \
        --disable-xml-docs \
        --disable-systemd \
        --without-x \
        --with-system-socket=/run/dbus/system_bus_socket \
        --with-dbus-user=messagebus
    make -j"$JOBS"
    make DESTDIR="$SYSROOT_DIR" install
    make DESTDIR="$NATIVE_ROOTFS" install-strip
    popd >/dev/null
    rm -rf "$src"
}

build_alsa() {
    if [[ -f "$NATIVE_ROOTFS/usr/lib/libasound.so.2" ]]; then echo "[SKIP] alsa-lib"; return; fi
    echo "[RUNTIME] Cross-compiling alsa-lib-${ALSA_VER}..."
    echo "$ALSA_SHA256  $SOURCES_DIR/alsa-lib-${ALSA_VER}.tar.bz2" | sha256sum -c -
    local src="$BUILD_DIR/alsa-lib-${ALSA_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/alsa-lib-${ALSA_VER}.tar.bz2" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure --host="$DISTRO_TGT" --prefix=/usr --disable-python --disable-static
    make -j"$JOBS"
    make DESTDIR="$SYSROOT_DIR" install
    make DESTDIR="$NATIVE_ROOTFS" install-strip
    popd >/dev/null
    rm -rf "$src"
}

stage_all() {
    echo "[STAGE] Installing aur-helper and syncing rootfs-overlay..."
    local aur_pkg
    aur_pkg="$(ls -1 "$IMAGES_DIR/repo/aur-helper-"*.pkg.tar.zst 2>/dev/null | head -n 1 || true)"
    if [[ -f "$aur_pkg" ]]; then
        tar --zstd -xf "$aur_pkg" -C "$NATIVE_ROOTFS" --exclude='.PKGINFO'
    fi
    chmod 0644 "$NATIVE_ROOTFS/etc/sudoers" 2>/dev/null || true
    cp -a "$OVERLAY_DIR"/. "$NATIVE_ROOTFS/"
    mkdir -p "$NATIVE_ROOTFS/home/user/.config/sway" "$NATIVE_ROOTFS/home/user/.config/labwc" "$NATIVE_ROOTFS/home/user/.config/foot"
    cp -a "$OVERLAY_DIR/etc/sway/config" "$NATIVE_ROOTFS/home/user/.config/sway/config"
    cp -a "$OVERLAY_DIR/etc/labwc"/. "$NATIVE_ROOTFS/home/user/.config/labwc/"
    cp -a "$OVERLAY_DIR/etc/xdg/foot/foot.ini" "$NATIVE_ROOTFS/home/user/.config/foot/foot.ini"
    chmod 4755 "$NATIVE_ROOTFS/usr/bin/sudo"
    chmod 0440 "$NATIVE_ROOTFS/etc/sudoers"
}

sync_to_disk() {
    [[ -f "$DISK_IMG" ]] || { echo "Error: Missing $DISK_IMG" >&2; exit 1; }
    LOOP_DEV="$(sudo losetup --find --show --partscan "$DISK_IMG")"
    sudo partprobe "$LOOP_DEV" 2>/dev/null || true
    sleep 0.5
    sudo mkdir -p "$MNT_ROOT"
    sudo mount "${LOOP_DEV}p3" "$MNT_ROOT"
    sudo rsync -a --delete \
        --exclude='/boot' --exclude='/mnt' --exclude='/dev' --exclude='/proc' --exclude='/sys' \
        "$NATIVE_ROOTFS"/ "$MNT_ROOT/"
    sudo chown -R 0:0 "$MNT_ROOT"
    sudo chown -R 1000:1000 "$MNT_ROOT/home/user"
    sudo chmod 0600 "$MNT_ROOT/etc/shadow"
    sudo chmod 0440 "$MNT_ROOT/etc/sudoers"
    sudo chmod 4755 "$MNT_ROOT/usr/bin/sudo" "$MNT_ROOT/usr/bin/passwd" "$MNT_ROOT/usr/bin/su"
    sudo ldconfig -r "$MNT_ROOT"
    sync
    echo "[OK] Synced OOBE + dev/AUR stack onto $DISK_IMG"
}

main() {
    build_splash
    build_patch
    build_pkgconf
    build_fakeroot
    build_make
    build_git
    build_dbus
    build_alsa
    "$DISTRO_ROOT/scripts/pkg-build.sh" aur-helper base-devel visual-studio-code-bin
    stage_all
    if [[ "${1:-}" != "--no-sync" ]]; then
        sync_to_disk
    fi
    "$DISTRO_ROOT/scripts/07-build-live-iso.sh"
}

main "$@"

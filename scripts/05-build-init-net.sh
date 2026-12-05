#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"

SOURCES_DIR="$DISTRO_ROOT/sources"
TOOLS_DIR="$DISTRO_ROOT/tools"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
BUILD_DIR="$DISTRO_ROOT/build/init-net"
NATIVE_ROOTFS="$DISTRO_ROOT/build/rootfs-native"
OVERLAY_DIR="$DISTRO_ROOT/rootfs-overlay"
IMAGES_DIR="$DISTRO_ROOT/images"
DISK_IMG="$IMAGES_DIR/disk.img"
MNT_ROOT="$DISTRO_ROOT/build/mnt-root"
JOBS="$(nproc)"
LOOP_DEV=""

export PATH="$TOOLS_DIR/bin:$PATH"

SYSVINIT_VER="3.11"
SYSVINIT_URL="https://github.com/slicer69/sysvinit/releases/download/${SYSVINIT_VER}/sysvinit-${SYSVINIT_VER}.tar.xz"
SYSVINIT_SHA256="04f1b7d67413af1c09c41acc1e3ce946f2d0f7a1e47c9978744bc542864e13d4"

IPROUTE2_VER="6.12.0"
IPROUTE2_URL="https://cdn.kernel.org/pub/linux/utils/net/iproute2/iproute2-${IPROUTE2_VER}.tar.xz"
IPROUTE2_SHA256="bbd141ef7b5d0127cc2152843ba61f274dc32814fa3e0f13e7d07a080bef53d9"

DHCPCD_VER="10.1.0"
DHCPCD_URL="https://github.com/NetworkConfiguration/dhcpcd/releases/download/v${DHCPCD_VER}/dhcpcd-${DHCPCD_VER}.tar.xz"
DHCPCD_SHA256="abc307c63853da3199baa5c1e15fd5ede9d68d068b2a59ca14c5a6768e9cc3b7"

DROPBEAR_VER="2024.86"
DROPBEAR_URL="https://matt.ucc.asn.au/dropbear/releases/dropbear-${DROPBEAR_VER}.tar.bz2"
DROPBEAR_SHA256="e78936dffc395f2e0db099321d6be659190966b99712b55c530dd0a1822e0a5e"

LIBXCRYPT_VER="4.4.38"
LIBXCRYPT_URL="https://github.com/besser82/libxcrypt/releases/download/v${LIBXCRYPT_VER}/libxcrypt-${LIBXCRYPT_VER}.tar.xz"
LIBXCRYPT_SHA256="80304b9c306ea799327f01d9a7549bdb28317789182631f1b54f4511b4206dd6"

ZLIB_VER="1.3.1"
ZLIB_URL="https://github.com/madler/zlib/releases/download/v${ZLIB_VER}/zlib-${ZLIB_VER}.tar.gz"
ZLIB_SHA256="9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23"

SHADOW_VER="4.13"
SHADOW_URL="https://github.com/shadow-maint/shadow/releases/download/${SHADOW_VER}/shadow-${SHADOW_VER}.tar.xz"
SHADOW_SHA256="9afe245d79a2e7caac5f1ed62519b17416b057ec89df316df1c3935502f9dd2c"

PROCPS_VER="4.0.4"
PROCPS_URL="https://sourceforge.net/projects/procps-ng/files/Production/procps-ng-${PROCPS_VER}.tar.xz/download"
PROCPS_SHA256="22870d6feb2478adb617ce4f09a787addaf2d260c5a8aa7b17d889a962c5e42e"

CACERT_URL="https://curl.se/ca/cacert.pem"
CACERT_SHA256="e356a5219f234da64b8589947e3a6f1ed9fc0906358c8d354d804bf3c0ff2f12"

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

verify_sha256() {
    echo "$2  $1" | sha256sum -c -
}

download_file() {
    local url="$1"
    local dest="$2"
    local sha256="$3"
    if [[ -f "$dest" ]] && verify_sha256 "$dest" "$sha256" >/dev/null 2>&1; then
        echo "[OK] Verified $(basename "$dest")"
        return 0
    fi
    rm -f "$dest"
    echo "[DL] Downloading $(basename "$dest")..."
    curl -fL --retry 3 -o "$dest" "$url"
    verify_sha256 "$dest" "$sha256"
}

download_sources() {
    mkdir -p "$SOURCES_DIR" "$BUILD_DIR"
    download_file "$SYSVINIT_URL"  "$SOURCES_DIR/sysvinit-${SYSVINIT_VER}.tar.xz"   "$SYSVINIT_SHA256"
    download_file "$IPROUTE2_URL"  "$SOURCES_DIR/iproute2-${IPROUTE2_VER}.tar.xz"   "$IPROUTE2_SHA256"
    download_file "$DHCPCD_URL"    "$SOURCES_DIR/dhcpcd-${DHCPCD_VER}.tar.xz"       "$DHCPCD_SHA256"
    download_file "$DROPBEAR_URL"  "$SOURCES_DIR/dropbear-${DROPBEAR_VER}.tar.bz2"  "$DROPBEAR_SHA256"
    download_file "$LIBXCRYPT_URL" "$SOURCES_DIR/libxcrypt-${LIBXCRYPT_VER}.tar.xz" "$LIBXCRYPT_SHA256"
    download_file "$ZLIB_URL"      "$SOURCES_DIR/zlib-${ZLIB_VER}.tar.gz"           "$ZLIB_SHA256"
    download_file "$SHADOW_URL"    "$SOURCES_DIR/shadow-${SHADOW_VER}.tar.xz"       "$SHADOW_SHA256"
    download_file "$PROCPS_URL"    "$SOURCES_DIR/procps-ng-${PROCPS_VER}.tar.xz"   "$PROCPS_SHA256"
    download_file "$CACERT_URL"    "$SOURCES_DIR/cacert.pem"                        "$CACERT_SHA256"
}

build_libxcrypt() {
    if [[ -f "$NATIVE_ROOTFS/usr/lib/libcrypt.so.2" ]]; then
        echo "[SKIP] libxcrypt already installed"
        return 0
    fi
    echo "[INIT-NET] Cross-compiling libxcrypt-${LIBXCRYPT_VER}..."
    local src="$BUILD_DIR/libxcrypt-${LIBXCRYPT_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/libxcrypt-${LIBXCRYPT_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --enable-hashes=strong,glibc \
        --enable-obsolete-api=no \
        --disable-failure-tokens
    make -j"$JOBS"
    make DESTDIR="$SYSROOT_DIR" install
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

build_zlib() {
    if [[ -f "$NATIVE_ROOTFS/usr/lib/libz.so.1" ]]; then
        echo "[SKIP] zlib already installed"
        return 0
    fi
    echo "[INIT-NET] Cross-compiling zlib-${ZLIB_VER}..."
    local src="$BUILD_DIR/zlib-${ZLIB_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/zlib-${ZLIB_VER}.tar.gz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    CHOST="$DISTRO_TGT" ./configure --prefix=/usr
    make -j"$JOBS"
    make DESTDIR="$SYSROOT_DIR" install
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

build_sysvinit() {
    if [[ -x "$NATIVE_ROOTFS/usr/sbin/init" ]]; then
        echo "[SKIP] sysvinit already installed"
        return 0
    fi
    echo "[INIT-NET] Cross-compiling sysvinit-${SYSVINIT_VER}..."
    local src="$BUILD_DIR/sysvinit-${SYSVINIT_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/sysvinit-${SYSVINIT_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    make -C src -j"$JOBS" CC="${DISTRO_TGT}-gcc" DISTRO="" all
    install -d "$NATIVE_ROOTFS/usr/sbin" "$NATIVE_ROOTFS/usr/bin"
    for bin in init halt shutdown runlevel killall5 fstab-decode bootlogd; do
        if [[ -x "src/$bin" ]]; then
            install -m 0755 "src/$bin" "$NATIVE_ROOTFS/usr/sbin/$bin"
        fi
    done
    ln -snf halt "$NATIVE_ROOTFS/usr/sbin/reboot"
    ln -snf halt "$NATIVE_ROOTFS/usr/sbin/poweroff"
    ln -snf ../sbin/killall5 "$NATIVE_ROOTFS/usr/bin/pidof"
    popd >/dev/null
    rm -rf "$src"
}

build_iproute2() {
    if [[ -x "$NATIVE_ROOTFS/usr/sbin/ip" ]]; then
        echo "[SKIP] iproute2 already installed"
        return 0
    fi
    echo "[INIT-NET] Cross-compiling iproute2-${IPROUTE2_VER}..."
    local src="$BUILD_DIR/iproute2-${IPROUTE2_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/iproute2-${IPROUTE2_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    PKG_CONFIG=false HOSTCC=gcc CC="${DISTRO_TGT}-gcc" AR="${DISTRO_TGT}-ar" ./configure --prefix=/usr
    make -j"$JOBS" CC="${DISTRO_TGT}-gcc" AR="${DISTRO_TGT}-ar" HOSTCC=gcc SBINDIR=/usr/sbin
    make DESTDIR="$NATIVE_ROOTFS" SBINDIR=/usr/sbin install
    popd >/dev/null
    rm -rf "$src"
}

build_dhcpcd() {
    local dhcpcd_bin=""
    if [[ -x "$NATIVE_ROOTFS/usr/sbin/dhcpcd" ]]; then
        dhcpcd_bin="$NATIVE_ROOTFS/usr/sbin/dhcpcd"
    elif [[ -x "$NATIVE_ROOTFS/usr/bin/dhcpcd" ]]; then
        dhcpcd_bin="$NATIVE_ROOTFS/usr/bin/dhcpcd"
    fi
    if [[ -n "$dhcpcd_bin" ]] && ! strings "$dhcpcd_bin" 2>/dev/null | grep -q "privsep"; then
        echo "[SKIP] dhcpcd (--disable-privsep) already installed"
        return 0
    fi
    rm -f "$NATIVE_ROOTFS/usr/sbin/dhcpcd" "$NATIVE_ROOTFS/usr/bin/dhcpcd"
    echo "[INIT-NET] Cross-compiling dhcpcd-${DHCPCD_VER} (--disable-privsep)..."
    local src="$BUILD_DIR/dhcpcd-${DHCPCD_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/dhcpcd-${DHCPCD_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --sbindir=/usr/sbin \
        --bindir=/usr/bin \
        --libexecdir=/usr/lib/dhcpcd \
        --sysconfdir=/etc \
        --rundir=/run \
        --dbdir=/var/lib/dhcpcd \
        --disable-privsep \
        --without-udev
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

build_dropbear() {
    if [[ -x "$NATIVE_ROOTFS/usr/sbin/dropbear" ]]; then
        echo "[SKIP] dropbear already installed"
        return 0
    fi
    echo "[INIT-NET] Cross-compiling dropbear-${DROPBEAR_VER}..."
    local src="$BUILD_DIR/dropbear-${DROPBEAR_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/dropbear-${DROPBEAR_VER}.tar.bz2" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --sbindir=/usr/sbin \
        --bindir=/usr/bin \
        --with-zlib="$SYSROOT_DIR/usr"
    make -j"$JOBS" PROGRAMS="dropbear dbclient dropbearkey scp"
    make PROGRAMS="dropbear dbclient dropbearkey scp" DESTDIR="$NATIVE_ROOTFS" install
    ln -snf dbclient "$NATIVE_ROOTFS/usr/bin/ssh"
    popd >/dev/null
    rm -rf "$src"
}

build_shadow() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/login" ]]; then
        echo "[SKIP] shadow already installed"
        return 0
    fi
    echo "[INIT-NET] Cross-compiling shadow-${SHADOW_VER}..."
    local src="$BUILD_DIR/shadow-${SHADOW_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/shadow-${SHADOW_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --sbindir=/usr/sbin \
        --bindir=/usr/bin \
        --sysconfdir=/etc \
        --without-libpam \
        --without-selinux \
        --without-acl \
        --without-attr \
        --without-nscd \
        --disable-man \
        --with-group-name-max-length=32
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

build_procps() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/ps" ]]; then
        echo "[SKIP] procps-ng already installed"
        return 0
    fi
    echo "[INIT-NET] Cross-compiling procps-ng-${PROCPS_VER}..."
    local src="$BUILD_DIR/procps-ng-${PROCPS_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/procps-ng-${PROCPS_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --without-ncurses \
        --disable-kill
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

install_ca_certs() {
    echo "[INIT-NET] Installing Mozilla CA certificates..."
    mkdir -p "$NATIVE_ROOTFS/etc/ssl/certs"
    install -m 0644 "$SOURCES_DIR/cacert.pem" "$NATIVE_ROOTFS/etc/ssl/certs/ca-certificates.crt"
    ln -snf certs/ca-certificates.crt "$NATIVE_ROOTFS/etc/ssl/cert.pem"
}

stage_overlay_and_dirs() {
    chmod 0755 "$OVERLAY_DIR/etc/rc.d/rcS" "$OVERLAY_DIR/etc/rc.d/rc"
    mkdir -p "$NATIVE_ROOTFS"/{home/user,var/log,var/run,var/lib/dhcpcd,etc/dropbear}
    cp -a "$OVERLAY_DIR"/. "$NATIVE_ROOTFS/"
    echo "[OK] Staged init, networking, SSH, and overlay into $NATIVE_ROOTFS"
}

sync_to_disk() {
    if [[ ! -f "$DISK_IMG" ]]; then
        echo "Error: Missing $DISK_IMG. Run scripts/02-build-disk.sh first." >&2
        exit 1
    fi

    echo "[DISK] Attaching $DISK_IMG via losetup..."
    LOOP_DEV="$(sudo losetup --find --show --partscan "$DISK_IMG")"
    if [[ -z "$LOOP_DEV" ]]; then
        echo "Error: losetup failed to attach $DISK_IMG" >&2
        exit 1
    fi
    sudo partprobe "$LOOP_DEV" 2>/dev/null || true
    sleep 0.5

    local part_root="${LOOP_DEV}p3"
    if [[ ! -b "$part_root" ]]; then
        echo "Error: Root partition $part_root not found." >&2
        exit 1
    fi

    mkdir -p "$MNT_ROOT"
    sudo mount "$part_root" "$MNT_ROOT"

    echo "[SYNC] Rsyncing updated rootfs onto $part_root (preserving /boot)..."
    sudo rsync -a --delete \
        --exclude='/boot' \
        --exclude='/mnt' \
        --exclude='/dev' \
        --exclude='/proc' \
        --exclude='/sys' \
        "$NATIVE_ROOTFS"/ "$MNT_ROOT/"

    sudo mkdir -p "$MNT_ROOT"/{boot,dev,proc,sys,mnt/root}
    sudo cp "$IMAGES_DIR/initramfs.cpio.gz" "$MNT_ROOT/boot/initramfs.cpio.gz"

    echo "[PERMS] Setting root ownership (0:0) and security permissions..."
    sudo chown -R 0:0 "$MNT_ROOT"
    sudo chown -R 1000:1000 "$MNT_ROOT/home/user"
    sudo chmod 0600 "$MNT_ROOT/etc/shadow"
    sudo chmod 1777 "$MNT_ROOT/tmp"
    sudo chmod 4755 "$MNT_ROOT/usr/bin/passwd" "$MNT_ROOT/usr/bin/su"

    sudo ldconfig -r "$MNT_ROOT"
    sync
    echo "[OK] Disk image updated with SysVinit, iproute2, dhcpcd, Dropbear SSH, and multi-user auth."
}

main() {
    if [[ ! -x "$TOOLS_DIR/bin/${DISTRO_TGT}-gcc" || ! -f "$NATIVE_ROOTFS/usr/lib/libc.so.6" ]]; then
        echo "Error: Phase 3 userspace/toolchain not found. Run scripts/03-build-toolchain.sh and 04-build-userspace.sh first." >&2
        exit 1
    fi

    download_sources
    build_libxcrypt
    build_zlib
    build_sysvinit
    build_iproute2
    build_dhcpcd
    build_dropbear
    build_shadow
    build_procps
    install_ca_certs
    stage_overlay_and_dirs
    if [[ "${1:-}" != "--no-sync" ]]; then
        sync_to_disk
    fi
}

main "$@"

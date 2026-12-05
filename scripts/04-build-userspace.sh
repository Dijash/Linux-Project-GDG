#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"
KERNEL_VERSION="${KERNEL_VERSION:-6.18.66}"

SOURCES_DIR="$DISTRO_ROOT/sources"
TOOLS_DIR="$DISTRO_ROOT/tools"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
BUILD_DIR="$DISTRO_ROOT/build/userspace"
NATIVE_ROOTFS="$DISTRO_ROOT/build/rootfs-native"
OVERLAY_DIR="$DISTRO_ROOT/rootfs-overlay"
IMAGES_DIR="$DISTRO_ROOT/images"
DISK_IMG="$IMAGES_DIR/disk.img"
MNT_ROOT="$DISTRO_ROOT/build/mnt-root"
JOBS="$(nproc)"
LOOP_DEV=""

export PATH="$TOOLS_DIR/bin:$PATH"

GLIBC_VER="2.41"
BASH_VER="5.2.37"
COREUTILS_VER="9.6"
UTIL_LINUX_VER="2.40.4"
GREP_VER="3.11"
SED_VER="4.9"
GAWK_VER="5.3.1"
FINDUTILS_VER="4.10.0"
FILE_VER="5.46"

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

require_toolchain() {
    if [[ ! -x "$TOOLS_DIR/bin/${DISTRO_TGT}-gcc" || ! -f "$SYSROOT_DIR/usr/lib/libc.so.6" ]]; then
        echo "Error: Cross-toolchain not found. Run scripts/03-build-toolchain.sh first." >&2
        exit 1
    fi
}

init_native_rootfs() {
    mkdir -p "$BUILD_DIR" "$NATIVE_ROOTFS"/{etc,var,tmp,root,dev,proc,sys,mnt/root,usr/{bin,lib,sbin,include}}
    chmod 1777 "$NATIVE_ROOTFS/tmp"
    for dir in bin lib sbin; do
        ln -snf "usr/$dir" "$NATIVE_ROOTFS/$dir"
    done
    ln -snf "usr/lib" "$NATIVE_ROOTFS/lib64"
}

install_glibc_and_headers() {
    if [[ -f "$NATIVE_ROOTFS/usr/lib/libc.so.6" ]]; then
        echo "[SKIP] Target glibc already installed in $NATIVE_ROOTFS"
        return 0
    fi
    echo "[USERSPACE] Installing kernel headers and glibc ${GLIBC_VER} into $NATIVE_ROOTFS..."
    cp -a "$SYSROOT_DIR/usr/include"/* "$NATIVE_ROOTFS/usr/include/" 2>/dev/null || true

    local src="$BUILD_DIR/glibc-${GLIBC_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/glibc-${GLIBC_VER}.tar.xz" -C "$BUILD_DIR"
    mkdir -p "$src/build"
    pushd "$src/build" >/dev/null
    echo "rootsbindir=/usr/sbin" > configparms
    ../configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --build="$("$src/scripts/config.guess")" \
        --enable-kernel=5.4 \
        --with-headers="$SYSROOT_DIR/usr/include" \
        --disable-nscd \
        libc_cv_slibdir=/usr/lib
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install
    sed '/RTLDLIST=/s@/usr@@g' -i "$NATIVE_ROOTFS/usr/bin/ldd"
    popd >/dev/null
    rm -rf "$src"
}

build_autotools_pkg() {
    local name="$1"
    local tarball="$2"
    local check_bin="$3"
    shift 3

    if [[ -x "$NATIVE_ROOTFS/usr/bin/$check_bin" || -x "$NATIVE_ROOTFS/usr/sbin/$check_bin" ]]; then
        echo "[SKIP] $name already installed"
        return 0
    fi

    echo "[USERSPACE] Cross-compiling $name..."
    local src="$BUILD_DIR/${name}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/$tarball" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        "$@"
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

build_file_pkg() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/file" ]]; then
        echo "[SKIP] file-${FILE_VER} already installed"
        return 0
    fi

    echo "[USERSPACE] Building host file-${FILE_VER} helper and cross-compiling target file..."
    local host_src="$BUILD_DIR/file-host-${FILE_VER}"
    local host_prefix="$BUILD_DIR/file-host-inst"
    rm -rf "$host_src" "$host_prefix"
    mkdir -p "$host_src"
    tar -xf "$SOURCES_DIR/file-${FILE_VER}.tar.gz" -C "$host_src" --strip-components=1
    pushd "$host_src" >/dev/null
    CC=gcc ./configure --disable-bzlib --disable-libseccomp --disable-xzlib --disable-zlib
    make -j"$JOBS"
    make DESTDIR="$host_prefix" install
    popd >/dev/null

    local src="$BUILD_DIR/file-${FILE_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/file-${FILE_VER}.tar.gz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    FILE_COMPILE="$host_prefix/usr/local/bin/file" ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --disable-bzlib \
        --disable-libseccomp \
        --disable-xzlib \
        --disable-zlib
    make -j"$JOBS" FILE_COMPILE="$host_prefix/usr/local/bin/file"
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src" "$host_src" "$host_prefix"
}

finalize_rootfs() {
    ln -snf bash "$NATIVE_ROOTFS/usr/bin/sh"
    if [[ -d "$OVERLAY_DIR" ]]; then
        cp -a "$OVERLAY_DIR"/. "$NATIVE_ROOTFS/"
    fi
    echo "[OK] Native userspace staged at $NATIVE_ROOTFS"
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

    echo "[SYNC] Rsyncing native userspace onto $part_root (preserving /boot)..."
    sudo rsync -a --delete \
        --exclude='/boot' \
        --exclude='/mnt' \
        --exclude='/dev' \
        --exclude='/proc' \
        --exclude='/sys' \
        "$NATIVE_ROOTFS"/ "$MNT_ROOT/"

    sudo mkdir -p "$MNT_ROOT"/{boot,dev,proc,sys,mnt/root}
    sudo ldconfig -r "$MNT_ROOT"
    sync
    echo "[OK] Disk image updated with native dynamically linked userspace."
}

main() {
    require_toolchain
    init_native_rootfs
    install_glibc_and_headers

    build_autotools_pkg "bash-${BASH_VER}" "bash-${BASH_VER}.tar.gz" "bash" \
        --without-bash-malloc ac_cv_func_mmap_fixed_mapped=yes CFLAGS="-O2 -Wno-implicit-function-declaration"
    build_autotools_pkg "coreutils-${COREUTILS_VER}" "coreutils-${COREUTILS_VER}.tar.xz" "ls" \
        --enable-no-install-program=kill,uptime
    build_autotools_pkg "util-linux-${UTIL_LINUX_VER}" "util-linux-${UTIL_LINUX_VER}.tar.xz" "mount" \
        --bindir=/usr/bin --sbindir=/usr/sbin --libdir=/lib \
        --disable-makeinstall-chown \
        --disable-all-programs --enable-mount --enable-losetup \
        --enable-blkid --enable-libblkid --enable-libuuid --enable-libmount \
        --enable-libsmartcols --enable-agetty --enable-switch_root \
        --without-python --without-systemd --without-ncurses
    build_autotools_pkg "grep-${GREP_VER}" "grep-${GREP_VER}.tar.xz" "grep"
    build_autotools_pkg "sed-${SED_VER}" "sed-${SED_VER}.tar.xz" "sed"
    build_autotools_pkg "gawk-${GAWK_VER}" "gawk-${GAWK_VER}.tar.xz" "gawk"
    build_autotools_pkg "findutils-${FINDUTILS_VER}" "findutils-${FINDUTILS_VER}.tar.xz" "find"
    build_file_pkg

    finalize_rootfs
    sync_to_disk
}

main "$@"

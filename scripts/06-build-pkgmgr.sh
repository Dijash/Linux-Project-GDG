#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"

SOURCES_DIR="$DISTRO_ROOT/sources"
TOOLS_DIR="$DISTRO_ROOT/tools"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
BUILD_DIR="$DISTRO_ROOT/build/pkgmgr"
NATIVE_ROOTFS="$DISTRO_ROOT/build/rootfs-native"
OVERLAY_DIR="$DISTRO_ROOT/rootfs-overlay"
IMAGES_DIR="$DISTRO_ROOT/images"
DISK_IMG="$IMAGES_DIR/disk.img"
MNT_ROOT="$DISTRO_ROOT/build/mnt-root"
TEST_KEY="$DISTRO_ROOT/build/test_id_ed25519"
JOBS="$(nproc)"
LOOP_DEV=""

export PATH="$TOOLS_DIR/bin:$PATH"

ZSTD_VER="1.5.6"
ZSTD_URL="https://github.com/facebook/zstd/releases/download/v${ZSTD_VER}/zstd-${ZSTD_VER}.tar.gz"
ZSTD_SHA256="8c29e06cf42aacc1eafc4077ae2ec6c6fcb96a626157e0593d5e82a34fd403c1"

TAR_VER="1.35"
TAR_URL="https://ftp.gnu.org/gnu/tar/tar-${TAR_VER}.tar.xz"
TAR_SHA256="4d62ff37342ec7aed748535323930c7cf94acf71c3591882b26a7ea50f3edc16"

CURL_VER="8.11.1"
CURL_URL="https://curl.se/download/curl-${CURL_VER}.tar.xz"
CURL_SHA256="c7ca7db48b0909743eaef34250da02c19bc61d4f1dcedd6603f109409536ab56"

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
    download_file "$ZSTD_URL" "$SOURCES_DIR/zstd-${ZSTD_VER}.tar.gz" "$ZSTD_SHA256"
    download_file "$TAR_URL"  "$SOURCES_DIR/tar-${TAR_VER}.tar.xz"   "$TAR_SHA256"
    download_file "$CURL_URL" "$SOURCES_DIR/curl-${CURL_VER}.tar.xz" "$CURL_SHA256"
}

build_zstd() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/zstd" ]]; then
        echo "[SKIP] zstd already installed"
        return 0
    fi
    echo "[PKGMGR] Cross-compiling zstd-${ZSTD_VER}..."
    local src="$BUILD_DIR/zstd-${ZSTD_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/zstd-${ZSTD_VER}.tar.gz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    make -j"$JOBS" CC="${DISTRO_TGT}-gcc" AR="${DISTRO_TGT}-ar" PREFIX=/usr
    make DESTDIR="$NATIVE_ROOTFS" PREFIX=/usr install
    popd >/dev/null
    rm -rf "$src"
}

build_tar() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/tar" ]]; then
        echo "[SKIP] tar already installed"
        return 0
    fi
    echo "[PKGMGR] Cross-compiling tar-${TAR_VER}..."
    local src="$BUILD_DIR/tar-${TAR_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/tar-${TAR_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure --prefix=/usr --host="$DISTRO_TGT"
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

build_curl() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/curl" ]]; then
        echo "[SKIP] curl already installed"
        return 0
    fi
    echo "[PKGMGR] Cross-compiling curl-${CURL_VER}..."
    local src="$BUILD_DIR/curl-${CURL_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/curl-${CURL_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --without-ssl \
        --without-libpsl \
        --disable-ldap \
        --with-zlib="$SYSROOT_DIR/usr"
    make -j"$JOBS"
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

stage_gpkg_and_ssh_key() {
    chmod 0755 "$OVERLAY_DIR/usr/bin/gpkg" "$OVERLAY_DIR/usr/bin/system-update"
    mkdir -p "$NATIVE_ROOTFS/var/lib/gpkg/db" "$NATIVE_ROOTFS/etc/gpkg" "$NATIVE_ROOTFS/root/.ssh"
    chmod 0644 "$NATIVE_ROOTFS/etc/sudoers" 2>/dev/null || true
    cp -a "$OVERLAY_DIR"/. "$NATIVE_ROOTFS/"
    [[ -f "$NATIVE_ROOTFS/etc/sudoers" ]] && chmod 0440 "$NATIVE_ROOTFS/etc/sudoers"

    if [[ ! -f "$TEST_KEY" ]]; then
        ssh-keygen -t ed25519 -N "" -f "$TEST_KEY" -q
    fi
    cp "${TEST_KEY}.pub" "$NATIVE_ROOTFS/root/.ssh/authorized_keys"
    chmod 0700 "$NATIVE_ROOTFS/root/.ssh"
    chmod 0600 "$NATIVE_ROOTFS/root/.ssh/authorized_keys"
    echo "[OK] Staged gpkg, repos.conf, and test SSH key into $NATIVE_ROOTFS"
}

seed_base_pkg_db() {
    local repo_dir="$IMAGES_DIR/repo"
    local db_dir="$NATIVE_ROOTFS/var/lib/gpkg/db"
    mkdir -p "$db_dir"
    for pkg in base-kernel base-desktop; do
        local recipe="$DISTRO_ROOT/packages/$pkg/recipe.sh"
        [[ -f "$recipe" ]] || continue
        local ver desc deps archive
        ver="$(bash -c "source \"$recipe\"; echo \"\$PKG_VER\"")"
        desc="$(bash -c "source \"$recipe\"; echo \"\$PKG_DESC\"")"
        deps="$(bash -c "source \"$recipe\"; echo \"\${PKG_DEPS:-}\"")"
        archive="$repo_dir/${pkg}-${ver}.tar.zst"
        [[ -f "$archive" ]] || continue
        tar --zstd -tf "$archive" > "$db_dir/${pkg}.files"
        cat <<EOF > "$db_dir/${pkg}.meta"
NAME=${pkg}
VERSION=${ver}
DESCRIPTION=${desc}
DEPENDS=${deps}
EOF
    done
    echo "[OK] Seeded baseline gpkg DB (base-kernel, base-desktop)"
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

    echo "[SYNC] Rsyncing rootfs (with gpkg, procps-ng, fixed dhcpcd) onto $part_root..."
    sudo rsync -a --delete \
        --exclude='/boot' \
        --exclude='/mnt' \
        --exclude='/dev' \
        --exclude='/proc' \
        --exclude='/sys' \
        "$NATIVE_ROOTFS"/ "$MNT_ROOT/"

    sudo mkdir -p "$MNT_ROOT"/{boot,dev,proc,sys,mnt/root}
    sudo chown -R 0:0 "$MNT_ROOT"
    sudo chown -R 1000:1000 "$MNT_ROOT/home/user"
    sudo chmod 0600 "$MNT_ROOT/etc/shadow"
    sudo chmod 0700 "$MNT_ROOT/root/.ssh"
    sudo chmod 0600 "$MNT_ROOT/root/.ssh/authorized_keys"
    sudo chmod 1777 "$MNT_ROOT/tmp"
    sudo chmod 4755 "$MNT_ROOT/usr/bin/passwd" "$MNT_ROOT/usr/bin/su"

    sudo ldconfig -r "$MNT_ROOT"
    sync
    echo "[OK] Disk image updated and ready for Phase 5 verification."
}

main() {
    download_sources
    build_zstd
    build_tar
    build_curl
    stage_gpkg_and_ssh_key
    "$DISTRO_ROOT/scripts/pkg-build.sh"
    seed_base_pkg_db

    if [[ "${1:-}" != "--no-sync" ]]; then
        sync_to_disk
    fi
}

main "$@"

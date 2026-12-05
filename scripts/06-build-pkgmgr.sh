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

OPENSSL_VER="3.4.1"
OPENSSL_URL="https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VER}/openssl-${OPENSSL_VER}.tar.gz"
OPENSSL_SHA256="002a2d6b30b58bf4bea46c43bdd96365aaf8daa6c428782aa4feee06da197df3"

LIBARCHIVE_VER="3.7.7"
LIBARCHIVE_URL="https://github.com/libarchive/libarchive/releases/download/v${LIBARCHIVE_VER}/libarchive-${LIBARCHIVE_VER}.tar.xz"
LIBARCHIVE_SHA256="879acd83c3399c7caaee73fe5f7418e06087ab2aaf40af3e99b9e29beb29faee"

PACMAN_VER="7.0.0"
PACMAN_URL="https://gitlab.archlinux.org/pacman/pacman/-/releases/v${PACMAN_VER}/downloads/pacman-${PACMAN_VER}.tar.xz"
PACMAN_SHA256="61cbd445d1381b4b184bc7c4e2791f07a79f0f2807b7c600399d0d08e8cd28cf"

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
    download_file "$CURL_URL"       "$SOURCES_DIR/curl-${CURL_VER}.tar.xz"             "$CURL_SHA256"
    download_file "$OPENSSL_URL"    "$SOURCES_DIR/openssl-${OPENSSL_VER}.tar.gz"       "$OPENSSL_SHA256"
    download_file "$LIBARCHIVE_URL" "$SOURCES_DIR/libarchive-${LIBARCHIVE_VER}.tar.xz" "$LIBARCHIVE_SHA256"
    download_file "$PACMAN_URL"     "$SOURCES_DIR/pacman-${PACMAN_VER}.tar.xz"         "$PACMAN_SHA256"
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

build_openssl() {
    if [[ -f "$SYSROOT_DIR/usr/lib/libssl.so.3" && -f "$NATIVE_ROOTFS/usr/lib/libssl.so.3" ]]; then
        echo "[SKIP] openssl already installed"
        return 0
    fi
    echo "[PKGMGR] Cross-compiling openssl-${OPENSSL_VER}..."
    local src="$BUILD_DIR/openssl-${OPENSSL_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/openssl-${OPENSSL_VER}.tar.gz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    CC="${DISTRO_TGT}-gcc" \
    AR="${DISTRO_TGT}-ar" \
    RANLIB="${DISTRO_TGT}-ranlib" \
    CFLAGS="-O2 --sysroot=$SYSROOT_DIR" \
    ./Configure linux-x86_64 \
        --prefix=/usr \
        --openssldir=/etc/ssl \
        --libdir=lib \
        shared \
        no-tests
    make -j"$JOBS"
    make DESTDIR="$SYSROOT_DIR" install_sw
    make DESTDIR="$NATIVE_ROOTFS" install_sw
    popd >/dev/null
    rm -rf "$src"
}

build_curl() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/curl" ]] && [[ -f "$SYSROOT_DIR/usr/lib/pkgconfig/libcurl.pc" ]] && "${DISTRO_TGT}-readelf" -d "$NATIVE_ROOTFS/usr/bin/curl" 2>/dev/null | grep -q "libssl"; then
        echo "[SKIP] curl with TLS already installed"
        return 0
    fi
    echo "[PKGMGR] Cross-compiling curl-${CURL_VER} with OpenSSL..."
    local src="$BUILD_DIR/curl-${CURL_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/curl-${CURL_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    CPPFLAGS="-I$SYSROOT_DIR/usr/include" \
    LDFLAGS="-L$SYSROOT_DIR/usr/lib -Wl,-rpath-link,$SYSROOT_DIR/usr/lib" \
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --with-openssl="$SYSROOT_DIR/usr" \
        --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt \
        --without-libpsl \
        --disable-ldap \
        --with-zlib="$SYSROOT_DIR/usr"
    make -j"$JOBS"
    make DESTDIR="$SYSROOT_DIR" install
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

build_libarchive() {
    if [[ -f "$SYSROOT_DIR/usr/lib/libarchive.so" && -f "$NATIVE_ROOTFS/usr/lib/libarchive.so" ]]; then
        echo "[SKIP] libarchive already installed"
        return 0
    fi
    echo "[PKGMGR] Cross-compiling libarchive-${LIBARCHIVE_VER}..."
    local src="$BUILD_DIR/libarchive-${LIBARCHIVE_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/libarchive-${LIBARCHIVE_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    CPPFLAGS="-I$SYSROOT_DIR/usr/include" \
    LDFLAGS="-L$SYSROOT_DIR/usr/lib -Wl,-rpath-link,$SYSROOT_DIR/usr/lib" \
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --disable-static \
        --without-xml2 \
        --without-expat \
        --without-nettle \
        --without-bz2lib \
        --without-lz4 \
        --without-lzo2 \
        --with-zlib \
        --with-zstd \
        --with-openssl
    make -j"$JOBS"
    make DESTDIR="$SYSROOT_DIR" install
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

build_pacman() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/pacman" ]]; then
        echo "[SKIP] pacman already installed"
        return 0
    fi
    echo "[PKGMGR] Cross-compiling pacman-${PACMAN_VER} (libalpm)..."
    local src="$BUILD_DIR/pacman-${PACMAN_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/pacman-${PACMAN_VER}.tar.xz" -C "$BUILD_DIR"
    pushd "$src" >/dev/null
    meson setup build-cross \
        --cross-file "$DISTRO_ROOT/config/meson-cross.txt" \
        --prefix=/usr \
        --sysconfdir=/etc \
        --localstatedir=/var \
        -Ddoc=disabled \
        -Ddoxygen=disabled \
        -Dscriptlet-shell=/bin/bash \
        -Dldconfig=/sbin/ldconfig \
        -Di18n=false \
        -Dgpgme=disabled
    ninja -C build-cross -j"$JOBS"
    DESTDIR="$NATIVE_ROOTFS" ninja -C build-cross install
    popd >/dev/null
    rm -rf "$src"
}

stage_ncurses_runtime() {
    echo "[PKGMGR] Staging ncurses runtime (clear, tput, terminfo)..."
    mkdir -p "$NATIVE_ROOTFS/usr/bin" "$NATIVE_ROOTFS/usr/lib" "$NATIVE_ROOTFS/usr/share"
    for tool in clear tput reset; do
        if [[ -x "$SYSROOT_DIR/usr/bin/$tool" ]]; then
            cp -a "$SYSROOT_DIR/usr/bin/$tool" "$NATIVE_ROOTFS/usr/bin/"
        fi
    done
    cp -a "$SYSROOT_DIR/usr/lib/libncurses"*.so* "$NATIVE_ROOTFS/usr/lib/" 2>/dev/null || true
    if [[ -d "$SYSROOT_DIR/usr/share/terminfo" ]]; then
        cp -a "$SYSROOT_DIR/usr/share/terminfo" "$NATIVE_ROOTFS/usr/share/"
    fi
}

stage_pkgmgr_and_ssh_key() {
    rm -rf "$NATIVE_ROOTFS/usr/bin/gpkg" "$NATIVE_ROOTFS/etc/gpkg" "$NATIVE_ROOTFS/var/lib/gpkg"
    chmod 0755 "$OVERLAY_DIR/usr/bin/system-update"
    mkdir -p "$NATIVE_ROOTFS/var/lib/pacman/sync" "$NATIVE_ROOTFS/var/lib/pacman/local" "$NATIVE_ROOTFS/var/cache/pacman/pkg" "$NATIVE_ROOTFS/root/.ssh"
    chmod 0644 "$NATIVE_ROOTFS/etc/sudoers" 2>/dev/null || true
    cp -a "$OVERLAY_DIR"/. "$NATIVE_ROOTFS/"
    [[ -f "$NATIVE_ROOTFS/etc/sudoers" ]] && chmod 0440 "$NATIVE_ROOTFS/etc/sudoers"

    if [[ ! -f "$TEST_KEY" ]]; then
        ssh-keygen -t ed25519 -N "" -f "$TEST_KEY" -q
    fi
    cp "${TEST_KEY}.pub" "$NATIVE_ROOTFS/root/.ssh/authorized_keys"
    chmod 0700 "$NATIVE_ROOTFS/root/.ssh"
    chmod 0600 "$NATIVE_ROOTFS/root/.ssh/authorized_keys"
    echo "[OK] Staged pacman.conf, database dirs, and test SSH key into $NATIVE_ROOTFS"
}

seed_base_pkg_db() {
    local repo_dir="$IMAGES_DIR/repo"
    local local_db="$NATIVE_ROOTFS/var/lib/pacman/local"
    mkdir -p "$local_db"
    echo "9" > "$local_db/ALPM_DB_VERSION"
    for pkg in base-kernel base-desktop ncurses fish btop neovim; do
        local pkg_file
        pkg_file="$(ls -1 "$repo_dir/${pkg}-"*.pkg.tar.zst 2>/dev/null | head -n 1 || true)"
        [[ -f "$pkg_file" ]] || continue
        if [[ "$pkg" == "fish" || "$pkg" == "btop" || "$pkg" == "neovim" ]]; then
            tar --zstd -xf "$pkg_file" -C "$NATIVE_ROOTFS" --exclude='.PKGINFO'
        fi
        local ver desc size_bytes entry_dir
        ver="$(tar --zstd -xO -f "$pkg_file" .PKGINFO | awk -F' = ' '/^pkgver = /{print $2; exit}')"
        desc="$(tar --zstd -xO -f "$pkg_file" .PKGINFO | awk -F' = ' '/^pkgdesc = /{print $2; exit}')"
        size_bytes="$(tar --zstd -xO -f "$pkg_file" .PKGINFO | awk -F' = ' '/^size = /{print $2; exit}')"
        entry_dir="$local_db/${pkg}-${ver}"
        mkdir -p "$entry_dir"
        cat <<EOF > "$entry_dir/desc"
%NAME%
${pkg}

%VERSION%
${ver}

%BASE%
${pkg}

%DESC%
${desc}

%ARCH%
x86_64

%BUILDDATE%
$(date +%s)

%INSTALLDATE%
$(date +%s)

%PACKAGER%
MALIK Linux Builder <builder@malik.local>

%SIZE%
${size_bytes:-0}

EOF
        {
            echo "%FILES%"
            tar --zstd -tf "$pkg_file" | grep -v '^\.' | sed 's|^\./||' | grep -v '^$' || true
        } > "$entry_dir/files"
    done
    echo "[OK] Seeded baseline pacman local DB (base-kernel, base-desktop)"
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
    build_openssl
    build_curl
    build_libarchive
    build_pacman
    stage_ncurses_runtime
    stage_pkgmgr_and_ssh_key
    "$DISTRO_ROOT/scripts/pkg-build.sh"
    seed_base_pkg_db

    if [[ "${1:-}" != "--no-sync" ]]; then
        sync_to_disk
    fi
}

main "$@"

#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"
KERNEL_VERSION="${KERNEL_VERSION:-6.18.66}"

SOURCES_DIR="$DISTRO_ROOT/sources"
BUILD_DIR="$DISTRO_ROOT/build/toolchain"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
TOOLS_DIR="$DISTRO_ROOT/tools"
IMAGES_DIR="$DISTRO_ROOT/images"
JOBS="$(nproc)"

export PATH="$TOOLS_DIR/bin:$PATH"

BINUTILS_VER="2.44"
BINUTILS_URL="https://ftp.gnu.org/gnu/binutils/binutils-${BINUTILS_VER}.tar.xz"
BINUTILS_SHA256="ce2017e059d63e67ddb9240e9d4ec49c2893605035cd60e92ad53177f4377237"

GCC_VER="14.2.0"
GCC_URL="https://ftp.gnu.org/gnu/gcc/gcc-${GCC_VER}/gcc-${GCC_VER}.tar.xz"
GCC_SHA256="a7b39bc69cbf9e25826c5a60ab26477001f7c08d85cec04bc0e29cabed6f3cc9"

GMP_VER="6.3.0"
GMP_URL="https://ftp.gnu.org/gnu/gmp/gmp-${GMP_VER}.tar.xz"
GMP_SHA256="a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898"

MPFR_VER="4.2.1"
MPFR_URL="https://ftp.gnu.org/gnu/mpfr/mpfr-${MPFR_VER}.tar.xz"
MPFR_SHA256="277807353a6726978996945af13e52829e3abd7a9a5b7fb2793894e18f1fcbb2"

MPC_VER="1.3.1"
MPC_URL="https://ftp.gnu.org/gnu/mpc/mpc-${MPC_VER}.tar.gz"
MPC_SHA256="ab642492f5cf882b74aa0cb730cd410a81edcdbec895183ce930e706c1c759b8"

GLIBC_VER="2.41"
GLIBC_URL="https://ftp.gnu.org/gnu/glibc/glibc-${GLIBC_VER}.tar.xz"
GLIBC_SHA256="a5a26b22f545d6b7d7b3dd828e11e428f24f4fac43c934fb071b6a7d0828e901"

KERNEL_TARBALL="linux-${KERNEL_VERSION}.tar.xz"
KERNEL_SHA256="${KERNEL_SHA256:-ec20b4abccab56c0656ae93aa869d650b3436edb6a88cf557b66fb44911811a9}"

mkdir -p "$SOURCES_DIR" "$BUILD_DIR" "$SYSROOT_DIR" "$TOOLS_DIR" "$IMAGES_DIR"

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
    download_file "$BINUTILS_URL" "$SOURCES_DIR/binutils-${BINUTILS_VER}.tar.xz" "$BINUTILS_SHA256"
    download_file "$GCC_URL"      "$SOURCES_DIR/gcc-${GCC_VER}.tar.xz"           "$GCC_SHA256"
    download_file "$GMP_URL"      "$SOURCES_DIR/gmp-${GMP_VER}.tar.xz"           "$GMP_SHA256"
    download_file "$MPFR_URL"     "$SOURCES_DIR/mpfr-${MPFR_VER}.tar.xz"         "$MPFR_SHA256"
    download_file "$MPC_URL"      "$SOURCES_DIR/mpc-${MPC_VER}.tar.gz"           "$MPC_SHA256"
    download_file "$GLIBC_URL"    "$SOURCES_DIR/glibc-${GLIBC_VER}.tar.xz"       "$GLIBC_SHA256"
    if [[ ! -f "$SOURCES_DIR/$KERNEL_TARBALL" ]]; then
        echo "Error: Missing $SOURCES_DIR/$KERNEL_TARBALL. Run scripts/01-build-core.sh first." >&2
        exit 1
    fi
    verify_sha256 "$SOURCES_DIR/$KERNEL_TARBALL" "$KERNEL_SHA256" >/dev/null
}

init_sysroot() {
    mkdir -p "$SYSROOT_DIR"/{etc,var,usr/{bin,lib,sbin,include}}
    for dir in bin lib sbin; do
        ln -snf "usr/$dir" "$SYSROOT_DIR/$dir"
    done
    ln -snf "usr/lib" "$SYSROOT_DIR/lib64"
}

build_binutils_pass1() {
    if [[ -x "$TOOLS_DIR/bin/${DISTRO_TGT}-ld" ]]; then
        echo "[SKIP] Binutils already built"
        return 0
    fi
    local src="$BUILD_DIR/binutils-${BINUTILS_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/binutils-${BINUTILS_VER}.tar.xz" -C "$BUILD_DIR"
    mkdir -p "$src/build"
    pushd "$src/build" >/dev/null
    CFLAGS="-O2 -std=gnu17" ../configure \
        --prefix="$TOOLS_DIR" \
        --with-sysroot="$SYSROOT_DIR" \
        --target="$DISTRO_TGT" \
        --disable-nls \
        --enable-gprofng=no \
        --disable-werror \
        --enable-new-dtags \
        --enable-default-hash-style=gnu
    make -j"$JOBS"
    make install
    popd >/dev/null
    rm -rf "$src"
}

build_gcc_pass1() {
    if [[ -x "$TOOLS_DIR/bin/${DISTRO_TGT}-gcc" ]]; then
        echo "[SKIP] GCC Pass 1 already built"
        return 0
    fi
    local src="$BUILD_DIR/gcc-${GCC_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/gcc-${GCC_VER}.tar.xz" -C "$BUILD_DIR"
    tar -xf "$SOURCES_DIR/gmp-${GMP_VER}.tar.xz" -C "$src" && mv "$src/gmp-${GMP_VER}" "$src/gmp"
    tar -xf "$SOURCES_DIR/mpfr-${MPFR_VER}.tar.xz" -C "$src" && mv "$src/mpfr-${MPFR_VER}" "$src/mpfr"
    tar -xf "$SOURCES_DIR/mpc-${MPC_VER}.tar.gz" -C "$src" && mv "$src/mpc-${MPC_VER}" "$src/mpc"

    sed -e '/m64=/s/lib64/lib/' -i.orig "$src/gcc/config/i386/t-linux64"

    mkdir -p "$src/build"
    pushd "$src/build" >/dev/null
    CFLAGS="-O2 -std=gnu17" CXXFLAGS="-O2 -std=gnu++11" ../configure \
        --target="$DISTRO_TGT" \
        --prefix="$TOOLS_DIR" \
        --with-glibc-version="$GLIBC_VER" \
        --with-sysroot="$SYSROOT_DIR" \
        --with-newlib \
        --without-headers \
        --enable-default-pie \
        --enable-default-ssp \
        --disable-nls \
        --disable-shared \
        --disable-multilib \
        --disable-threads \
        --disable-libatomic \
        --disable-libgomp \
        --disable-libquadmath \
        --disable-libssp \
        --disable-libvtv \
        --disable-libstdcxx \
        --enable-languages=c,c++
    make -j"$JOBS" all-gcc all-target-libgcc
    make install-gcc install-target-libgcc
    popd >/dev/null

    local limits_dst
    limits_dst="$(dirname "$("${DISTRO_TGT}-gcc" -print-libgcc-file-name)")/include/limits.h"
    cat "$src/gcc/limitx.h" "$src/gcc/glimits.h" "$src/gcc/limity.h" > "$limits_dst"
    rm -rf "$src"
}

install_kernel_headers() {
    if [[ -f "$SYSROOT_DIR/usr/include/linux/version.h" ]]; then
        echo "[SKIP] Linux API headers already installed in sysroot"
        return 0
    fi
    local ksrc="$BUILD_DIR/linux-${KERNEL_VERSION}"
    rm -rf "$ksrc"
    tar -xf "$SOURCES_DIR/$KERNEL_TARBALL" -C "$BUILD_DIR"
    pushd "$ksrc" >/dev/null
    make ARCH=x86_64 mrproper
    make ARCH=x86_64 headers
    find usr/include -type f ! -name '*.h' -delete
    cp -rv usr/include/* "$SYSROOT_DIR/usr/include/"
    popd >/dev/null
    rm -rf "$ksrc"
}

build_glibc_sysroot() {
    if [[ -f "$SYSROOT_DIR/usr/lib/libc.so.6" ]]; then
        echo "[SKIP] Glibc already installed in sysroot"
        return 0
    fi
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
    make DESTDIR="$SYSROOT_DIR" install
    sed '/RTLDLIST=/s@/usr@@g' -i "$SYSROOT_DIR/usr/bin/ldd"
    popd >/dev/null
    rm -rf "$src"
}

build_libstdcxx_sysroot() {
    if [[ -f "$SYSROOT_DIR/usr/lib/libstdc++.so" ]]; then
        echo "[SKIP] libstdc++ already installed in sysroot"
        return 0
    fi
    local src="$BUILD_DIR/gcc-${GCC_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/gcc-${GCC_VER}.tar.xz" -C "$BUILD_DIR"
    mkdir -p "$src/build"
    pushd "$src/build" >/dev/null
    ../libstdc++-v3/configure \
        --host="$DISTRO_TGT" \
        --build="$("$src/config.guess")" \
        --prefix=/usr \
        --disable-multilib \
        --disable-nls \
        --disable-libstdcxx-pch \
        --with-gxx-include-dir="$TOOLS_DIR/$DISTRO_TGT/include/c++/${GCC_VER}"
    make -j"$JOBS"
    make DESTDIR="$SYSROOT_DIR" install
    rm -f "$SYSROOT_DIR"/usr/lib/lib{stdc++{,exp,fs},supc++}.la
    popd >/dev/null
    rm -rf "$src"
}

build_gcc_pass2() {
    if [[ -f "$SYSROOT_DIR/usr/lib/libgcc_s.so.1" ]]; then
        echo "[SKIP] GCC Pass 2 (libgcc_s + threaded libstdc++) already built"
        return 0
    fi
    local src="$BUILD_DIR/gcc-${GCC_VER}"
    rm -rf "$src"
    tar -xf "$SOURCES_DIR/gcc-${GCC_VER}.tar.xz" -C "$BUILD_DIR"
    tar -xf "$SOURCES_DIR/gmp-${GMP_VER}.tar.xz" -C "$src" && mv "$src/gmp-${GMP_VER}" "$src/gmp"
    tar -xf "$SOURCES_DIR/mpfr-${MPFR_VER}.tar.xz" -C "$src" && mv "$src/mpfr-${MPFR_VER}" "$src/mpfr"
    tar -xf "$SOURCES_DIR/mpc-${MPC_VER}.tar.gz" -C "$src" && mv "$src/mpc-${MPC_VER}" "$src/mpc"
    sed -e '/m64=/s/lib64/lib/' -i.orig "$src/gcc/config/i386/t-linux64"

    mkdir -p "$src/build"
    pushd "$src/build" >/dev/null
    CFLAGS="-O2 -std=gnu17" CXXFLAGS="-O2 -std=gnu++11" ../configure \
        --target="$DISTRO_TGT" \
        --prefix="$TOOLS_DIR" \
        --with-sysroot="$SYSROOT_DIR" \
        --with-native-system-header-dir=/usr/include \
        --enable-default-pie \
        --enable-default-ssp \
        --disable-nls \
        --disable-multilib \
        --disable-libatomic \
        --disable-libgomp \
        --disable-libquadmath \
        --disable-libssp \
        --disable-libvtv \
        --enable-languages=c,c++
    make -j"$JOBS" all-gcc all-target-libgcc all-target-libstdc++-v3
    make install-gcc install-target-libgcc
    make DESTDIR="$SYSROOT_DIR" install-target-libstdc++-v3
    cp -a "$TOOLS_DIR/$DISTRO_TGT/lib/libgcc_s.so"* "$SYSROOT_DIR/usr/lib/" 2>/dev/null || true
    popd >/dev/null

    mkdir -p "$TOOLS_DIR/$DISTRO_TGT/include"
    if [[ -d "$SYSROOT_DIR$TOOLS_DIR/$DISTRO_TGT/include/c++" ]]; then
        ln -snf "$SYSROOT_DIR$TOOLS_DIR/$DISTRO_TGT/include/c++" "$TOOLS_DIR/$DISTRO_TGT/include/c++"
    fi
    rm -rf "$src"
}

archive_sdk() {
    local sdk_tar="$IMAGES_DIR/sdk-toolchain-x86_64.tar.zst"
    echo "[SDK] Archiving tools/ into $sdk_tar..."
    tar -I 'zstd -T0 -3' -cf "$sdk_tar" -C "$DISTRO_ROOT" tools
    echo "[OK] SDK archive ready: $sdk_tar"
}

main() {
    download_sources
    init_sysroot
    build_binutils_pass1
    build_gcc_pass1
    install_kernel_headers
    build_glibc_sysroot
    build_libstdcxx_sysroot
    build_gcc_pass2
    archive_sdk
}

main "$@"

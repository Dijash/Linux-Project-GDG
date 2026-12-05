PKG_NAME="cmatrix"
PKG_VER="2.0"
PKG_DESC="Console Matrix digital rain screensaver"
PKG_DEPS="ncurses"
PKG_TARBALL="cmatrix-2.0.tar.gz"
PKG_URL="https://github.com/abishekvashok/cmatrix/archive/refs/tags/v2.0.tar.gz"
PKG_SHA256="ad93ba39acd383696ab6a9ebbed1259ecf2d3cf9f49d6b97038c66f80749e99a"

build_pkg() {
    local stage="$1"
    autoreconf -fi
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        CPPFLAGS="-I$SYSROOT_DIR/usr/include" \
        LDFLAGS="-L$SYSROOT_DIR/usr/lib"
    make -j"$JOBS"
    make DESTDIR="$stage" install
}

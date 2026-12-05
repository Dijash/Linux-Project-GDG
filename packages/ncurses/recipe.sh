PKG_NAME="ncurses"
PKG_VER="6.5"
PKG_DESC="Terminal handling library and utilities (clear, tput)"
PKG_DEPS=""
PKG_TARBALL="ncurses-6.5.tar.gz"
PKG_URL="https://ftp.gnu.org/gnu/ncurses/ncurses-6.5.tar.gz"
PKG_SHA256="136d91bc269a9a5785e5f9e980bc76ab57428f604ce3e5a5a90cebc767971cc6"

build_pkg() {
    local stage="$1"
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --with-build-cc=gcc \
        --with-shared \
        --without-debug \
        --without-normal \
        --without-ada \
        --without-cxx-binding \
        --enable-widec \
        --enable-overwrite
    make -j"$JOBS"
    make DESTDIR="$stage" install
    make DESTDIR="$SYSROOT_DIR" install

    ln -snf libncursesw.so.6 "$stage/usr/lib/libncurses.so.6"
    ln -snf libncursesw.so "$stage/usr/lib/libncurses.so"
    ln -snf libncursesw.so.6 "$SYSROOT_DIR/usr/lib/libncurses.so.6"
    ln -snf libncursesw.so "$SYSROOT_DIR/usr/lib/libncurses.so"
}

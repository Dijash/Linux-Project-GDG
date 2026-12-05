PKG_NAME="ncurses"
PKG_VER="6.5"
PKG_URL="https://ftp.gnu.org/gnu/ncurses/ncurses-${PKG_VER}.tar.gz"
PKG_SHA256="136d91bc269a9a5785e5f9e980bc76ab57428f604ce3e5a5a90cebc767971cc6"
PKG_DEPS=()
PKG_DESC="Terminal handling library (wide-character)"

build() {
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --build="$BUILD_TRIPLET" \
        --with-build-cc=gcc \
        --with-shared \
        --without-debug \
        --without-normal \
        --without-ada \
        --enable-widec \
        --enable-pc-files \
        --with-pkg-config-libdir=/usr/lib/pkgconfig \
        --disable-stripping \
        --enable-overwrite
    make -j"$JOBS"
    make DESTDIR="$DESTDIR" install

    mkdir -p "$DESTDIR/usr/lib/pkgconfig"
    for lib in ncurses form panel menu; do
        rm -f "$DESTDIR/usr/lib/lib${lib}.so"
        printf 'INPUT(-l%sw)\n' "$lib" > "$DESTDIR/usr/lib/lib${lib}.so"
        if [[ -f "$DESTDIR/usr/lib/pkgconfig/${lib}w.pc" ]]; then
            ln -sf "${lib}w.pc" "$DESTDIR/usr/lib/pkgconfig/${lib}.pc"
        fi
    done
    rm -f "$DESTDIR/usr/lib/libcurses.so"
    printf 'INPUT(-lncursesw)\n' > "$DESTDIR/usr/lib/libcurses.so"
}

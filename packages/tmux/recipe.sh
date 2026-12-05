PKG_NAME="tmux"
PKG_VER="3.5a"
PKG_URL="https://github.com/tmux/tmux/releases/download/${PKG_VER}/tmux-${PKG_VER}.tar.gz"
PKG_SHA256="c031bd37f464c534277814f6aa38686fa023d094261d57fd2545ad592bb53ccd"
PKG_DEPS=("libevent" "ncurses")
PKG_DESC="Terminal multiplexer"

build() {
    if ! command -v pkg-config >/dev/null 2>&1; then
        export LIBEVENT_CFLAGS="-I${PKG_SYSROOT}/usr/include"
        export LIBEVENT_LIBS="-levent"
    fi

    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --build="$BUILD_TRIPLET" \
        ac_cv_func_malloc_0_nonnull=yes \
        ac_cv_func_realloc_0_nonnull=yes \
        CPPFLAGS="-I${PKG_SYSROOT}/usr/include -I${PKG_SYSROOT}/usr/include/ncursesw"
    make -j"$JOBS"
    make DESTDIR="$DESTDIR" install
}

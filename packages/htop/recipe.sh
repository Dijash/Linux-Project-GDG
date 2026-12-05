PKG_NAME="htop"
PKG_VER="3.3.0"
PKG_URL="https://github.com/htop-dev/htop/releases/download/${PKG_VER}/htop-${PKG_VER}.tar.xz"
PKG_SHA256="a69acf9b42ff592c4861010fce7d8006805f0d6ef0e8ee647a6ee6e59b743d5c"
PKG_DEPS=("ncurses")
PKG_DESC="Interactive text-mode process viewer"

build() {
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --build="$BUILD_TRIPLET" \
        --enable-unicode \
        ac_cv_func_malloc_0_nonnull=yes \
        ac_cv_func_realloc_0_nonnull=yes \
        ac_cv_file__proc_stat=yes \
        ac_cv_file__proc_meminfo=yes \
        CPPFLAGS="-I${PKG_SYSROOT}/usr/include -I${PKG_SYSROOT}/usr/include/ncursesw"
    make -j"$JOBS"
    make DESTDIR="$DESTDIR" install
}

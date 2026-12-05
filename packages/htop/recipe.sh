PKG_NAME="htop"
PKG_VER="3.3.0"
PKG_DESC="Interactive text-mode process viewer"
PKG_DEPS="ncurses"
PKG_TARBALL="htop-3.3.0.tar.xz"
PKG_URL="https://github.com/htop-dev/htop/releases/download/3.3.0/htop-3.3.0.tar.xz"
PKG_SHA256="a69acf9b42ff592c4861010fce7d8006805f0d6ef0e8ee647a6ee6e59b743d5c"

build_pkg() {
    local stage="$1"
    PKG_CONFIG=false ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --disable-unicode \
        --disable-delayacct \
        CPPFLAGS="-I$SYSROOT_DIR/usr/include" \
        LDFLAGS="-L$SYSROOT_DIR/usr/lib" \
        ac_cv_file__proc_stat=yes \
        ac_cv_file__proc_meminfo=yes
    make -j"$JOBS"
    make DESTDIR="$stage" install
}

PKG_NAME="libevent"
PKG_VER="2.1.12-stable"
PKG_URL="https://github.com/libevent/libevent/releases/download/release-${PKG_VER}/libevent-${PKG_VER}.tar.gz"
PKG_SHA256="92e6de1be9ec176428fd2367677e61ceffc2ee1cb119035037a27d346b0403bb"
PKG_DEPS=()
PKG_DESC="Asynchronous event notification library"

build() {
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --build="$BUILD_TRIPLET" \
        --disable-static \
        --disable-openssl \
        --disable-samples \
        --disable-libevent-regress
    make -j"$JOBS"
    make DESTDIR="$DESTDIR" install
}

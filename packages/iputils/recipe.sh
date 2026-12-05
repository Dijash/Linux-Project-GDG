PKG_NAME="iputils"
PKG_VER="s20180629"
PKG_DESC="Network diagnostic utilities (ping)"
PKG_DEPS=""
PKG_TARBALL="iputils-s20180629.tar.gz"
PKG_URL="https://github.com/iputils/iputils/archive/refs/tags/s20180629.tar.gz"
PKG_SHA256="da14105291dd491f28ea91ade854ed10aee8ba019641c80eed233de3908be7c5"

build_pkg() {
    local stage="$1"
    make -j"$JOBS" CC="${DISTRO_TGT}-gcc -fcommon" USE_CAP=no USE_IDN=no USE_CRYPTO=no USE_NETTLE=no USE_GCRYPT=no ping
    install -d "$stage/usr/bin"
    install -m 4755 ping "$stage/usr/bin/ping"
}

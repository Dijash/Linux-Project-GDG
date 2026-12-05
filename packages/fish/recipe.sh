PKG_NAME="fish"
PKG_VER="4.9.3"
PKG_DESC="Smart and user-friendly command line shell"
PKG_DEPS=""
PKG_NO_STRIP=1
PKG_TARBALL="fish-4.9.3-linux-x86_64.tar.xz"
PKG_URL="https://github.com/fish-shell/fish-shell/releases/download/4.9.3/fish-4.9.3-linux-x86_64.tar.xz"
PKG_SHA256="8f643d10ad1abb0ef7072764c01ceb5cf61b2d373fda400cf60f0bad69b7e095"

build_pkg() {
    local stage="$1"
    install -Dm755 fish "$stage/usr/bin/fish"
}

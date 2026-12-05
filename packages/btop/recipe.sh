PKG_NAME="btop"
PKG_VER="1.4.0"
PKG_DESC="Resource monitor that shows usage and stats for processor, memory, disks, network and processes"
PKG_DEPS=""
PKG_NO_STRIP=1
PKG_TARBALL="btop-x86_64-linux-musl.tbz"
PKG_URL="https://github.com/aristocratos/btop/releases/download/v1.4.0/btop-x86_64-linux-musl.tbz"
PKG_SHA256="2e49cde9c0f273e5b1699d2c4f1ce5d1c08cca5fd90e5e0226dbac9fd00c82f3"

build_pkg() {
    local stage="$1"
    install -Dm755 btop/bin/btop "$stage/usr/bin/btop"
    mkdir -p "$stage/usr/share/btop"
    cp -a btop/themes "$stage/usr/share/btop/"
}

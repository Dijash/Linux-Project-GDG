PKG_NAME="base-devel"
PKG_VER="0.1.0"
PKG_DESC="Basic tools to build MALIK Linux and AUR packages (make, patch, pkgconf, fakeroot, git)"
PKG_DEPS=""
PKG_LOCAL=1

build_pkg() {
    local stage="$1"
    mkdir -p "$stage/usr/share/malik"
    echo "base-devel 0.1.0" > "$stage/usr/share/malik/base-devel"
}

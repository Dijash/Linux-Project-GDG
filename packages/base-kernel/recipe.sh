PKG_NAME="base-kernel"
PKG_VER="${KERNEL_VERSION:-6.18.66}-1"
PKG_DESC="Linux LTS kernel (bzImage) and initramfs"
PKG_DEPS=""
PKG_LOCAL=1

build_pkg() {
    local stage="$1"
    install -d "$stage/boot"
    install -m 0644 "$DISTRO_ROOT/images/bzImage" "$stage/boot/vmlinuz"
    install -m 0644 "$DISTRO_ROOT/images/initramfs.cpio.gz" "$stage/boot/initramfs.cpio.gz"
}

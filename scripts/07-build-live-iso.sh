#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
IMAGES_DIR="$DISTRO_ROOT/images"
NATIVE_ROOTFS="$DISTRO_ROOT/build/rootfs-native"
OVERLAY_DIR="$DISTRO_ROOT/rootfs-overlay"
ISO_DIR="$DISTRO_ROOT/build/iso"
ISO_OUT="$IMAGES_DIR/malik-x86_64.iso"

if [[ ! -f "$IMAGES_DIR/bzImage" || ! -f "$IMAGES_DIR/initramfs.cpio.gz" || ! -d "$NATIVE_ROOTFS/usr" ]]; then
    echo "Error: Missing Phase 1-5 artifacts. Build kernel, initramfs, and rootfs-native first." >&2
    exit 1
fi

echo "[ISO] Syncing rootfs-overlay into $NATIVE_ROOTFS..."
if [[ -d "$OVERLAY_DIR" ]]; then
    chmod 0644 "$NATIVE_ROOTFS/etc/sudoers" 2>/dev/null || true
    cp -a "$OVERLAY_DIR"/. "$NATIVE_ROOTFS/"
    [[ -f "$NATIVE_ROOTFS/etc/sudoers" ]] && chmod 0440 "$NATIVE_ROOTFS/etc/sudoers"
fi
mkdir -p "$NATIVE_ROOTFS"/{boot,dev,proc,sys,mnt/root,tmp,run}
chmod 1777 "$NATIVE_ROOTFS/tmp"

echo "[ISO] Preparing ISO staging directory at $ISO_DIR..."
rm -rf "$ISO_DIR"
mkdir -p "$ISO_DIR/boot/grub" "$ISO_DIR/live"

cp "$IMAGES_DIR/bzImage" "$ISO_DIR/boot/vmlinuz"
cp "$IMAGES_DIR/initramfs.cpio.gz" "$ISO_DIR/boot/initramfs.cpio.gz"

echo "[ISO] Compressing $NATIVE_ROOTFS into $ISO_DIR/live/filesystem.squashfs (zstd)..."
mksquashfs "$NATIVE_ROOTFS" "$ISO_DIR/live/filesystem.squashfs" \
    -comp zstd \
    -all-root \
    -noappend \
    -e boot mnt dev proc sys

cat <<'EOF' > "$ISO_DIR/boot/grub/grub.cfg"
set default=0
set timeout=1

menuentry "Boot MALIK Live" {
    linux /boot/vmlinuz boot=live quiet splash video=1920x1080 console=ttyS0
    initrd /boot/initramfs.cpio.gz
}

menuentry "Boot MALIK Live (Safe Graphics / Serial)" {
    linux /boot/vmlinuz boot=live nomodeset quiet splash console=ttyS0
    initrd /boot/initramfs.cpio.gz
}
EOF

echo "[ISO] Generating hybrid UEFI + BIOS ISO at $ISO_OUT..."
grub-mkrescue -o "$ISO_OUT" "$ISO_DIR" -- -volid MALIK_ISO

echo "[ISO] Generating SHA256 checksum..."
(
    cd "$IMAGES_DIR"
    sha256sum "$(basename "$ISO_OUT")" > "$(basename "$ISO_OUT").sha256"
)

ls -lh "$ISO_OUT" "${ISO_OUT}.sha256"
echo "[OK] Live ISO ready: $ISO_OUT"

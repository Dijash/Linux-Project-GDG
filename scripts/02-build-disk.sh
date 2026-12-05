#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
BUILD_DIR="$DISTRO_ROOT/build"
IMAGES_DIR="$DISTRO_ROOT/images"
ROOTFS_DIR="$BUILD_DIR/rootfs"
OVERLAY_DIR="$DISTRO_ROOT/rootfs-overlay"
DISK_IMG="$IMAGES_DIR/disk.img"
MNT_ROOT="$BUILD_DIR/mnt-root"
LOOP_DEV=""

cleanup() {
    set +e
    if mountpoint -q "$MNT_ROOT/boot/efi" 2>/dev/null; then
        sudo umount "$MNT_ROOT/boot/efi"
    fi
    if mountpoint -q "$MNT_ROOT" 2>/dev/null; then
        sudo umount "$MNT_ROOT"
    fi
    if [[ -n "$LOOP_DEV" ]]; then
        sudo losetup -d "$LOOP_DEV" 2>/dev/null || true
    fi
}
trap cleanup EXIT

require_artifacts() {
    if [[ ! -f "$IMAGES_DIR/bzImage" || ! -f "$IMAGES_DIR/initramfs.cpio.gz" || ! -d "$ROOTFS_DIR/bin" ]]; then
        echo "Error: Missing Phase 1 artifacts. Run scripts/01-build-core.sh first." >&2
        exit 1
    fi
}

create_and_partition_image() {
    echo "[DISK] Creating 10 GB raw disk image at $DISK_IMG..."
    rm -f "$DISK_IMG"
    truncate -s 10G "$DISK_IMG"

    echo "[DISK] Writing GPT partition table (EF02 BIOS Boot, EF00 EFI, 8300 Root)..."
    sgdisk --zap-all "$DISK_IMG" >/dev/null
    sgdisk -n 1:2048:+1M -t 1:EF02 -c 1:"BIOS Boot" "$DISK_IMG" >/dev/null
    sgdisk -n 2:0:+512M  -t 2:EF00 -c 2:"EFI System" "$DISK_IMG" >/dev/null
    sgdisk -n 3:0:0      -t 3:8300 -c 3:"Linux Root" "$DISK_IMG" >/dev/null
}

attach_and_format() {
    echo "[LOOP] Attaching $DISK_IMG..."
    LOOP_DEV="$(sudo losetup --find --show --partscan "$DISK_IMG")"
    if [[ -z "$LOOP_DEV" ]]; then
        echo "Error: losetup failed to attach $DISK_IMG" >&2
        exit 1
    fi
    echo "[LOOP] Attached at $LOOP_DEV"

    sudo partprobe "$LOOP_DEV" 2>/dev/null || true
    sleep 0.5

    local part_efi="${LOOP_DEV}p2"
    local part_root="${LOOP_DEV}p3"
    if [[ ! -b "$part_efi" || ! -b "$part_root" ]]; then
        echo "Error: Partition devices ($part_efi, $part_root) not found." >&2
        exit 1
    fi

    echo "[MKFS] Formatting EFI ($part_efi) as FAT32 and Root ($part_root) as ext4 (CUSTOM_ROOT)..."
    sudo mkfs.fat -F32 -n EFI "$part_efi" >/dev/null
    sudo mkfs.ext4 -F -L CUSTOM_ROOT "$part_root" >/dev/null

    mkdir -p "$MNT_ROOT"
    sudo mount "$part_root" "$MNT_ROOT"
    sudo mkdir -p "$MNT_ROOT/boot/efi"
    sudo mount "$part_efi" "$MNT_ROOT/boot/efi"
}

populate_rootfs() {
    echo "[ROOTFS] Copying rootfs and overlay to $MNT_ROOT..."
    sudo cp -a "$ROOTFS_DIR"/. "$MNT_ROOT/"
    if [[ -d "$OVERLAY_DIR" ]]; then
        sudo cp -a "$OVERLAY_DIR"/. "$MNT_ROOT/"
    fi

    sudo mkdir -p "$MNT_ROOT/boot/grub" "$MNT_ROOT/mnt/root"
    sudo cp "$IMAGES_DIR/bzImage" "$MNT_ROOT/boot/vmlinuz"
    sudo cp "$IMAGES_DIR/initramfs.cpio.gz" "$MNT_ROOT/boot/initramfs.cpio.gz"
}

install_grub() {
    echo "[GRUB] Installing GRUB2 (UEFI x86_64 + BIOS i386-pc)..."
    sudo grub-install \
        --target=x86_64-efi \
        --efi-directory="$MNT_ROOT/boot/efi" \
        --boot-directory="$MNT_ROOT/boot" \
        --removable \
        --no-nvram

    sudo grub-install \
        --target=i386-pc \
        --boot-directory="$MNT_ROOT/boot" \
        "$LOOP_DEV"

    echo "[GRUB] Writing /boot/grub/grub.cfg..."
    sudo tee "$MNT_ROOT/boot/grub/grub.cfg" >/dev/null <<'EOF'
set default=0
set timeout=3

menuentry "MALIK Linux (6.18.66 LTS)" {
    search --no-floppy --label --set=root CUSTOM_ROOT
    linux /boot/vmlinuz root=LABEL=CUSTOM_ROOT rw quiet splash console=ttyS0
    initrd /boot/initramfs.cpio.gz
}
EOF
    sync
    echo "[OK] Bootable disk image ready: $DISK_IMG"
}

main() {
    require_artifacts
    create_and_partition_image
    attach_and_format
    populate_rootfs
    install_grub
}

main "$@"

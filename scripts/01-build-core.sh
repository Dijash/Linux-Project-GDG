#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SOURCES_DIR="$DISTRO_ROOT/sources"
BUILD_DIR="$DISTRO_ROOT/build"
IMAGES_DIR="$DISTRO_ROOT/images"
KERNEL_CFG_OUT="$DISTRO_ROOT/config/kernel/x86_64.config"
ROOTFS_DIR="$BUILD_DIR/rootfs"

KERNEL_VERSION="${KERNEL_VERSION:-6.18.66}"
KERNEL_TARBALL="linux-${KERNEL_VERSION}.tar.xz"
KERNEL_URL="https://cdn.kernel.org/pub/linux/kernel/v6.x/${KERNEL_TARBALL}"
KERNEL_SHA256="${KERNEL_SHA256:-ec20b4abccab56c0656ae93aa869d650b3436edb6a88cf557b66fb44911811a9}"

BUSYBOX_VERSION="${BUSYBOX_VERSION:-1.37.0}"
BUSYBOX_TARBALL="busybox-${BUSYBOX_VERSION}.tar.bz2"
BUSYBOX_URL="https://busybox.net/downloads/${BUSYBOX_TARBALL}"
BUSYBOX_SHA256="${BUSYBOX_SHA256:-3311dff32e746499f4df0d5df04d7eb396382d7e108bb9250e7b519b837043a4}"

JOBS="$(nproc)"

mkdir -p "$SOURCES_DIR" "$BUILD_DIR" "$IMAGES_DIR" "$(dirname "$KERNEL_CFG_OUT")"

verify_sha256() {
    local file="$1"
    local expected="$2"
    echo "${expected}  ${file}" | sha256sum -c -
}

download_file() {
    local url="$1"
    local dest="$2"
    local sha256="$3"

    if [[ -f "$dest" ]]; then
        if verify_sha256 "$dest" "$sha256" >/dev/null 2>&1; then
            echo "[OK] Verified existing $(basename "$dest")"
            return 0
        fi
        echo "[WARN] Checksum mismatch on $(basename "$dest"), re-downloading..."
        rm -f "$dest"
    fi

    echo "[DL] Downloading $(basename "$dest")..."
    curl -fL --retry 3 -o "$dest" "$url"
    verify_sha256 "$dest" "$sha256"
}

download_sources() {
    download_file "$KERNEL_URL" "$SOURCES_DIR/$KERNEL_TARBALL" "$KERNEL_SHA256"
    download_file "$BUSYBOX_URL" "$SOURCES_DIR/$BUSYBOX_TARBALL" "$BUSYBOX_SHA256"
}

build_kernel() {
    local ksrc="$BUILD_DIR/linux-${KERNEL_VERSION}"
    if [[ ! -d "$ksrc" ]]; then
        echo "[EXTRACT] Extracting $KERNEL_TARBALL..."
        tar -xf "$SOURCES_DIR/$KERNEL_TARBALL" -C "$BUILD_DIR"
    fi

    pushd "$ksrc" >/dev/null
    echo "[KERNEL] Configuring Linux $KERNEL_VERSION..."
    make ARCH=x86_64 defconfig

    ./scripts/config \
        --enable DEVTMPFS \
        --enable DEVTMPFS_MOUNT \
        --enable USER_NS \
        --enable EXT4_FS \
        --enable OVERLAY_FS \
        --enable VIRTIO_PCI \
        --enable VIRTIO_BLK \
        --enable VIRTIO_NET \
        --enable DRM \
        --enable DRM_VIRTIO_GPU \
        --enable DRM_BOCHS \
        --enable SYSFB_SIMPLEFB \
        --enable DRM_SIMPLEDRM \
        --enable FB \
        --enable DRM_FBDEV_EMULATION \
        --enable FRAMEBUFFER_CONSOLE \
        --enable INPUT_EVDEV \
        --enable HID_GENERIC \
        --enable USB_HID \
        --enable VIRTIO_INPUT \
        --enable SQUASHFS \
        --enable SQUASHFS_ZSTD \
        --enable SQUASHFS_XZ \
        --enable RFKILL \
        --enable CFG80211 \
        --enable MAC80211 \
        --enable WLAN \
        --module IWLWIFI \
        --module IWLMVM \
        --module IWLDVM \
        --module RTW88 \
        --module RTW88_PCI \
        --module RTW89 \
        --module RTW89_PCI \
        --module ATH9K \
        --module ATH10K \
        --module ATH11K \
        --enable BT \
        --enable BT_RFCOMM \
        --enable BT_BNEP \
        --enable BT_HIDP \
        --module BT_HCIBTUSB \
        --module BT_INTEL \
        --module BT_RTL \
        --enable ACPI_BATTERY \
        --enable ACPI_AC \
        --enable BACKLIGHT_CLASS_DEVICE \
        --module SND_HDA_INTEL \
        --module SND_SOC

    make ARCH=x86_64 olddefconfig
    cp .config "$KERNEL_CFG_OUT"

    echo "[KERNEL] Building bzImage with -j${JOBS}..."
    make ARCH=x86_64 -j"$JOBS" bzImage
    cp arch/x86/boot/bzImage "$IMAGES_DIR/bzImage"
    popd >/dev/null

    echo "[OK] Kernel built: $IMAGES_DIR/bzImage"
}

build_busybox() {
    local bsrc="$BUILD_DIR/busybox-${BUSYBOX_VERSION}"
    if [[ ! -d "$bsrc" ]]; then
        echo "[EXTRACT] Extracting $BUSYBOX_TARBALL..."
        tar -xf "$SOURCES_DIR/$BUSYBOX_TARBALL" -C "$BUILD_DIR"
    fi

    pushd "$bsrc" >/dev/null
    echo "[BUSYBOX] Configuring BusyBox $BUSYBOX_VERSION (static)..."
    make defconfig

    # Enable static linking and disable tc (incompatible with Linux >= 6.8 headers)
    sed -i 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/' .config
    sed -i 's/^CONFIG_TC=y/# CONFIG_TC is not set/' .config
    make oldconfig </dev/null

    echo "[BUSYBOX] Compiling BusyBox with -j${JOBS}..."
    make -j"$JOBS" CFLAGS="-std=gnu11"
    rm -rf "$ROOTFS_DIR"
    mkdir -p "$ROOTFS_DIR"
    make CONFIG_PREFIX="$ROOTFS_DIR" install
    popd >/dev/null

    echo "[OK] BusyBox installed into $ROOTFS_DIR"
}

build_initramfs() {
    echo "[INITRAMFS] Creating FHS directories and /init..."
    mkdir -p "$ROOTFS_DIR"/{dev,proc,sys,etc,tmp,root}
    chmod 1777 "$ROOTFS_DIR/tmp"

    cat <<'EOF' > "$ROOTFS_DIR/init"
#!/bin/sh
mount -t devtmpfs devtmpfs /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys

echo "========================================="
echo "         Welcome to MALIK Linux (LTS)    "
echo "========================================="

ROOT_PARAM=""
BOOT_MODE=""
for arg in $(cat /proc/cmdline); do
    case "$arg" in
        root=*) ROOT_PARAM="${arg#root=}" ;;
        boot=*) BOOT_MODE="${arg#boot=}" ;;
    esac
done

switch_to_root() {
    mkdir -p /mnt/root/dev /mnt/root/proc /mnt/root/sys
    mount --move /dev /mnt/root/dev
    mount --move /proc /mnt/root/proc
    mount --move /sys /mnt/root/sys
    if [ -x /mnt/root/sbin/init ]; then
        exec switch_root /mnt/root /sbin/init
    else
        exec switch_root /mnt/root /bin/sh
    fi
}

if [ "$BOOT_MODE" = "live" ]; then
    mkdir -p /mnt/cdrom /mnt/squash /mnt/overlay /mnt/root
    FOUND_ISO=0
    i=0
    while [ "$i" -lt 20 ]; do
        i=$((i + 1))
        iso_dev="$(findfs LABEL=MALIK_ISO 2>/dev/null || true)"
        if [ -n "$iso_dev" ] && [ -b "$iso_dev" ]; then
            if mount -o ro "$iso_dev" /mnt/cdrom 2>/dev/null; then
                if [ -f /mnt/cdrom/live/filesystem.squashfs ]; then
                    FOUND_ISO=1
                    break
                fi
                umount /mnt/cdrom 2>/dev/null || true
            fi
        fi
        for dev in /dev/sr* /dev/sd* /dev/vd* /dev/nvme*n*; do
            [ -b "$dev" ] || continue
            if mount -o ro "$dev" /mnt/cdrom 2>/dev/null; then
                if [ -f /mnt/cdrom/live/filesystem.squashfs ]; then
                    FOUND_ISO=1
                    break
                fi
                umount /mnt/cdrom 2>/dev/null || true
            fi
        done
        [ "$FOUND_ISO" -eq 1 ] && break
        sleep 0.5
    done

    if [ "$FOUND_ISO" -eq 1 ]; then
        mount -t squashfs -o ro,loop /mnt/cdrom/live/filesystem.squashfs /mnt/squash
        mount -t tmpfs tmpfs /mnt/overlay
        mkdir -p /mnt/overlay/upper /mnt/overlay/work
        mount -t overlay overlay -o lowerdir=/mnt/squash,upperdir=/mnt/overlay/upper,workdir=/mnt/overlay/work /mnt/root
        switch_to_root
    fi
    echo "Warning: Live ISO media (/live/filesystem.squashfs) not found, dropping to shell."
elif [ -n "$ROOT_PARAM" ]; then
    mkdir -p /mnt/root
    ROOT_DEV=""
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        case "$ROOT_PARAM" in
            LABEL=*|UUID=*) ROOT_DEV="$(findfs "$ROOT_PARAM" 2>/dev/null || true)" ;;
            *) ROOT_DEV="$ROOT_PARAM" ;;
        esac
        if [ -n "$ROOT_DEV" ] && [ -b "$ROOT_DEV" ]; then
            break
        fi
        sleep 0.5
    done

    if [ -n "$ROOT_DEV" ] && mount "$ROOT_DEV" /mnt/root; then
        switch_to_root
    fi
    echo "Warning: Failed to mount root ($ROOT_PARAM), dropping to initramfs shell."
fi

exec /bin/sh
EOF
    chmod 0755 "$ROOTFS_DIR/init"

    echo "[INITRAMFS] Packing $IMAGES_DIR/initramfs.cpio.gz..."
    (
        cd "$ROOTFS_DIR"
        find . -print0 | cpio --null -ov --format=newc 2>/dev/null | gzip -9 > "$IMAGES_DIR/initramfs.cpio.gz"
    )

    echo "[OK] Initramfs built: $IMAGES_DIR/initramfs.cpio.gz"
}

main() {
    download_sources
    build_kernel
    build_busybox
    build_initramfs
}

main "$@"

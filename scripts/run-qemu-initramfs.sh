#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
IMAGES_DIR="$DISTRO_ROOT/images"
KERNEL="$IMAGES_DIR/bzImage"
INITRAMFS="$IMAGES_DIR/initramfs.cpio.gz"

if [[ ! -f "$KERNEL" || ! -f "$INITRAMFS" ]]; then
    echo "Error: Missing $KERNEL or $INITRAMFS. Run scripts/01-build-core.sh first." >&2
    exit 1
fi

KVM_ARGS=()
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    KVM_ARGS=(-enable-kvm -cpu host)
fi

exec qemu-system-x86_64 \
    "${KVM_ARGS[@]}" \
    -m 512M \
    -kernel "$KERNEL" \
    -initrd "$INITRAMFS" \
    -nographic \
    -append "console=ttyS0"

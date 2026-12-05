#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISK_IMG="$DISTRO_ROOT/images/disk.img"
ISO_IMG="$DISTRO_ROOT/images/custom-linux-x86_64.iso"

USE_ISO=0
if [[ "${1:-}" == "--iso" ]]; then
    USE_ISO=1
fi

OVMF_FD=""
for candidate in \
    /usr/share/edk2/x64/OVMF.4m.fd \
    /usr/share/edk2/x64/OVMF.fd \
    /usr/share/OVMF/OVMF_CODE.fd \
    /usr/share/qemu/OVMF.fd
do
    if [[ -f "$candidate" ]]; then
        OVMF_FD="$candidate"
        break
    fi
done

if [[ -z "$OVMF_FD" ]]; then
    echo "Error: OVMF UEFI firmware not found. Install edk2-ovmf." >&2
    exit 1
fi

DRIVE_ARGS=()
if [[ "$USE_ISO" -eq 1 ]]; then
    [[ -f "$ISO_IMG" ]] || { echo "Error: Missing $ISO_IMG" >&2; exit 1; }
    DRIVE_ARGS=(-cdrom "$ISO_IMG" -boot d)
else
    [[ -f "$DISK_IMG" ]] || { echo "Error: Missing $DISK_IMG" >&2; exit 1; }
    DRIVE_ARGS=(-drive "file=$DISK_IMG,format=raw,if=virtio")
fi

SSH_PORT="${SSH_PORT:-2222}"
while ss -ltn 2>/dev/null | grep -qE ":${SSH_PORT}\b"; do
    SSH_PORT=$((SSH_PORT + 1))
done
echo "[QEMU-GUI] SSH forwarded on localhost:${SSH_PORT} -> guest:22"

KVM_ARGS=()
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    KVM_ARGS=(-enable-kvm -cpu host)
fi

COMMON_ARGS=(
    "${KVM_ARGS[@]}"
    -m 4G
    -smp 4
    -drive "if=pflash,format=raw,readonly=on,file=$OVMF_FD"
    "${DRIVE_ARGS[@]}"
    -device virtio-keyboard-pci
    -device virtio-tablet-pci
    -nic "user,model=virtio-net-pci,hostfwd=tcp::${SSH_PORT}-:22"
    -serial stdio
)

DEV_LIST="$(qemu-system-x86_64 -device help 2>&1 || true)"
if echo "$DEV_LIST" | grep -q '"virtio-vga-gl"'; then
    if qemu-system-x86_64 "${COMMON_ARGS[@]}" -device virtio-vga-gl -display gtk,gl=on,zoom-to-fit=on 2>/dev/null; then
        exit 0
    fi
fi

if echo "$DEV_LIST" | grep -q '"virtio-vga"'; then
    echo "[QEMU-GUI] GL context unavailable, falling back to software virtio-vga..."
    exec qemu-system-x86_64 "${COMMON_ARGS[@]}" -vga virtio -display gtk,zoom-to-fit=on
fi

echo "[QEMU-GUI] virtio-vga unavailable, falling back to standard VGA (-device VGA)..."
exec qemu-system-x86_64 "${COMMON_ARGS[@]}" -device VGA -display gtk,zoom-to-fit=on

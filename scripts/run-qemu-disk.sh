#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISK_IMG="$DISTRO_ROOT/images/disk.img"

if [[ ! -f "$DISK_IMG" ]]; then
    echo "Error: Missing $DISK_IMG. Run scripts/02-build-disk.sh first." >&2
    exit 1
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

SSH_PORT="${SSH_PORT:-2222}"
while ss -ltn 2>/dev/null | grep -qE ":${SSH_PORT}\b"; do
    SSH_PORT=$((SSH_PORT + 1))
done
echo "[QEMU] SSH forwarded on localhost:${SSH_PORT} -> guest:22 (ssh -p ${SSH_PORT} user@localhost)"

KVM_ARGS=()
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    KVM_ARGS=(-enable-kvm -cpu host)
fi

exec qemu-system-x86_64 \
    "${KVM_ARGS[@]}" \
    -m 512M \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_FD" \
    -drive file="$DISK_IMG",format=raw,if=virtio \
    -nic user,model=virtio-net-pci,hostfwd=tcp::"${SSH_PORT}"-:22 \
    -nographic

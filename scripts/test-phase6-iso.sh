#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
ISO_IMG="$DISTRO_ROOT/images/custom-linux-x86_64.iso"
TEST_KEY="$DISTRO_ROOT/build/test_id_ed25519"
SERIAL_LOG="$DISTRO_ROOT/build/qemu-iso-serial.log"
QEMU_PID=""

cleanup() {
    set +e
    if [[ -n "$QEMU_PID" ]] && kill -0 "$QEMU_PID" 2>/dev/null; then
        kill "$QEMU_PID" 2>/dev/null || true
        wait "$QEMU_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

if [[ ! -f "$ISO_IMG" || ! -f "$TEST_KEY" ]]; then
    echo "Error: Missing $ISO_IMG or $TEST_KEY. Run scripts/07-build-live-iso.sh first." >&2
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
    echo "Error: OVMF UEFI firmware not found." >&2
    exit 1
fi

SSH_PORT="${SSH_PORT:-2222}"
while ss -ltn 2>/dev/null | grep -qE ":${SSH_PORT}\b"; do
    SSH_PORT=$((SSH_PORT + 1))
done

KVM_ARGS=()
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    KVM_ARGS=(-enable-kvm -cpu host)
fi

rm -f "$SERIAL_LOG"
echo "[ISO-TEST] Booting $ISO_IMG via OVMF UEFI (SSH on localhost:${SSH_PORT})..."
qemu-system-x86_64 \
    "${KVM_ARGS[@]}" \
    -m 1024M \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_FD" \
    -cdrom "$ISO_IMG" \
    -boot d \
    -nic user,model=virtio-net-pci,hostfwd=tcp::"${SSH_PORT}"-:22 \
    -serial file:"$SERIAL_LOG" \
    -display none &
QEMU_PID=$!

SSH_OPTS=(-i "$TEST_KEY" -p "$SSH_PORT" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=2 -o LogLevel=ERROR)

echo "[ISO-TEST] Waiting for Dropbear SSH on port ${SSH_PORT}..."
ready=0
for _ in $(seq 1 40); do
    if ssh "${SSH_OPTS[@]}" root@localhost "true" 2>/dev/null; then
        ready=1
        break
    fi
    sleep 1
done

if [[ "$ready" -ne 1 ]]; then
    echo "Error: Timed out waiting for SSH on Live ISO. Serial log tail:" >&2
    tail -n 30 "$SERIAL_LOG" >&2 || true
    exit 1
fi

echo "[ISO-TEST 1/3] Verifying boot=live and overlayfs root mount..."
ssh "${SSH_OPTS[@]}" root@localhost "grep -q 'boot=live' /proc/cmdline && grep -q ' / overlay ' /proc/mounts"
echo "[PASS 1/3] Live ISO booted with overlayfs on /."

echo "[ISO-TEST 2/3] Verifying writable / in RAM (tmpfs upperdir)..."
ssh "${SSH_OPTS[@]}" root@localhost "echo 'live-ok' > /root/live-write-test && grep -q 'live-ok' /root/live-write-test && rm -f /root/live-write-test"
echo "[PASS 2/3] Root filesystem is writable in RAM."

echo "[ISO-TEST 3/3] Checking serial log for login prompt and zero sig=31 crashes..."
grep -q "custom-linux login:" "$SERIAL_LOG"
if grep -q "sig=31" "$SERIAL_LOG"; then
    echo "Error: Found sig=31 crash in serial log!" >&2
    exit 1
fi
ssh "${SSH_OPTS[@]}" root@localhost "poweroff -f" >/dev/null 2>&1 || true
echo "[PASS 3/3] Live ISO E2E verification passed!"

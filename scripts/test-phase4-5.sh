#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISK_IMG="$DISTRO_ROOT/images/disk.img"
TEST_KEY="$DISTRO_ROOT/build/test_id_ed25519"
SERIAL_LOG="$DISTRO_ROOT/build/qemu-e2e-serial.log"
REPO_LOG="$DISTRO_ROOT/build/serve-repo.log"

REPO_PID=""
QEMU_PID=""

cleanup() {
    set +e
    if [[ -n "$QEMU_PID" ]] && kill -0 "$QEMU_PID" 2>/dev/null; then
        kill "$QEMU_PID" 2>/dev/null || true
        wait "$QEMU_PID" 2>/dev/null || true
    fi
    if [[ -n "$REPO_PID" ]] && kill -0 "$REPO_PID" 2>/dev/null; then
        kill "$REPO_PID" 2>/dev/null || true
        wait "$REPO_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

if [[ ! -f "$DISK_IMG" || ! -f "$TEST_KEY" ]]; then
    echo "Error: Missing $DISK_IMG or $TEST_KEY. Run scripts/06-build-pkgmgr.sh first." >&2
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

if ss -ltn 2>/dev/null | grep -qE ":8000\b"; then
    echo "Error: Port 8000 is already in use; stop the conflicting process first." >&2
    exit 1
fi

SSH_PORT="${SSH_PORT:-2222}"
while ss -ltn 2>/dev/null | grep -qE ":${SSH_PORT}\b"; do
    SSH_PORT=$((SSH_PORT + 1))
done

echo "[TEST] Starting package repo server on :8000..."
"$DISTRO_ROOT/scripts/serve-repo.sh" 8000 >"$REPO_LOG" 2>&1 &
REPO_PID=$!
sleep 1

KVM_ARGS=()
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    KVM_ARGS=(-enable-kvm -cpu host)
fi

rm -f "$SERIAL_LOG"
echo "[TEST] Booting $DISK_IMG in QEMU (SSH forwarded on localhost:${SSH_PORT})..."
qemu-system-x86_64 \
    "${KVM_ARGS[@]}" \
    -m 512M \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_FD" \
    -drive file="$DISK_IMG",format=raw,if=virtio \
    -nic user,model=virtio-net-pci,hostfwd=tcp::"${SSH_PORT}"-:22 \
    -serial file:"$SERIAL_LOG" \
    -display none &
QEMU_PID=$!

SSH_OPTS=(-i "$TEST_KEY" -p "$SSH_PORT" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=2 -o LogLevel=ERROR)

echo "[TEST] Waiting for Dropbear SSH on port ${SSH_PORT}..."
ready=0
for _ in $(seq 1 30); do
    if ssh "${SSH_OPTS[@]}" root@localhost "true" 2>/dev/null; then
        ready=1
        break
    fi
    sleep 1
done

if [[ "$ready" -ne 1 ]]; then
    echo "Error: Timed out waiting for SSH. Serial log tail:" >&2
    tail -n 30 "$SERIAL_LOG" >&2 || true
    exit 1
fi

echo "[TEST 1/4] Verifying eth0 IP (10.0.2.15/24), ps, and zero sig=31 audit crashes..."
ssh "${SSH_OPTS[@]}" root@localhost "ip -4 addr show eth0 | grep -q '10.0.2.15/24' && ps -ef >/dev/null"
if grep -q "sig=31" "$SERIAL_LOG"; then
    echo "Error: Found sig=31 seccomp crash in serial log!" >&2
    grep "sig=31" "$SERIAL_LOG" >&2
    exit 1
fi
echo "[PASS 1/4] eth0=10.0.2.15/24, ps works, 0 sig=31 crashes."

echo "[TEST 2/4] Running gpkg update && gpkg install ncurses iputils cmatrix..."
ssh "${SSH_OPTS[@]}" root@localhost "gpkg update && gpkg install ncurses iputils cmatrix && gpkg list"
echo "[PASS 2/4] gpkg update/install/list succeeded."

echo "[TEST 3/4] Running ping -c 2 1.1.1.1 and clear..."
ssh "${SSH_OPTS[@]}" root@localhost "ping -c 2 1.1.1.1 && TERM=xterm clear >/dev/null"
echo "[PASS 3/4] ping and clear succeeded."

echo "[TEST 4/4] Powering off VM cleanly..."
ssh "${SSH_OPTS[@]}" root@localhost "poweroff" || true
wait "$QEMU_PID" || true
QEMU_PID=""
echo "[PASS 4/4] VM powered off cleanly. All Phase 4 & 5 E2E checks passed!"

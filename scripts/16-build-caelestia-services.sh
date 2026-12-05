#!/usr/bin/env bash
# ==============================================================================
# Stage 16: Caelestia System Daemons & Desktop Tools
#   NetworkManager + nmcli + wpa_supplicant, BlueZ, UPower, power-profiles-daemon,
#   wpctl / pipewire-pulse, btop, fastfetch, neovim, git
# ==============================================================================
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
BUILD_DIR="${BUILD_DIR:-$DISTRO_ROOT/build}"
NATIVE_ROOTFS="${NATIVE_ROOT:-$BUILD_DIR/rootfs-native}"
OVERLAY_DIR="${OVERLAY_DIR:-$DISTRO_ROOT/rootfs-overlay}"
IMAGES_DIR="${IMAGES_DIR:-$DISTRO_ROOT/images}"

GHOSTTY_LIB="$NATIVE_ROOTFS/opt/ghostty/lib"
CAELESTIA_LIB="$NATIVE_ROOTFS/opt/caelestia/lib"
SVC_OPT="$NATIVE_ROOTFS/opt/caelestia-services"

NO_SYNC=0
for arg in "$@"; do
    case "$arg" in
        --no-sync) NO_SYNC=1 ;;
    esac
done

copy_elf_deps() {
    local target="$1"
    while IFS= read -r lib; do
        [[ -f "$lib" ]] || continue
        local base
        base="$(basename "$lib")"
        [[ "$base" == ld-linux-x86-64.so.2 ]] && continue
        [[ -f "$GHOSTTY_LIB/$base" ]] && continue
        [[ -f "$CAELESTIA_LIB/$base" ]] && continue
        [[ -f "$SVC_OPT/lib/$base" ]] && continue
        cp -nL "$lib" "$SVC_OPT/lib/$base"
    done < <(LD_LIBRARY_PATH="$SVC_OPT/lib:$CAELESTIA_LIB:$GHOSTTY_LIB:${LD_LIBRARY_PATH:-}" ldd "$target" 2>/dev/null | awk '/=> \//{print $3}')
}

make_wrapper() {
    local name="$1"
    local bin_path="$2"
    shift 2
    local extra_env=("$@")

    {
        echo '#!/bin/sh'
        for e in "${extra_env[@]}"; do
            echo "$e"
        done
        echo "exec /opt/ghostty/lib/ld-linux-x86-64.so.2 --library-path /opt/caelestia-services/lib:/opt/caelestia/lib:/opt/ghostty/lib $bin_path \"\$@\""
    } > "$NATIVE_ROOTFS/usr/bin/$name"
    chmod 0755 "$NATIVE_ROOTFS/usr/bin/$name"
}

bundle_services_and_tools() {
    echo "[SERVICES] Bundling NetworkManager, BlueZ, UPower, power-profiles-daemon, wpctl & CLI tools..."
    rm -rf "$SVC_OPT"
    mkdir -p "$SVC_OPT/bin" "$SVC_OPT/lib" "$SVC_OPT/share" \
             "$NATIVE_ROOTFS/usr/bin" "$NATIVE_ROOTFS/usr/sbin"

    local bins=(
        /usr/bin/NetworkManager
        /usr/bin/nmcli
        /usr/bin/wpa_supplicant
        /usr/bin/wpa_cli
        /usr/lib/bluetooth/bluetoothd
        /usr/bin/bluetoothctl
        /usr/lib/upowerd
        /usr/bin/upower
        /usr/lib/power-profiles-daemon
        /usr/bin/powerprofilesctl
        /usr/bin/wpctl
        /usr/bin/pipewire-pulse
        /usr/bin/pactl
        /usr/bin/btop
        /usr/bin/fastfetch
        /usr/bin/nvim
        /usr/bin/git
    )

    for src in "${bins[@]}"; do
        if [[ -x "$src" ]]; then
            local name
            name="$(basename "$src")"
            if file -L "$src" | grep -q "ELF"; then
                cp -L "$src" "$SVC_OPT/bin/$name"
                chmod 0755 "$SVC_OPT/bin/$name"
                copy_elf_deps "$src"
            else
                cp -L "$src" "$NATIVE_ROOTFS/usr/bin/$name"
                chmod 0755 "$NATIVE_ROOTFS/usr/bin/$name"
            fi
        fi
    done

    # NetworkManager plugins
    if [[ -d /usr/lib/NetworkManager ]]; then
        cp -a /usr/lib/NetworkManager "$SVC_OPT/lib/"
        while IFS= read -r -d '' so; do
            copy_elf_deps "$so"
        done < <(find "$SVC_OPT/lib/NetworkManager" -name '*.so' -print0)
    fi

    # Neovim runtime & lua/lpeg + git-core helpers
    [[ -d /usr/share/nvim ]] && cp -a /usr/share/nvim "$SVC_OPT/share/"
    if [[ -f /usr/lib/lua/5.1/lpeg.so ]]; then
        mkdir -p "$NATIVE_ROOTFS/usr/lib/lua/5.1"
        cp -L /usr/lib/lua/5.1/lpeg.so "$NATIVE_ROOTFS/usr/lib/lua/5.1/lpeg.so"
    fi
    if [[ -d /usr/lib/git-core ]]; then
        mkdir -p "$SVC_OPT/lib/git-core"
        for g in git-remote-http git-remote-https; do
            if [[ -x "/usr/lib/git-core/$g" ]]; then
                cp -L "/usr/lib/git-core/$g" "$SVC_OPT/lib/git-core/$g"
                copy_elf_deps "/usr/lib/git-core/$g"
            fi
        done
    fi

    # Second pass for transitive shared libs
    for so in "$SVC_OPT/lib/"*.so*; do
        [[ -f "$so" ]] && copy_elf_deps "$so"
    done

    # Create /usr/bin wrappers
    for name in NetworkManager nmcli wpa_supplicant wpa_cli bluetoothd bluetoothctl upowerd upower power-profiles-daemon pactl btop fastfetch; do
        if [[ -x "$SVC_OPT/bin/$name" ]]; then
            make_wrapper "$name" "/opt/caelestia-services/bin/$name"
        fi
    done
    for name in wpctl pipewire-pulse; do
        if [[ -x "$SVC_OPT/bin/$name" ]]; then
            make_wrapper "$name" "/opt/caelestia-services/bin/$name" \
                'export SPA_PLUGIN_DIR="/opt/caelestia/lib/spa-0.2"' \
                'export PIPEWIRE_MODULE_DIR="/opt/caelestia/lib/pipewire-0.3"'
        fi
    done
    ln -sf pipewire-pulse "$NATIVE_ROOTFS/usr/bin/pw-pulse"

    if [[ -x "$SVC_OPT/bin/nvim" ]]; then
        make_wrapper "nvim" "/opt/caelestia-services/bin/nvim" \
            'export VIMRUNTIME="/opt/caelestia-services/share/nvim/runtime"'
    fi
    if [[ -x "$SVC_OPT/bin/git" ]]; then
        make_wrapper "git" "/opt/caelestia-services/bin/git" \
            'export GIT_EXEC_PATH="/opt/caelestia-services/lib/git-core"'
    fi

    echo "[OK] Services bundled ($(du -sh "$SVC_OPT" | awk '{print $1}'))"
}

configure_dbus_and_nm() {
    echo "[DBUS/NM] Installing D-Bus policies and NetworkManager config into $OVERLAY_DIR..."
    rm -f "$OVERLAY_DIR/usr/bin/nmcli" "$NATIVE_ROOTFS/usr/bin/nmcli.shim"

    mkdir -p "$OVERLAY_DIR/etc/dbus-1/system.d" \
             "$OVERLAY_DIR/etc/NetworkManager/conf.d" \
             "$OVERLAY_DIR/etc/NetworkManager/system-connections" \
             "$OVERLAY_DIR/var/lib/NetworkManager" \
             "$OVERLAY_DIR/var/lib/bluetooth" \
             "$OVERLAY_DIR/var/lib/power-profiles-daemon" \
             "$OVERLAY_DIR/var/lib/upower"

    for conf in \
        bluetooth.conf \
        net.hadess.PowerProfiles.conf \
        org.freedesktop.UPower.PowerProfiles.conf \
        org.freedesktop.UPower.conf \
        org.freedesktop.NetworkManager.conf \
        nm-dispatcher.conf \
        nm-priv-helper.conf \
        wpa_supplicant.conf; do
        if [[ -f "/usr/share/dbus-1/system.d/$conf" ]]; then
            cp -f "/usr/share/dbus-1/system.d/$conf" "$OVERLAY_DIR/etc/dbus-1/system.d/$conf"
        fi
    done

    cat <<'EOF' > "$OVERLAY_DIR/etc/dbus-1/system.d/99-malik-caelestia.conf"
<!DOCTYPE busconfig PUBLIC
 "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy group="wheel">
    <allow send_destination="org.freedesktop.NetworkManager"/>
    <allow send_destination="org.bluez"/>
    <allow send_destination="org.freedesktop.UPower"/>
    <allow send_destination="org.freedesktop.UPower.PowerProfiles"/>
    <allow send_destination="net.hadess.PowerProfiles"/>
  </policy>
  <policy user="user">
    <allow send_destination="org.freedesktop.NetworkManager"/>
    <allow send_destination="org.bluez"/>
    <allow send_destination="org.freedesktop.UPower"/>
    <allow send_destination="org.freedesktop.UPower.PowerProfiles"/>
    <allow send_destination="net.hadess.PowerProfiles"/>
  </policy>
</busconfig>
EOF

    cat <<'EOF' > "$OVERLAY_DIR/etc/NetworkManager/NetworkManager.conf"
[main]
plugins=keyfile
dhcp=internal

[device]
wifi.backend=wpa_supplicant
EOF
}

DISK_LOOP_DEV=""
DISK_MNT_DIR=""

cleanup_disk() {
    set +e
    [[ -n "${DISK_MNT_DIR:-}" ]] && sudo umount "$DISK_MNT_DIR" 2>/dev/null || true
    [[ -n "${DISK_LOOP_DEV:-}" ]] && sudo losetup -d "$DISK_LOOP_DEV" 2>/dev/null || true
    [[ -n "${DISK_MNT_DIR:-}" ]] && rmdir "$DISK_MNT_DIR" 2>/dev/null || true
}

sync_disk_and_iso() {
    if [[ "$NO_SYNC" -eq 0 && -f "$IMAGES_DIR/disk.img" ]]; then
        echo "[DISK] Syncing $NATIVE_ROOTFS and $OVERLAY_DIR into $IMAGES_DIR/disk.img (p3)..."
        DISK_MNT_DIR="$(mktemp -d)"
        trap cleanup_disk EXIT

        DISK_LOOP_DEV="$(sudo losetup --find --show --partscan "$IMAGES_DIR/disk.img")"
        sudo mount "${DISK_LOOP_DEV}p3" "$DISK_MNT_DIR"
        sudo rsync -a "$NATIVE_ROOTFS/" "$DISK_MNT_DIR/"
        sudo rsync -a "$OVERLAY_DIR/" "$DISK_MNT_DIR/"
        sudo chown -R 0:0 "$DISK_MNT_DIR"
        sudo chown -R 1000:1000 "$DISK_MNT_DIR/home/user"
        sudo chmod 4755 "$DISK_MNT_DIR/usr/bin/sudo" 2>/dev/null || true
        sync
        cleanup_disk
        trap - EXIT
    fi

    echo "[ISO] Rebuilding live ISO via scripts/07-build-live-iso.sh..."
    "$DISTRO_ROOT/scripts/07-build-live-iso.sh"
}

main() {
    bundle_services_and_tools
    configure_dbus_and_nm
    sync_disk_and_iso
}

main "$@"

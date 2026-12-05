#!/usr/bin/env bash
# ==============================================================================
# Stage 14B: Hyprland + Mesa llvmpipe + pcmanfm-gtk3 GUI File Manager
# ==============================================================================
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SOURCES_DIR="${SOURCES_DIR:-$DISTRO_ROOT/sources}"
NATIVE_ROOTFS="${NATIVE_ROOT:-$DISTRO_ROOT/build/rootfs-native}"
OVERLAY_DIR="${OVERLAY_DIR:-$DISTRO_ROOT/rootfs-overlay}"
GHOSTTY_LIB="$NATIVE_ROOTFS/opt/ghostty/lib"
HYPR_DIR="$NATIVE_ROOTFS/opt/hyprland"
PCMAN_DIR="$NATIVE_ROOTFS/opt/pcmanfm"

ensure_mesa_base() {
    if [[ ! -x "$GHOSTTY_LIB/ld-linux-x86-64.so.2" ]]; then
        "$DISTRO_ROOT/scripts/14-bundle-ghostty.sh"
    fi
}

bundle_hyprland() {
    echo "[HYPRLAND] Bundling Hyprland + hyprctl into $HYPR_DIR..."
    rm -rf "$HYPR_DIR"
    mkdir -p "$HYPR_DIR/bin" "$HYPR_DIR/lib" "$NATIVE_ROOTFS/usr/bin"

    cp -L /usr/bin/Hyprland "$HYPR_DIR/bin/Hyprland"
    cp -L /usr/bin/hyprctl  "$HYPR_DIR/bin/hyprctl"
    chmod 0755 "$HYPR_DIR/bin/Hyprland" "$HYPR_DIR/bin/hyprctl"

    for t in /usr/bin/Hyprland /usr/bin/hyprctl; do
        while IFS= read -r lib; do
            [[ -f "$lib" ]] || continue
            local base
            base="$(basename "$lib")"
            [[ "$base" == ld-linux-x86-64.so.2 ]] && continue
            [[ -f "$GHOSTTY_LIB/$base" ]] && continue
            cp -nL "$lib" "$HYPR_DIR/lib/$base"
        done < <(ldd "$t" 2>/dev/null | awk '/=> \//{print $3}')
    done

    cat <<'EOF' > "$NATIVE_ROOTFS/usr/bin/Hyprland"
#!/bin/sh
export XDG_DATA_DIRS="/opt/ghostty/share:${XDG_DATA_DIRS:-/usr/share}"
export __EGL_VENDOR_LIBRARY_FILENAMES="/opt/ghostty/share/glvnd/egl_vendor.d/50_mesa.json"
export LIBGL_DRIVERS_PATH="/opt/ghostty/lib/dri"
exec /opt/ghostty/lib/ld-linux-x86-64.so.2 --library-path /opt/hyprland/lib:/opt/ghostty/lib /opt/hyprland/bin/Hyprland "$@"
EOF
    cat <<'EOF' > "$NATIVE_ROOTFS/usr/bin/hyprctl"
#!/bin/sh
exec /opt/ghostty/lib/ld-linux-x86-64.so.2 --library-path /opt/hyprland/lib:/opt/ghostty/lib /opt/hyprland/bin/hyprctl "$@"
EOF
    chmod 0755 "$NATIVE_ROOTFS/usr/bin/Hyprland" "$NATIVE_ROOTFS/usr/bin/hyprctl"
    echo "[OK] Hyprland bundled ($(du -sh "$HYPR_DIR" | awk '{print $1}'))"
}

bundle_pcmanfm() {
    echo "[FM] Bundling pcmanfm-gtk3 + GTK3 + icons + MIME into $PCMAN_DIR..."
    rm -rf "$PCMAN_DIR"
    mkdir -p "$PCMAN_DIR/lib" "$PCMAN_DIR/share/icons" "$PCMAN_DIR/share/mime" "$SOURCES_DIR/pcmanfm-pkgs"

    local urls=(
        "https://stable-mirror.omarchy.org/extra/os/x86_64/libfm-extra-1.4.1-1-x86_64.pkg.tar.zst"
        "https://stable-mirror.omarchy.org/extra/os/x86_64/menu-cache-1.1.1-2-x86_64.pkg.tar.zst"
        "https://stable-mirror.omarchy.org/extra/os/x86_64/libfm-1.4.1-1-x86_64.pkg.tar.zst"
        "https://stable-mirror.omarchy.org/extra/os/x86_64/libfm-gtk3-1.4.1-1-x86_64.pkg.tar.zst"
        "https://stable-mirror.omarchy.org/extra/os/x86_64/lxmenu-data-0.1.7-1-any.pkg.tar.zst"
        "https://stable-mirror.omarchy.org/extra/os/x86_64/pcmanfm-1.4.0-2-x86_64.pkg.tar.zst"
    )
    local tmp_ext="$DISTRO_ROOT/build/pcmanfm-extract"
    rm -rf "$tmp_ext"
    mkdir -p "$tmp_ext"
    for u in "${urls[@]}"; do
        local f="$SOURCES_DIR/pcmanfm-pkgs/$(basename "$u")"
        if [[ ! -f "$f" ]]; then
            curl -fL --retry 3 -o "$f" "$u"
        fi
        tar --zstd -xf "$f" -C "$tmp_ext" --exclude='.PKGINFO' --exclude='.MTREE' --exclude='.BUILDINFO'
    done

    cp -a "$tmp_ext/usr/bin" "$PCMAN_DIR/"
    cp -a "$tmp_ext/usr/lib/"*.so* "$PCMAN_DIR/lib/" 2>/dev/null || true
    cp -a "$tmp_ext/usr/share/"* "$PCMAN_DIR/share/" 2>/dev/null || true
    mkdir -p "$PCMAN_DIR/etc"
    [[ -d "$tmp_ext/etc" ]] && cp -a "$tmp_ext/etc/." "$PCMAN_DIR/etc/"
    [[ -d "$tmp_ext/etc/xdg" ]] && cp -a "$tmp_ext/etc/xdg/." "$NATIVE_ROOTFS/etc/xdg/"

    # Bundle pcmanfm/libfm/GTK3 & transitive deps from host (skipping libs already in /opt/ghostty/lib)
    for t in "$PCMAN_DIR/bin/pcmanfm" "$PCMAN_DIR/lib/"*.so* /usr/lib/libgtk-3.so.0 /usr/lib/libgdk-3.so.0 /usr/lib/libatk-bridge-2.0.so.0 /usr/lib/libatspi.so.0 /usr/lib/libexif.so.12; do
        [[ -f "$t" ]] || continue
        [[ "$t" == /usr/lib/* ]] && cp -nL "$t" "$PCMAN_DIR/lib/$(basename "$t")"
        while IFS= read -r lib; do
            [[ -f "$lib" ]] || continue
            local base
            base="$(basename "$lib")"
            [[ "$base" == ld-linux-x86-64.so.2 ]] && continue
            [[ -f "$GHOSTTY_LIB/$base" ]] && continue
            cp -nL "$lib" "$PCMAN_DIR/lib/$base"
        done < <(LD_LIBRARY_PATH="$PCMAN_DIR/lib:$GHOSTTY_LIB" ldd "$t" 2>/dev/null | awk '/=> \//{print $3}')
    done

    # Standard icons, MIME database & glycin SVG/image loaders
    if [[ -d /usr/share/icons/Adwaita ]]; then
        cp -a /usr/share/icons/Adwaita "$PCMAN_DIR/share/icons/"
    fi
    if [[ -d /usr/share/icons/hicolor ]]; then
        cp -a /usr/share/icons/hicolor "$PCMAN_DIR/share/icons/"
    fi
    if [[ -d /usr/share/mime ]]; then
        cp -a /usr/share/mime "$PCMAN_DIR/share/"
    fi
    if [[ -d /usr/share/glycin-loaders ]]; then
        cp -a /usr/share/glycin-loaders "$PCMAN_DIR/share/"
        mkdir -p "$PCMAN_DIR/lib/glycin-loaders/2+" "$NATIVE_ROOTFS/usr/lib/glycin-loaders/2+"
        if [[ -x /usr/bin/bwrap ]]; then
            cp -L /usr/bin/bwrap "$PCMAN_DIR/bin/bwrap"
            while IFS= read -r lib; do
                [[ -f "$lib" ]] || continue
                local base
                base="$(basename "$lib")"
                [[ "$base" == ld-linux-x86-64.so.2 ]] && continue
                [[ -f "$GHOSTTY_LIB/$base" ]] && continue
                cp -nL "$lib" "$PCMAN_DIR/lib/$base"
            done < <(ldd /usr/bin/bwrap 2>/dev/null | awk '/=> \//{print $3}')
            cat <<'EOF' > "$NATIVE_ROOTFS/usr/bin/bwrap"
#!/bin/sh
exec /opt/ghostty/lib/ld-linux-x86-64.so.2 --library-path /opt/pcmanfm/lib:/opt/ghostty/lib /opt/pcmanfm/bin/bwrap "$@"
EOF
            chmod 0755 "$NATIVE_ROOTFS/usr/bin/bwrap"
        fi
        for g in glycin-svg glycin-image-rs; do
            if [[ -x "/usr/lib/glycin-loaders/2+/$g" ]]; then
                cp -L "/usr/lib/glycin-loaders/2+/$g" "$PCMAN_DIR/lib/glycin-loaders/2+/$g"
                while IFS= read -r lib; do
                    [[ -f "$lib" ]] || continue
                    local base
                    base="$(basename "$lib")"
                    [[ "$base" == ld-linux-x86-64.so.2 ]] && continue
                    [[ -f "$GHOSTTY_LIB/$base" ]] && continue
                    cp -nL "$lib" "$PCMAN_DIR/lib/$base"
                done < <(ldd "/usr/lib/glycin-loaders/2+/$g" 2>/dev/null | awk '/=> \//{print $3}')
                cat <<EOF > "$NATIVE_ROOTFS/usr/lib/glycin-loaders/2+/$g"
#!/bin/sh
exec /opt/ghostty/lib/ld-linux-x86-64.so.2 --library-path /opt/pcmanfm/lib:/opt/ghostty/lib /opt/pcmanfm/lib/glycin-loaders/2+/$g "\$@"
EOF
                chmod 0755 "$NATIVE_ROOTFS/usr/lib/glycin-loaders/2+/$g"
            fi
        done
    fi
    rm -rf "$tmp_ext"

    cat <<'EOF' > "$NATIVE_ROOTFS/usr/bin/pcmanfm"
#!/bin/sh
export GDK_BACKEND=wayland
export XDG_DATA_DIRS="/opt/pcmanfm/share:/opt/ghostty/share:${XDG_DATA_DIRS:-/usr/share}"
export GTK_THEME=Adwaita:dark
exec /opt/ghostty/lib/ld-linux-x86-64.so.2 --library-path /opt/pcmanfm/lib:/opt/ghostty/lib /opt/pcmanfm/bin/pcmanfm "$@"
EOF
    chmod 0755 "$NATIVE_ROOTFS/usr/bin/pcmanfm"
    echo "[OK] pcmanfm-gtk3 bundled ($(du -sh "$PCMAN_DIR" | awk '{print $1}'))"
}

main() {
    ensure_mesa_base
    bundle_hyprland
    bundle_pcmanfm
}

main "$@"

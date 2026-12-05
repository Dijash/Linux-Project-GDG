#!/usr/bin/env bash
# ==============================================================================
# Stage 14: Self-Contained Ghostty Terminal Runtime Bundle (/opt/ghostty)
# ==============================================================================
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
NATIVE_ROOTFS="${NATIVE_ROOT:-$DISTRO_ROOT/build/rootfs-native}"
OVERLAY_DIR="${OVERLAY_DIR:-$DISTRO_ROOT/rootfs-overlay}"
GHOSTTY_DIR="$NATIVE_ROOTFS/opt/ghostty"

if [[ ! -x /usr/bin/ghostty ]]; then
    echo "Error: /usr/bin/ghostty not found on host." >&2
    exit 1
fi

echo "[GHOSTTY] Bundling self-contained Ghostty runtime into $GHOSTTY_DIR..."
rm -rf "$GHOSTTY_DIR"
mkdir -p \
    "$GHOSTTY_DIR/bin" \
    "$GHOSTTY_DIR/lib/dri" \
    "$GHOSTTY_DIR/share/glvnd/egl_vendor.d" \
    "$GHOSTTY_DIR/share/glib-2.0/schemas" \
    "$NATIVE_ROOTFS/usr/bin"

cp -L /usr/bin/ghostty "$GHOSTTY_DIR/bin/ghostty"
cp -L /lib64/ld-linux-x86-64.so.2 "$GHOSTTY_DIR/lib/ld-linux-x86-64.so.2"
chmod 0755 "$GHOSTTY_DIR/bin/ghostty" "$GHOSTTY_DIR/lib/ld-linux-x86-64.so.2"

# Collect all transitive shared libraries for ghostty + Mesa software GL
TARGETS=(
    /usr/bin/ghostty
    /usr/lib/libEGL_mesa.so.0
    /usr/lib/libGLESv2.so.2
    /usr/lib/dri/libdril_dri.so
)
for t in "${TARGETS[@]}"; do
    [[ -e "$t" ]] || continue
    while IFS= read -r lib; do
        [[ -f "$lib" ]] || continue
        base="$(basename "$lib")"
        [[ "$base" == ld-linux-x86-64.so.2 ]] && continue
        cp -nL "$lib" "$GHOSTTY_DIR/lib/$base"
    done < <(ldd "$t" 2>/dev/null | awk '/=> \//{print $3}')
done

# Copy Mesa EGL & DRI software drivers
cp -L /usr/lib/libEGL_mesa.so.0 "$GHOSTTY_DIR/lib/libEGL_mesa.so.0"
cp -L /usr/lib/libGLESv2.so.2 "$GHOSTTY_DIR/lib/libGLESv2.so.2"
cp -L /usr/lib/dri/libdril_dri.so "$GHOSTTY_DIR/lib/dri/libdril_dri.so"
ln -sf libdril_dri.so "$GHOSTTY_DIR/lib/dri/swrast_dri.so"
ln -sf libdril_dri.so "$GHOSTTY_DIR/lib/dri/kms_swrast_dri.so"
cp /usr/share/glvnd/egl_vendor.d/50_mesa.json "$GHOSTTY_DIR/share/glvnd/egl_vendor.d/50_mesa.json"

# Copy Ghostty resources & GTK4 compiled GSettings schema
cp -a /usr/share/ghostty "$GHOSTTY_DIR/share/"
if [[ -f /usr/share/glib-2.0/schemas/gschemas.compiled ]]; then
    cp /usr/share/glib-2.0/schemas/gschemas.compiled "$GHOSTTY_DIR/share/glib-2.0/schemas/"
fi

# Create /usr/bin/ghostty wrapper
cat <<'EOF' > "$NATIVE_ROOTFS/usr/bin/ghostty"
#!/bin/sh
export LIBGL_ALWAYS_SOFTWARE=1
export GSK_RENDERER=gl
export GDK_BACKEND=wayland
export XDG_DATA_DIRS="/opt/ghostty/share:${XDG_DATA_DIRS:-/usr/share}"
export __EGL_VENDOR_LIBRARY_FILENAMES="/opt/ghostty/share/glvnd/egl_vendor.d/50_mesa.json"
export LIBGL_DRIVERS_PATH="/opt/ghostty/lib/dri"
exec /opt/ghostty/lib/ld-linux-x86-64.so.2 --library-path /opt/ghostty/lib /opt/ghostty/bin/ghostty "$@"
EOF
chmod 0755 "$NATIVE_ROOTFS/usr/bin/ghostty"

echo "[OK] Ghostty bundled into $GHOSTTY_DIR ($(du -sh "$GHOSTTY_DIR" | awk '{print $1}'))"

#!/usr/bin/env bash
# ==============================================================================
# Stage 15: Caelestia Shell + CLI + Qt6/Quickshell + PipeWire Integration
# ==============================================================================
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SOURCES_DIR="${SOURCES_DIR:-$DISTRO_ROOT/sources}"
BUILD_DIR="${BUILD_DIR:-$DISTRO_ROOT/build}"
NATIVE_ROOTFS="${NATIVE_ROOT:-$BUILD_DIR/rootfs-native}"
OVERLAY_DIR="${OVERLAY_DIR:-$DISTRO_ROOT/rootfs-overlay}"
IMAGES_DIR="${IMAGES_DIR:-$DISTRO_ROOT/images}"
PKG_CACHE="${PKG_CACHE:-$SOURCES_DIR/caelestia-pkgs}"

GHOSTTY_LIB="$NATIVE_ROOTFS/opt/ghostty/lib"
CAELESTIA_OPT="$NATIVE_ROOTFS/opt/caelestia"
SYSROOT="$BUILD_DIR/caelestia-sysroot"
STAGE="$BUILD_DIR/caelestia-stage"

NO_SYNC=0
REBUILD=0
for arg in "$@"; do
    case "$arg" in
        --no-sync) NO_SYNC=1 ;;
        --rebuild) REBUILD=1 ;;
    esac
done

ensure_sources_and_pkgs() {
    mkdir -p "$PKG_CACHE" "$SOURCES_DIR"

    if [[ ! -d "$SOURCES_DIR/caelestia-shell" ]]; then
        git clone --depth=1 https://github.com/caelestia-dots/shell.git "$SOURCES_DIR/caelestia-shell"
    fi
    if [[ ! -d "$SOURCES_DIR/caelestia-cli" ]]; then
        git clone --depth=1 https://github.com/caelestia-dots/cli.git "$SOURCES_DIR/caelestia-cli"
    fi
    if [[ ! -d "$SOURCES_DIR/cava" ]]; then
        git clone --depth=1 --branch 1.0.0 https://github.com/karlstav/cava.git "$SOURCES_DIR/cava"
    fi
    if [[ ! -d "$SOURCES_DIR/m3shapes" ]]; then
        git clone --depth=1 https://github.com/soramanew/m3shapes.git "$SOURCES_DIR/m3shapes"
    fi

    if [[ ! -f "$PKG_CACHE/MaterialSymbolsRounded.ttf" ]]; then
        curl -fsSL -o "$PKG_CACHE/MaterialSymbolsRounded.ttf" \
            "https://github.com/google/material-design-icons/raw/master/variablefont/MaterialSymbolsRounded%5BFILL%2CGRAD%2Copsz%2Cwght%5D.ttf"
    fi

    if [[ ! -f "$PKG_CACHE/playerctl.pkg.tar.zst" ]]; then
        curl -fsSL -o "$PKG_CACHE/playerctl.pkg.tar.zst" \
            "https://stable-mirror.omarchy.org/extra/os/x86_64/playerctl-2.4.1-5-x86_64.pkg.tar.zst"
    fi

    if [[ ! -d "$PKG_CACHE/pydeps/materialyoucolor" ]]; then
        mkdir -p "$PKG_CACHE/pydeps"
        uv pip install --python /usr/bin/python3 --target "$PKG_CACHE/pydeps" pillow materialyoucolor
    fi
}

build_caelestia_shell() {
    if [[ "$REBUILD" -eq 0 && -f "$STAGE/etc/xdg/quickshell/caelestia/shell.qml" && -d "$STAGE/usr/lib/qt6/qml/Caelestia" ]]; then
        echo "[CAELESTIA] Using existing staged build in $STAGE (pass --rebuild to recompile)."
        return 0
    fi
    echo "[CAELESTIA] Preparing C++ build sysroot ($SYSROOT)..."
    mkdir -p "$SYSROOT/usr/include/cava" "$SYSROOT/usr/lib/pkgconfig"

    for pkg in \
        /var/cache/pacman/pkg/libqalculate-*.pkg.tar.zst \
        /var/cache/pacman/pkg/aubio-*.pkg.tar.zst; do
        [[ -f "$pkg" ]] && bsdtar -xpf "$pkg" -C "$SYSROOT"
    done

    cp "$SOURCES_DIR/cava/cavacore.h" "$SYSROOT/usr/include/cava/cavacore.h"
    gcc -shared -fPIC -O2 "$SOURCES_DIR/cava/cavacore.c" -lm -lfftw3 \
        -Wl,-soname,libcava.so -o "$SYSROOT/usr/lib/libcava.so"

    cat <<EOF > "$SYSROOT/usr/lib/pkgconfig/libcava.pc"
prefix=$SYSROOT/usr
exec_prefix=\${prefix}
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: libcava
Description: Cava core audio visualizer library
Version: 1.0.0
Libs: -L\${libdir} -lcava -lm -lfftw3
Cflags: -I\${includedir}
EOF

    for pc in "$SYSROOT/usr/lib/pkgconfig/"*.pc; do
        [[ -f "$pc" ]] && sed -i "s|^prefix=/usr|prefix=$SYSROOT/usr|" "$pc"
    done

    echo "[CAELESTIA] Building caelestia-shell (extras;plugin;shell)..."
    export PKG_CONFIG_PATH="$SYSROOT/usr/lib/pkgconfig"
    export CMAKE_PREFIX_PATH="$SYSROOT/usr"
    rm -rf "$BUILD_DIR/caelestia-build" "$STAGE"
    cmake -S "$SOURCES_DIR/caelestia-shell" -B "$BUILD_DIR/caelestia-build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DVERSION=1.0.0 \
        -DGIT_REVISION=malik \
        -DDISTRIBUTOR="MALIK Linux" \
        -DCMAKE_INSTALL_PREFIX=/usr \
        -DINSTALL_LIBDIR=lib \
        -DINSTALL_QMLDIR=lib/qt6/qml \
        -DINSTALL_QSCONFDIR=/etc/xdg/quickshell/caelestia \
        -DCMAKE_CXX_FLAGS="-I$SYSROOT/usr/include" \
        -DCMAKE_EXE_LINKER_FLAGS="-L$SYSROOT/usr/lib" \
        -DCMAKE_SHARED_LINKER_FLAGS="-L$SYSROOT/usr/lib"

    cmake --build "$BUILD_DIR/caelestia-build" -j"$(nproc)"
    DESTDIR="$STAGE" cmake --install "$BUILD_DIR/caelestia-build"

    echo "[CAELESTIA] Building M3Shapes..."
    rm -rf "$BUILD_DIR/m3shapes-build" "$BUILD_DIR/m3shapes-stage"
    cmake -S "$SOURCES_DIR/m3shapes" -B "$BUILD_DIR/m3shapes-build" -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX=/usr
    cmake --build "$BUILD_DIR/m3shapes-build" -j"$(nproc)"
    DESTDIR="$BUILD_DIR/m3shapes-stage" cmake --install "$BUILD_DIR/m3shapes-build"
}

copy_elf_deps() {
    local target="$1"
    while IFS= read -r lib; do
        [[ -f "$lib" ]] || continue
        local base
        base="$(basename "$lib")"
        [[ "$base" == ld-linux-x86-64.so.2 ]] && continue
        [[ -f "$GHOSTTY_LIB/$base" ]] && continue
        [[ -f "$CAELESTIA_OPT/lib/$base" ]] && continue
        cp -nL "$lib" "$CAELESTIA_OPT/lib/$base"
    done < <(LD_LIBRARY_PATH="$SYSROOT/usr/lib:$CAELESTIA_OPT/lib:$CAELESTIA_OPT/qt6/qml/Caelestia/lib:${LD_LIBRARY_PATH:-}" ldd "$target" 2>/dev/null | awk '/=> \//{print $3}')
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
        echo "exec /opt/ghostty/lib/ld-linux-x86-64.so.2 --library-path /opt/caelestia/lib:/opt/hyprland/lib:/opt/ghostty/lib $bin_path \"\$@\""
    } > "$NATIVE_ROOTFS/usr/bin/$name"
    chmod 0755 "$NATIVE_ROOTFS/usr/bin/$name"
}

bundle_runtime() {
    echo "[CAELESTIA] Bundling Quickshell, Qt6, PipeWire, CLI & tools into $CAELESTIA_OPT..."
    rm -rf "$CAELESTIA_OPT"
    mkdir -p "$CAELESTIA_OPT/bin" "$CAELESTIA_OPT/lib" "$CAELESTIA_OPT/qt6/plugins" \
             "$CAELESTIA_OPT/qt6/qml" "$CAELESTIA_OPT/python" "$NATIVE_ROOTFS/usr/bin" \
             "$NATIVE_ROOTFS/usr/lib/caelestia" "$NATIVE_ROOTFS/usr/lib/qt6/qml"

    # Extract cliphist, playerctl, python3 into temporary staging to copy cleanly
    local tmp_ext="$BUILD_DIR/caelestia-ext"
    rm -rf "$tmp_ext"
    mkdir -p "$tmp_ext"
    for pkg in \
        /var/cache/pacman/pkg/cliphist-*.pkg.tar.zst \
        "$PKG_CACHE/playerctl.pkg.tar.zst" \
        /var/cache/pacman/pkg/python-3.14*.pkg.tar.zst; do
        [[ -f "$pkg" ]] && bsdtar -xpf "$pkg" -C "$tmp_ext"
    done

    # Core binaries from host
    for bin in quickshell pipewire wireplumber jq grim slurp wl-copy wl-paste brightnessctl dbus-update-activation-environment; do
        if [[ -x "/usr/bin/$bin" ]]; then
            cp -L "/usr/bin/$bin" "$CAELESTIA_OPT/bin/$bin"
            chmod 0755 "$CAELESTIA_OPT/bin/$bin"
            copy_elf_deps "/usr/bin/$bin"
        fi
    done

    # Binaries from extracted Arch packages
    for bin in cliphist playerctl python3.14; do
        if [[ -x "$tmp_ext/usr/bin/$bin" ]]; then
            cp -L "$tmp_ext/usr/bin/$bin" "$CAELESTIA_OPT/bin/$bin"
            chmod 0755 "$CAELESTIA_OPT/bin/$bin"
            copy_elf_deps "$tmp_ext/usr/bin/$bin"
        fi
    done
    ln -sf python3.14 "$CAELESTIA_OPT/bin/python3"

    # Shared libs from caelestia-sysroot & extracted packages
    cp -a "$SYSROOT/usr/lib/"lib*.so* "$CAELESTIA_OPT/lib/" 2>/dev/null || true
    cp -a "$tmp_ext/usr/lib/"libplayerctl*.so* "$CAELESTIA_OPT/lib/" 2>/dev/null || true
    cp -a "$tmp_ext/usr/lib/"libpython3.14*.so* "$CAELESTIA_OPT/lib/" 2>/dev/null || true

    # Python 3.14 stdlib + pillow + materialyoucolor + caelestia-cli
    mkdir -p "$CAELESTIA_OPT/python/lib"
    cp -a "$tmp_ext/usr/lib/python3.14" "$CAELESTIA_OPT/python/lib/"
    cp -a "$PKG_CACHE/pydeps/"* "$CAELESTIA_OPT/python/lib/python3.14/site-packages/"
    cp -a "$SOURCES_DIR/caelestia-cli/src/caelestia" "$CAELESTIA_OPT/python/lib/python3.14/site-packages/"
    while IFS= read -r -d '' so; do
        copy_elf_deps "$so"
    done < <(find "$CAELESTIA_OPT/python/lib/python3.14/lib-dynload" "$CAELESTIA_OPT/python/lib/python3.14/site-packages/PIL" -name '*.so' -print0)

    # PipeWire & WirePlumber modules/configs
    mkdir -p "$NATIVE_ROOTFS/usr/share"
    for d in pipewire wireplumber; do
        [[ -d "/usr/share/$d" ]] && cp -a "/usr/share/$d" "$NATIVE_ROOTFS/usr/share/"
        [[ -d "/usr/lib/$d-0.3" ]] && cp -a "/usr/lib/$d-0.3" "$CAELESTIA_OPT/lib/"
        [[ -d "/usr/lib/$d-0.5" ]] && cp -a "/usr/lib/$d-0.5" "$CAELESTIA_OPT/lib/"
    done
    [[ -d "/usr/lib/spa-0.2" ]] && cp -a "/usr/lib/spa-0.2" "$CAELESTIA_OPT/lib/"

    # Qt6 plugins & QML modules
    for pdir in platforms wayland-shell-integration wayland-graphics-integration-client wayland-decoration-client imageformats iconengines sqldrivers tls multimedia; do
        if [[ -d "/usr/lib/qt6/plugins/$pdir" ]]; then
            cp -a "/usr/lib/qt6/plugins/$pdir" "$CAELESTIA_OPT/qt6/plugins/"
            for so in "$CAELESTIA_OPT/qt6/plugins/$pdir/"*.so; do
                [[ -f "$so" ]] && copy_elf_deps "$so"
            done
        fi
    done

    for qdir in QtQuick QtQml QtCore Qt5Compat Quickshell QtMultimedia QtWayland QtSvg QtNetwork QML QmlTime QtPositioning; do
        if [[ -d "/usr/lib/qt6/qml/$qdir" ]]; then
            cp -a "/usr/lib/qt6/qml/$qdir" "$CAELESTIA_OPT/qt6/qml/"
            while IFS= read -r -d '' so; do
                copy_elf_deps "$so"
            done < <(find "$CAELESTIA_OPT/qt6/qml/$qdir" -name '*.so' -print0)
        fi
    done

    # M3Shapes QML plugin
    if [[ -d "$BUILD_DIR/m3shapes-stage/usr/lib/qt6/qml/M3Shapes" ]]; then
        cp -a "$BUILD_DIR/m3shapes-stage/usr/lib/libm3shapes.so"* "$CAELESTIA_OPT/lib/" 2>/dev/null || true
        cp -a "$BUILD_DIR/m3shapes-stage/usr/lib/qt6/qml/M3Shapes" "$CAELESTIA_OPT/qt6/qml/"
        cp -a "$BUILD_DIR/m3shapes-stage/usr/lib/qt6/qml/M3Shapes" "$NATIVE_ROOTFS/usr/lib/qt6/qml/"
        while IFS= read -r -d '' so; do
            copy_elf_deps "$so"
        done < <(find "$CAELESTIA_OPT/qt6/qml/M3Shapes" -name '*.so' -print0)
    fi

    # Caelestia compiled QML plugin + version helper
    cp -a "$STAGE/usr/lib/qt6/qml/Caelestia" "$CAELESTIA_OPT/qt6/qml/"
    cp -a "$STAGE/usr/lib/qt6/qml/Caelestia" "$NATIVE_ROOTFS/usr/lib/qt6/qml/"
    while IFS= read -r -d '' so; do
        copy_elf_deps "$so"
    done < <(find "$CAELESTIA_OPT/qt6/qml/Caelestia" -name '*.so' -print0)

    if [[ -x "$STAGE/usr/lib/version" ]]; then
        cp -a "$STAGE/usr/lib/version" "$NATIVE_ROOTFS/usr/lib/caelestia/version"
        copy_elf_deps "$STAGE/usr/lib/version"
    fi

    # Second pass: resolve transitive deps of staged libs (e.g. libqalculate -> libmpfr/libgmp, libcava -> libfftw3)
    for so in "$CAELESTIA_OPT/lib/"*.so*; do
        [[ -f "$so" ]] && copy_elf_deps "$so"
    done

    # Symlink /etc/xdg/quickshell/caelestia into native rootfs & overlay
    rm -rf "$NATIVE_ROOTFS/etc/xdg/quickshell/caelestia" "$OVERLAY_DIR/etc/xdg/quickshell/caelestia"
    mkdir -p "$NATIVE_ROOTFS/etc/xdg/quickshell" "$OVERLAY_DIR/etc/xdg/quickshell"
    cp -a "$STAGE/etc/xdg/quickshell/caelestia" "$NATIVE_ROOTFS/etc/xdg/quickshell/caelestia"
    cp -a "$STAGE/etc/xdg/quickshell/caelestia" "$OVERLAY_DIR/etc/xdg/quickshell/caelestia"

    # Wrappers in /usr/bin
    make_wrapper "quickshell" "/opt/caelestia/bin/quickshell" \
        'export XDG_DATA_DIRS="/opt/pcmanfm/share:/opt/ghostty/share:${XDG_DATA_DIRS:-/usr/share}"' \
        'export __EGL_VENDOR_LIBRARY_FILENAMES="/opt/ghostty/share/glvnd/egl_vendor.d/50_mesa.json"' \
        'export LIBGL_DRIVERS_PATH="/opt/ghostty/lib/dri"' \
        'export QT_PLUGIN_PATH="/opt/caelestia/qt6/plugins"' \
        'export QML_IMPORT_PATH="/opt/caelestia/qt6/qml:/usr/lib/qt6/qml"' \
        'export CAELESTIA_LIB_DIR="/usr/lib/caelestia"'
    ln -sf quickshell "$NATIVE_ROOTFS/usr/bin/qs"

    # Expose Adwaita & hicolor index.theme under /usr/share/icons for Qt6 QIcon::fromTheme
    mkdir -p "$OVERLAY_DIR/usr/share/icons/hicolor"
    rm -f "$OVERLAY_DIR/usr/share/icons/hicolor/scalable"
    ln -snf /opt/pcmanfm/share/icons/Adwaita "$OVERLAY_DIR/usr/share/icons/Adwaita"
    [[ -f /usr/share/icons/hicolor/index.theme ]] && cp -f /usr/share/icons/hicolor/index.theme "$OVERLAY_DIR/usr/share/icons/hicolor/index.theme"

    make_wrapper "python3" "/opt/caelestia/bin/python3.14" \
        'export PYTHONHOME="/opt/caelestia/python"' \
        'export PYTHONPATH="/opt/caelestia/python/lib/python3.14:/opt/caelestia/python/lib/python3.14/lib-dynload:/opt/caelestia/python/lib/python3.14/site-packages"'

    cat <<'EOF' > "$NATIVE_ROOTFS/usr/bin/caelestia"
#!/bin/sh
exec /usr/bin/python3 -m caelestia "$@"
EOF
    chmod 0755 "$NATIVE_ROOTFS/usr/bin/caelestia"

    for bin in pipewire wireplumber; do
        if [[ -x "$CAELESTIA_OPT/bin/$bin" ]]; then
            make_wrapper "$bin" "/opt/caelestia/bin/$bin" \
                'export SPA_PLUGIN_DIR="/opt/caelestia/lib/spa-0.2"' \
                'export PIPEWIRE_MODULE_DIR="/opt/caelestia/lib/pipewire-0.3"'
        fi
    done
    for bin in jq grim slurp wl-copy wl-paste brightnessctl cliphist playerctl dbus-update-activation-environment; do
        if [[ -x "$CAELESTIA_OPT/bin/$bin" ]]; then
            make_wrapper "$bin" "/opt/caelestia/bin/$bin"
        fi
    done
    echo "[OK] Caelestia runtime bundled ($(du -sh "$CAELESTIA_OPT" | awk '{print $1}'))"
}

install_fonts_and_seed_state() {
    echo "[CAELESTIA] Installing fonts & seeding default state in $OVERLAY_DIR..."
    mkdir -p "$OVERLAY_DIR/usr/share/fonts/TTF"

    cp -f /usr/share/fonts/TTF/JetBrainsMonoNerdFont-*.ttf "$OVERLAY_DIR/usr/share/fonts/TTF/" 2>/dev/null || true
    cp -f "$PKG_CACHE/MaterialSymbolsRounded.ttf" "$OVERLAY_DIR/usr/share/fonts/TTF/"
    if [[ -d "$NATIVE_ROOTFS/usr/share/fonts/dejavu" ]]; then
        mkdir -p "$OVERLAY_DIR/usr/share/fonts/dejavu"
        cp -f "$NATIVE_ROOTFS/usr/share/fonts/dejavu/"*.ttf "$OVERLAY_DIR/usr/share/fonts/dejavu/" 2>/dev/null || true
    fi
    fc-cache -f "$OVERLAY_DIR/usr/share/fonts" 2>/dev/null || true

    for uhome in "$OVERLAY_DIR/etc/skel" "$OVERLAY_DIR/home/user"; do
        mkdir -p "$uhome/.config/quickshell" "$uhome/.config/caelestia" \
                 "$uhome/.local/state/caelestia/wallpaper"
        ln -snf /etc/xdg/quickshell/caelestia "$uhome/.config/quickshell/caelestia"

        cat <<'EOF' > "$uhome/.config/caelestia/shell.json"
{
  "bar": {
    "persistent": true
  },
  "general": {
    "apps": {
      "terminal": ["ghostty"],
      "explorer": ["pcmanfm"]
    },
    "idle": {
      "timeouts": []
    }
  },
  "session": {
    "commands": {
      "logout": ["hyprctl", "dispatch", "exit"],
      "shutdown": ["sudo", "poweroff"],
      "reboot": ["sudo", "reboot"],
      "hibernate": ["sudo", "sh", "-c", "echo mem > /sys/power/state || true"]
    }
  }
}
EOF

        printf '/usr/share/backgrounds/default.png\n' > "$uhome/.local/state/caelestia/wallpaper/path.txt"

        cat <<'EOF' > "$uhome/.local/state/caelestia/scheme.json"
{
  "name": "malik-dark",
  "flavour": "default",
  "mode": "dark",
  "variant": "tonalspot",
  "colours": {
    "background": "111318",
    "surface": "111318",
    "surfaceDim": "111318",
    "surfaceBright": "37393e",
    "surfaceContainerLowest": "0c0e13",
    "surfaceContainerLow": "191c20",
    "surfaceContainer": "1d2024",
    "surfaceContainerHigh": "282a2f",
    "surfaceContainerHighest": "33353a",
    "onSurface": "e2e2e9",
    "onSurfaceVariant": "c4c6d0",
    "outline": "8e9099",
    "outlineVariant": "44474e",
    "primary": "aac7ff",
    "onPrimary": "0a305f",
    "primaryContainer": "284777",
    "onPrimaryContainer": "d6e3ff",
    "secondary": "bec6dc",
    "onSecondary": "283141",
    "secondaryContainer": "3e4759",
    "onSecondaryContainer": "dae2f9",
    "tertiary": "ddbce0",
    "onTertiary": "3f2844",
    "tertiaryContainer": "573e5c",
    "onTertiaryContainer": "fad8fd",
    "error": "ffb4ab",
    "onError": "690005",
    "errorContainer": "93000a",
    "onErrorContainer": "ffdad6",
    "inverseSurface": "e2e2e9",
    "inverseOnSurface": "2e3036",
    "inversePrimary": "415f91",
    "shadow": "000000",
    "scrim": "000000"
  }
}
EOF
    done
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
    ensure_sources_and_pkgs
    build_caelestia_shell
    bundle_runtime
    install_fonts_and_seed_state
    sync_disk_and_iso
}

main "$@"

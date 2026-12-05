#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"
SOURCES_DIR="$DISTRO_ROOT/sources"
TOOLS_DIR="$DISTRO_ROOT/tools"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
BUILD_DIR="$DISTRO_ROOT/build/gui"
NATIVE_ROOTFS="$DISTRO_ROOT/build/rootfs-native"
OVERLAY_DIR="$DISTRO_ROOT/rootfs-overlay"
IMAGES_DIR="$DISTRO_ROOT/images"
DISK_IMG="$IMAGES_DIR/disk.img"
MNT_ROOT="$DISTRO_ROOT/build/mnt-root"
MESON_CROSS="$DISTRO_ROOT/config/meson-cross.txt"
JOBS="$(nproc)"
LOOP_DEV=""

export PATH="$TOOLS_DIR/bin:/usr/local/bin:/usr/bin:/bin"

cleanup() {
    set +e
    if mountpoint -q "$MNT_ROOT" 2>/dev/null; then
        sudo umount "$MNT_ROOT"
    fi
    if [[ -n "$LOOP_DEV" ]]; then
        sudo losetup -d "$LOOP_DEV" 2>/dev/null || true
    fi
}
trap cleanup EXIT

check_host_tools() {
    local missing=()
    for cmd in meson ninja cmake pkg-config wayland-scanner glslangValidator gperf; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done
    if ! /usr/bin/python3 -c "import mako" 2>/dev/null; then
        missing+=("python-mako")
    fi
    if [[ "${#missing[@]}" -gt 0 ]]; then
        echo "Error: Missing host GUI build tools: ${missing[*]}" >&2
        echo "Install them on Arch/Omarchy with:" >&2
        echo "  sudo pacman -S --needed meson ninja cmake python-mako gperf qemu-ui-gtk qemu-ui-opengl" >&2
        exit 1
    fi
}

generate_meson_cross() {
    mkdir -p "$(dirname "$MESON_CROSS")"
    cat <<EOF > "$MESON_CROSS"
[binaries]
c = '${TOOLS_DIR}/bin/${DISTRO_TGT}-gcc'
cpp = '${TOOLS_DIR}/bin/${DISTRO_TGT}-g++'
ar = '${TOOLS_DIR}/bin/${DISTRO_TGT}-ar'
strip = '${TOOLS_DIR}/bin/${DISTRO_TGT}-strip'
pkg-config = '${DISTRO_ROOT}/scripts/cross-pkg-config.sh'
pkgconfig = '${DISTRO_ROOT}/scripts/cross-pkg-config.sh'
wayland-scanner = '${TOOLS_DIR}/bin/wayland-scanner'

[built-in options]
c_args = ['--sysroot=${SYSROOT_DIR}', '-I${SYSROOT_DIR}/usr/include']
cpp_args = ['--sysroot=${SYSROOT_DIR}', '-I${SYSROOT_DIR}/usr/include']
c_link_args = ['--sysroot=${SYSROOT_DIR}', '-L${SYSROOT_DIR}/usr/lib', '-Wl,-rpath-link,${SYSROOT_DIR}/usr/lib']
cpp_link_args = ['--sysroot=${SYSROOT_DIR}', '-L${SYSROOT_DIR}/usr/lib', '-Wl,-rpath-link,${SYSROOT_DIR}/usr/lib']

[host_machine]
system = 'linux'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
EOF
}

fetch() {
    local name="$1" url="$2"
    local dest="$SOURCES_DIR/$name"
    if [[ ! -f "$dest" ]]; then
        echo "[DL] Downloading $name..."
        curl -fL --retry 3 -o "$dest" "$url"
    fi
}

build_autotools() {
    local pkg="$1" tarball="$2" check_file="$3"
    shift 3
    if [[ -e "$NATIVE_ROOTFS/$check_file" ]]; then
        echo "[SKIP] $pkg already installed"
        return 0
    fi
    echo "[GUI] Building $pkg (autotools)..."
    local src="$BUILD_DIR/$pkg"
    rm -rf "$src"
    mkdir -p "$src"
    tar -xf "$SOURCES_DIR/$tarball" -C "$src" --strip-components=1
    pushd "$src" >/dev/null
    PKG_CONFIG="$DISTRO_ROOT/scripts/cross-pkg-config.sh" \
    ./configure --prefix=/usr --host="$DISTRO_TGT" "$@"
    make -j"$JOBS"
    make DESTDIR="$SYSROOT_DIR" install
    make DESTDIR="$NATIVE_ROOTFS" install
    popd >/dev/null
    rm -rf "$src"
}

build_meson() {
    local pkg="$1" tarball="$2" check_file="$3"
    shift 3
    if [[ -e "$NATIVE_ROOTFS/$check_file" ]]; then
        echo "[SKIP] $pkg already installed"
        return 0
    fi
    echo "[GUI] Building $pkg (meson)..."
    local src="$BUILD_DIR/$pkg"
    rm -rf "$src"
    mkdir -p "$src"
    tar -xf "$SOURCES_DIR/$tarball" -C "$src" --strip-components=1
    pushd "$src" >/dev/null
    meson setup build --prefix=/usr --cross-file="$MESON_CROSS" --build.pkg-config-path="$TOOLS_DIR/lib/pkgconfig" "$@"
    ninja -C build -j"$JOBS"
    DESTDIR="$SYSROOT_DIR" ninja -C build install
    DESTDIR="$NATIVE_ROOTFS" ninja -C build install
    popd >/dev/null
    rm -rf "$src"
}

sync_to_disk() {
    if [[ ! -f "$DISK_IMG" ]]; then
        echo "Error: Missing $DISK_IMG" >&2
        exit 1
    fi
    LOOP_DEV="$(sudo losetup --find --show --partscan "$DISK_IMG")"
    [[ -n "$LOOP_DEV" ]] || { echo "Error: losetup failed" >&2; exit 1; }
    sudo partprobe "$LOOP_DEV" 2>/dev/null || true
    sleep 0.5
    local part_root="${LOOP_DEV}p3"
    mkdir -p "$MNT_ROOT"
    sudo mount "$part_root" "$MNT_ROOT"

    sudo rsync -a --delete \
        --exclude='/boot' --exclude='/mnt' --exclude='/dev' --exclude='/proc' --exclude='/sys' \
        "$NATIVE_ROOTFS"/ "$MNT_ROOT/"

    sudo cp "$IMAGES_DIR/bzImage" "$MNT_ROOT/boot/vmlinuz"
    sudo cp "$IMAGES_DIR/initramfs.cpio.gz" "$MNT_ROOT/boot/initramfs.cpio.gz"
    sudo chown -R 0:0 "$MNT_ROOT"
    sudo chown -R 1000:1000 "$MNT_ROOT/home/user"
    sudo chmod 0600 "$MNT_ROOT/etc/shadow"
    sudo chmod 0700 "$MNT_ROOT/root/.ssh"
    sudo chmod 0600 "$MNT_ROOT/root/.ssh/authorized_keys"
    sudo chmod 1777 "$MNT_ROOT/tmp"
    sudo chmod 4755 "$MNT_ROOT/usr/bin/passwd" "$MNT_ROOT/usr/bin/su"
    sudo ldconfig -r "$MNT_ROOT"
    sync
    echo "[OK] Synced GUI rootfs and updated bzImage onto $DISK_IMG"
}

main() {
    mkdir -p "$SOURCES_DIR" "$BUILD_DIR"
    check_host_tools
    generate_meson_cross

    # Layer 1: Device & Seat Management
    fetch "eudev-3.2.14.tar.gz"      "https://github.com/eudev-project/eudev/releases/download/v3.2.14/eudev-3.2.14.tar.gz"
    fetch "seatd-0.9.1.tar.gz"       "https://git.sr.ht/~kennylevinsen/seatd/archive/0.9.1.tar.gz"
    fetch "libevdev-1.13.3.tar.xz"   "https://www.freedesktop.org/software/libevdev/libevdev-1.13.3.tar.xz"
    fetch "mtdev-1.1.7.tar.bz2"      "https://bitmath.org/code/mtdev/mtdev-1.1.7.tar.bz2"
    fetch "libinput-1.27.0.tar.gz"   "https://gitlab.freedesktop.org/libinput/libinput/-/archive/1.27.0/libinput-1.27.0.tar.gz"
    fetch "libxkbcommon-1.7.0.tar.xz" "https://xkbcommon.org/download/libxkbcommon-1.7.0.tar.xz"

    # Layer 2: Graphics & Wayland Core
    fetch "libffi-3.4.6.tar.gz"      "https://github.com/libffi/libffi/releases/download/v3.4.6/libffi-3.4.6.tar.gz"
    fetch "expat-2.6.4.tar.xz"       "https://github.com/libexpat/libexpat/releases/download/R_2_6_4/expat-2.6.4.tar.xz"
    fetch "libxml2-2.13.5.tar.xz"    "https://download.gnome.org/sources/libxml2/2.13/libxml2-2.13.5.tar.xz"
    fetch "wayland-1.23.0.tar.xz"    "https://gitlab.freedesktop.org/wayland/wayland/-/releases/1.23.0/downloads/wayland-1.23.0.tar.xz"
    fetch "wayland-protocols-1.38.tar.xz" "https://gitlab.freedesktop.org/wayland/wayland-protocols/-/releases/1.38/downloads/wayland-protocols-1.38.tar.xz"
    fetch "libdrm-2.4.124.tar.xz"    "https://dri.freedesktop.org/libdrm/libdrm-2.4.124.tar.xz"
    fetch "mesa-24.3.1.tar.xz"       "https://archive.mesa3d.org/mesa-24.3.1.tar.xz"
    fetch "pixman-0.44.0.tar.gz"     "https://www.cairographics.org/releases/pixman-0.44.0.tar.gz"
    fetch "freetype-2.13.3.tar.xz"   "https://download.savannah.gnu.org/releases/freetype/freetype-2.13.3.tar.xz"
    fetch "fontconfig-2.15.0.tar.xz" "https://www.freedesktop.org/software/fontconfig/release/fontconfig-2.15.0.tar.xz"
    fetch "pcre2-10.44.tar.bz2"      "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.44/pcre2-10.44.tar.bz2"
    fetch "glib-2.82.4.tar.xz"       "https://download.gnome.org/sources/glib/2.82/glib-2.82.4.tar.xz"
    fetch "fribidi-1.0.16.tar.xz"    "https://github.com/fribidi/fribidi/releases/download/v1.0.16/fribidi-1.0.16.tar.xz"
    fetch "harfbuzz-10.1.0.tar.xz"   "https://github.com/harfbuzz/harfbuzz/releases/download/10.1.0/harfbuzz-10.1.0.tar.xz"
    fetch "libpng-1.6.44.tar.xz"     "https://downloads.sourceforge.net/libpng/libpng-1.6.44.tar.xz"
    fetch "cairo-1.18.2.tar.xz"      "https://www.cairographics.org/releases/cairo-1.18.2.tar.xz"
    fetch "pango-1.55.5.tar.xz"      "https://download.gnome.org/sources/pango/1.55/pango-1.55.5.tar.xz"
    fetch "libdisplay-info-0.2.0.tar.xz" "https://gitlab.freedesktop.org/emersion/libdisplay-info/-/releases/0.2.0/downloads/libdisplay-info-0.2.0.tar.xz"
    fetch "wlroots-0.18.2.tar.gz"    "https://gitlab.freedesktop.org/wlroots/wlroots/-/releases/0.18.2/downloads/wlroots-0.18.2.tar.gz"

    # Layer 3: Desktop & Apps
    fetch "labwc-0.8.2.tar.gz"       "https://github.com/labwc/labwc/archive/refs/tags/0.8.2.tar.gz"
    fetch "tllist-1.1.0.tar.gz"      "https://codeberg.org/dnkl/tllist/archive/1.1.0.tar.gz"
    fetch "fcft-3.1.8.tar.gz"        "https://codeberg.org/dnkl/fcft/archive/3.1.8.tar.gz"
    fetch "foot-1.19.0.tar.gz"       "https://codeberg.org/dnkl/foot/archive/1.19.0.tar.gz"
    fetch "dejavu-fonts-ttf-2.37.tar.bz2" "https://downloads.sourceforge.net/project/dejavu/dejavu/2.37/dejavu-fonts-ttf-2.37.tar.bz2"

    # Build Layer 1 & core libs
    build_autotools "libffi-3.4.6"   "libffi-3.4.6.tar.gz"   "usr/lib/libffi.so" --disable-static
    build_autotools "expat-2.6.4"    "expat-2.6.4.tar.xz"    "usr/lib/libexpat.so" --disable-static
    build_autotools "libxml2-2.13.5" "libxml2-2.13.5.tar.xz" "usr/lib/libxml2.so" --without-python --disable-static
    build_autotools "eudev-3.2.14"   "eudev-3.2.14.tar.gz"   "usr/sbin/udevd" --sysconfdir=/etc --sbindir=/usr/sbin --disable-manpages --disable-selinux --disable-blkid
    build_meson     "seatd-0.9.1"    "seatd-0.9.1.tar.gz"    "usr/bin/seatd-launch" -Dexamples=disabled -Dman-pages=disabled -Dlibseat-seatd=enabled -Dlibseat-builtin=enabled
    build_meson     "libevdev-1.13.3" "libevdev-1.13.3.tar.xz" "usr/lib/libevdev.so" -Dtests=disabled -Ddocumentation=disabled
    build_autotools "mtdev-1.1.7"    "mtdev-1.1.7.tar.bz2"   "usr/lib/libmtdev.so" --disable-static
    if [[ ! -x "$TOOLS_DIR/bin/wayland-scanner" ]]; then
        echo "[GUI] Building host wayland-scanner 1.23.0 into $TOOLS_DIR..."
        local wsrc="$BUILD_DIR/wayland-host-1.23.0"
        rm -rf "$wsrc" && mkdir -p "$wsrc"
        tar -xf "$SOURCES_DIR/wayland-1.23.0.tar.xz" -C "$wsrc" --strip-components=1
        pushd "$wsrc" >/dev/null
        meson setup build --prefix="$TOOLS_DIR" -Dlibraries=false -Ddocumentation=false -Dtests=false
        ninja -C build -j"$JOBS"
        ninja -C build install
        popd >/dev/null
        rm -rf "$wsrc"
    fi
    export PKG_CONFIG_PATH="${TOOLS_DIR}/lib/pkgconfig:${TOOLS_DIR}/share/pkgconfig:${PKG_CONFIG_PATH:-}"
    build_meson     "wayland-1.23.0" "wayland-1.23.0.tar.xz" "usr/lib/libwayland-server.so" -Ddocumentation=false -Dtests=false
    build_meson     "wayland-protocols-1.38" "wayland-protocols-1.38.tar.xz" "usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml" -Dtests=false
    build_meson     "libxkbcommon-1.7.0" "libxkbcommon-1.7.0.tar.xz" "usr/lib/libxkbcommon.so" -Denable-x11=false -Denable-docs=false -Denable-wayland=true
    build_meson     "libinput-1.27.0" "libinput-1.27.0.tar.gz" "usr/lib/libinput.so" -Ddebug-gui=false -Dtests=false -Ddocumentation=false -Dlibwacom=false

    # Build Layer 2
    build_meson     "libdrm-2.4.124" "libdrm-2.4.124.tar.xz" "usr/lib/libdrm.so" -Dudev=true -Dtests=false -Dman-pages=disabled
    build_meson     "mesa-24.3.1"    "mesa-24.3.1.tar.xz"    "usr/lib/libEGL.so" -Dplatforms=wayland -Dgallium-drivers=virgl,softpipe -Dvulkan-drivers= -Dgles2=enabled -Degl=enabled -Dgbm=enabled -Dglx=disabled -Dllvm=disabled
    build_meson     "pixman-0.44.0"  "pixman-0.44.0.tar.gz"  "usr/lib/libpixman-1.so" -Dtests=disabled
    build_autotools "libpng-1.6.44"  "libpng-1.6.44.tar.xz"  "usr/lib/libpng16.so" --disable-static
    build_meson     "freetype-2.13.3" "freetype-2.13.3.tar.xz" "usr/lib/libfreetype.so" -Dharfbuzz=disabled
    build_meson     "fontconfig-2.15.0" "fontconfig-2.15.0.tar.xz" "usr/lib/libfontconfig.so" -Dtests=disabled -Ddoc=disabled
    build_autotools "pcre2-10.44"    "pcre2-10.44.tar.bz2"   "usr/lib/libpcre2-8.so" --enable-unicode --disable-static
    build_meson     "glib-2.82.4"    "glib-2.82.4.tar.xz"    "usr/lib/libglib-2.0.so" -Dtests=false -Dselinux=disabled
    mkdir -p "$TOOLS_DIR/bin" "$TOOLS_DIR/lib/pkgconfig"
    cp -f "$SYSROOT_DIR/usr/bin/glib-mkenums" "$TOOLS_DIR/bin/glib-mkenums"
    chmod +x "$TOOLS_DIR/bin/glib-mkenums"
    cat <<EOF > "$TOOLS_DIR/lib/pkgconfig/glib-2.0.pc"
Name: GLib
Description: Build-machine glib-mkenums shim
Version: 2.82.4
glib_mkenums=${TOOLS_DIR}/bin/glib-mkenums
EOF
    build_meson     "fribidi-1.0.16" "fribidi-1.0.16.tar.xz" "usr/lib/libfribidi.so" -Ddocs=false -Dtests=false
    build_meson     "harfbuzz-10.1.0" "harfbuzz-10.1.0.tar.xz" "usr/lib/libharfbuzz.so" -Dtests=disabled -Ddocs=disabled -Dgobject=disabled
    build_meson     "cairo-1.18.2"   "cairo-1.18.2.tar.xz"   "usr/lib/libcairo.so" -Dtests=disabled -Dxlib=disabled -Dxcb=disabled
    build_meson     "pango-1.55.5"   "pango-1.55.5.tar.xz"   "usr/lib/libpango-1.0.so" -Ddocumentation=false -Dbuild-testsuite=false
    build_meson     "libdisplay-info-0.2.0" "libdisplay-info-0.2.0.tar.xz" "usr/lib/libdisplay-info.so"
    build_meson     "wlroots-0.18.2" "wlroots-0.18.2.tar.gz" "usr/lib/libwlroots-0.18.so" -Dbackends=drm,libinput -Dxwayland=disabled -Dexamples=false

    # Build Layer 3
    build_meson     "labwc-0.8.2"    "labwc-0.8.2.tar.gz"    "usr/bin/labwc" -Dxwayland=disabled -Dman-pages=disabled
    build_meson     "tllist-1.1.0"   "tllist-1.1.0.tar.gz"   "usr/include/tllist.h"
    build_meson     "fcft-3.1.8"     "fcft-3.1.8.tar.gz"     "usr/lib/libfcft.so" -Ddocs=disabled
    build_meson     "foot-1.19.0"    "foot-1.19.0.tar.gz"    "usr/bin/foot" -Ddocs=disabled -Dthemes=false

    if [[ ! -d "$NATIVE_ROOTFS/usr/share/fonts/dejavu" ]]; then
        echo "[GUI] Installing dejavu-fonts-ttf-2.37..."
        local fsrc="$BUILD_DIR/dejavu-fonts-ttf-2.37"
        rm -rf "$fsrc" && mkdir -p "$fsrc" "$NATIVE_ROOTFS/usr/share/fonts/dejavu"
        tar -xf "$SOURCES_DIR/dejavu-fonts-ttf-2.37.tar.bz2" -C "$fsrc" --strip-components=1
        cp "$fsrc/ttf/"*.ttf "$NATIVE_ROOTFS/usr/share/fonts/dejavu/"
        rm -rf "$fsrc"
    fi

    mkdir -p "$NATIVE_ROOTFS/usr/lib/locale"
    localedef -i C -f UTF-8 "$NATIVE_ROOTFS/usr/lib/locale/C.UTF-8" 2>/dev/null || true

    cp -a "$OVERLAY_DIR"/. "$NATIVE_ROOTFS/"

    if [[ "${1:-}" != "--no-sync" ]]; then
        sync_to_disk
        "$DISTRO_ROOT/scripts/07-build-live-iso.sh"
    fi
}

main "$@"

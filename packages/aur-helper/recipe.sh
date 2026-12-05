PKG_NAME="aur-helper"
PKG_VER="0.1.0"
PKG_DESC="Lightweight AUR helper for MALIK Linux (clones and runs makepkg -si)"
PKG_DEPS=""
PKG_LOCAL=1

build_pkg() {
    local stage="$1"
    mkdir -p "$stage/usr/bin"
    cat <<'EOF' > "$stage/usr/bin/aur"
#!/bin/sh
set -eu

if [ "$#" -lt 1 ]; then
    echo "Usage: aur <package-name> [makepkg-args...]" >&2
    exit 1
fi

if [ "$(id -u)" -eq 0 ]; then
    echo "Error: Do not run 'aur' as root; makepkg must run as a regular user." >&2
    exit 1
fi

PKG="$1"
shift
WORKDIR="/tmp/aur-${PKG}"
rm -rf "$WORKDIR"
echo "[aur] Cloning https://aur.archlinux.org/${PKG}.git..."
git clone --depth=1 "https://aur.archlinux.org/${PKG}.git" "$WORKDIR"
cd "$WORKDIR"
echo "[aur] Building and installing ${PKG} via makepkg -si..."
exec makepkg -si --noconfirm "$@"
EOF
    chmod 0755 "$stage/usr/bin/aur"
}

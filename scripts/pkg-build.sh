#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"
SOURCES_DIR="$DISTRO_ROOT/sources"
TOOLS_DIR="$DISTRO_ROOT/tools"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
WORK_DIR="$DISTRO_ROOT/build/pkg-work"
REPO_DIR="$DISTRO_ROOT/images/repo"
PACKAGES_DIR="$DISTRO_ROOT/packages"
JOBS="$(nproc)"

export PATH="$TOOLS_DIR/bin:$PATH"

mkdir -p "$SOURCES_DIR" "$WORK_DIR" "$REPO_DIR"

verify_sha256() {
    echo "$2  $1" | sha256sum -c -
}

download_file() {
    local url="$1"
    local dest="$2"
    local sha256="$3"
    if [[ -f "$dest" ]] && verify_sha256 "$dest" "$sha256" >/dev/null 2>&1; then
        return 0
    fi
    rm -f "$dest"
    echo "[DL] Downloading $(basename "$dest")..."
    curl -fL --retry 3 -o "$dest" "$url"
    verify_sha256 "$dest" "$sha256"
}

build_recipe() {
    local recipe="$1"
    (
        unset PKG_NAME PKG_VER PKG_DESC PKG_DEPS PKG_URL PKG_SHA256 PKG_TARBALL PKG_LOCAL PKG_NO_STRIP
        unset -f build_pkg build 2>/dev/null || true
        export PKG_SYSROOT="$SYSROOT_DIR"
        export BUILD_TRIPLET
        BUILD_TRIPLET="$(gcc -dumpmachine)"

        # shellcheck source=/dev/null
        source "$recipe"

        local pacman_ver="$PKG_VER"
        [[ "$pacman_ver" == *-* ]] || pacman_ver="${pacman_ver}-1"

        local stage="$WORK_DIR/${PKG_NAME}-stage"
        local pkg_src="$WORK_DIR/${PKG_NAME}-src"
        local out_tar="$REPO_DIR/${PKG_NAME}-${pacman_ver}-x86_64.pkg.tar.zst"

        rm -rf "$stage" "$pkg_src"
        mkdir -p "$stage" "$pkg_src"

        if [[ "${PKG_LOCAL:-0}" -ne 1 ]]; then
            local tarball="${PKG_TARBALL:-$(basename "$PKG_URL")}"
            local tarball_path="$SOURCES_DIR/$tarball"
            download_file "$PKG_URL" "$tarball_path" "$PKG_SHA256"
            local strip_arg="--strip-components=1"
            [[ "${PKG_NO_STRIP:-0}" -eq 1 ]] && strip_arg=""
            tar -xf "$tarball_path" -C "$pkg_src" $strip_arg
        fi

        echo "[PKG] Building ${PKG_NAME}-${PKG_VER}..."
        pushd "$pkg_src" >/dev/null
        if declare -F build_pkg >/dev/null 2>&1; then
            build_pkg "$stage"
        elif declare -F build >/dev/null 2>&1; then
            export DESTDIR="$stage"
            build
        else
            echo "Error: No build_pkg() or build() in $recipe" >&2
            exit 1
        fi
        popd >/dev/null

        local inst_size
        inst_size="$(du -sb "$stage" | awk '{print $1}')"
        {
            echo "pkgname = ${PKG_NAME}"
            echo "pkgbase = ${PKG_NAME}"
            echo "pkgver = ${pacman_ver}"
            echo "pkgdesc = ${PKG_DESC:-MALIK Linux package}"
            echo "url = https://github.com/Dijash/Linux-Project-GDG"
            echo "builddate = $(date +%s)"
            echo "packager = MALIK Linux Builder <builder@malik.local>"
            echo "size = ${inst_size}"
            echo "arch = x86_64"
            for dep in ${PKG_DEPS:-}; do
                echo "depend = ${dep}"
            done
        } > "$stage/.PKGINFO"

        echo "[PKG] Packing $out_tar..."
        (
            cd "$stage"
            shopt -s dotglob nullglob
            tar -I 'zstd -T0 -3' -cf "$out_tar" *
        )
        rm -rf "$pkg_src"
    )
}

generate_repo_db() {
    echo "[REPO] Generating pacman database $REPO_DIR/malik.db.tar.zst..."
    rm -f "$REPO_DIR"/malik.db* "$REPO_DIR"/malik.files* "$REPO_DIR/INDEX.json"
    repo-add "$REPO_DIR/malik.db.tar.zst" "$REPO_DIR"/*.pkg.tar.zst
    ls -lh "$REPO_DIR"
}

main() {
    if [[ "$#" -gt 0 ]]; then
        for pkg in "$@"; do
            build_recipe "$PACKAGES_DIR/$pkg/recipe.sh"
        done
    else
        for pkg in ncurses iputils cmatrix htop fish btop neovim aur-helper base-devel visual-studio-code-bin base-kernel base-desktop; do
            if [[ -f "$PACKAGES_DIR/$pkg/recipe.sh" ]]; then
                build_recipe "$PACKAGES_DIR/$pkg/recipe.sh"
            fi
        done
    fi
    generate_repo_db
}

main "$@"

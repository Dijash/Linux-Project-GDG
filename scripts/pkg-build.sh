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
        unset PKG_NAME PKG_VER PKG_DESC PKG_DEPS PKG_URL PKG_SHA256 PKG_TARBALL PKG_LOCAL
        unset -f build_pkg build 2>/dev/null || true
        export PKG_SYSROOT="$SYSROOT_DIR"
        export BUILD_TRIPLET
        BUILD_TRIPLET="$(gcc -dumpmachine)"

        # shellcheck source=/dev/null
        source "$recipe"

        local stage="$WORK_DIR/${PKG_NAME}-stage"
        local pkg_src="$WORK_DIR/${PKG_NAME}-src"
        local out_tar="$REPO_DIR/${PKG_NAME}-${PKG_VER}.tar.zst"

        rm -rf "$stage" "$pkg_src"
        mkdir -p "$stage" "$pkg_src"

        if [[ "${PKG_LOCAL:-0}" -ne 1 ]]; then
            local tarball="${PKG_TARBALL:-$(basename "$PKG_URL")}"
            local tarball_path="$SOURCES_DIR/$tarball"
            download_file "$PKG_URL" "$tarball_path" "$PKG_SHA256"
            tar -xf "$tarball_path" -C "$pkg_src" --strip-components=1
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

        echo "[PKG] Packing $out_tar..."
        tar -I 'zstd -T0 -3' -cf "$out_tar" -C "$stage" .
        rm -rf "$pkg_src"
    )
}

generate_index() {
    echo "[REPO] Generating $REPO_DIR/INDEX.json..."
    python3 - "$PACKAGES_DIR" "$REPO_DIR" <<'PYEOF'
import hashlib, json, os, subprocess, sys

pkgs_dir, repo_dir = sys.argv[1], sys.argv[2]
entries = []

for name in sorted(os.listdir(pkgs_dir)):
    recipe = os.path.join(pkgs_dir, name, "recipe.sh")
    if not os.path.isfile(recipe):
        continue
    out = subprocess.check_output(
        ["bash", "-c", f'source "{recipe}"; printf "%s\\n%s\\n%s\\n%s" "$PKG_NAME" "$PKG_VER" "${{PKG_DEPS[*]}}" "$PKG_DESC"'],
        text=True
    ).split("\n")
    pkg_name, pkg_ver, pkg_deps, pkg_desc = out[0], out[1], out[2], out[3]
    filename = f"{pkg_name}-{pkg_ver}.tar.zst"
    filepath = os.path.join(repo_dir, filename)
    if not os.path.isfile(filepath):
        continue
    h = hashlib.sha256()
    with open(filepath, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    entries.append({
        "name": pkg_name,
        "version": pkg_ver,
        "filename": filename,
        "sha256": h.hexdigest(),
        "depends": pkg_deps,
        "description": pkg_desc,
    })

with open(os.path.join(repo_dir, "INDEX.json"), "w") as f:
    json.dump({"packages": entries}, f, indent=2)
    f.write("\n")
print(f"[REPO] Indexed {len(entries)} packages.")
PYEOF
}

main() {
    if [[ "$#" -gt 0 ]]; then
        for pkg in "$@"; do
            build_recipe "$PACKAGES_DIR/$pkg/recipe.sh"
        done
    else
        for pkg in ncurses iputils cmatrix htop base-kernel base-desktop; do
            if [[ -f "$PACKAGES_DIR/$pkg/recipe.sh" ]]; then
                build_recipe "$PACKAGES_DIR/$pkg/recipe.sh"
            fi
        done
    fi
    generate_index
}

main "$@"

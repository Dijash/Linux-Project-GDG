#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"
DISTRO_ARCH="${DISTRO_ARCH:-x86_64}"

SOURCES_DIR="$DISTRO_ROOT/sources"
TOOLS_DIR="$DISTRO_ROOT/tools"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
PKG_WORK_ROOT="$DISTRO_ROOT/build/pkg-work"
PACKAGES_DIR="$DISTRO_ROOT/packages"
REPO_DIR="$DISTRO_ROOT/images/repo"
INDEX_FILE="$REPO_DIR/INDEX.json"
JOBS="${JOBS:-$(nproc)}"

export PATH="$TOOLS_DIR/bin:$PATH"

declare -A _VISITING=()
declare -A _BUILT_THIS_RUN=()

usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS] [PKG_NAME...]

Build community packages from packages/<pkg-name>/recipe.sh into $REPO_DIR
and update $INDEX_FILE.

Options:
  --all       Build all recipes found under packages/ (default when no PKG_NAME given)
  --force     Rebuild package even if archive already exists in $REPO_DIR
  -h, --help  Show this help message
EOF
}

require_toolchain() {
    if [[ ! -x "$TOOLS_DIR/bin/${DISTRO_TGT}-gcc" || ! -f "$SYSROOT_DIR/usr/lib/libc.so.6" ]]; then
        echo "Error: Cross-toolchain not found at $TOOLS_DIR or $SYSROOT_DIR. Run scripts/03-build-toolchain.sh first." >&2
        exit 1
    fi
    if ! command -v zstd >/dev/null 2>&1; then
        echo "Error: 'zstd' is required on the build host." >&2
        exit 1
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        echo "Error: 'python3' is required on the build host to update INDEX.json." >&2
        exit 1
    fi
}

verify_sha256() {
    local file="$1"
    local expected="$2"
    echo "${expected}  ${file}" | sha256sum -c -
}

download_file() {
    local url="$1"
    local dest="$2"
    local sha256="$3"

    if [[ -f "$dest" ]] && verify_sha256 "$dest" "$sha256" >/dev/null 2>&1; then
        echo "[OK] Verified existing $(basename "$dest")"
        return 0
    fi
    rm -f "$dest"
    echo "[DL] Downloading $(basename "$dest")..."
    curl -fL --retry 3 -o "$dest" "$url"
    verify_sha256 "$dest" "$sha256"
}

detect_build_triplet() {
    local guess
    guess="$("$TOOLS_DIR/bin/${DISTRO_TGT}-gcc" -dumpmachine 2>/dev/null || true)"
    if [[ -x /usr/share/misc/config.guess ]]; then
        /usr/share/misc/config.guess
    elif command -v gcc >/dev/null 2>&1; then
        gcc -dumpmachine
    else
        echo "${guess:-x86_64-pc-linux-gnu}"
    fi
}

update_index_json() {
    local name="$1"
    local ver="$2"
    local arch="$3"
    local filename="$4"
    local sha256="$5"
    local size="$6"
    local desc="$7"
    local deps_str="$8"

    python3 - "$INDEX_FILE" "$name" "$ver" "$arch" "$filename" "$sha256" "$size" "$desc" "$deps_str" <<'PYEOF'
import datetime
import json
import os
import sys

index_path, name, ver, arch, filename, sha256, size_str, desc, deps_str = sys.argv[1:10]
deps = [d for d in deps_str.split() if d]

data = {"schema": 1, "arch": arch, "generated_at": "", "packages": []}
if os.path.isfile(index_path):
    with open(index_path, "r", encoding="utf-8") as fh:
        try:
            loaded = json.load(fh)
            if isinstance(loaded, dict) and isinstance(loaded.get("packages"), list):
                data = loaded
        except json.JSONDecodeError:
            pass

packages = [p for p in data.get("packages", []) if p.get("name") != name]
packages.append({
    "name": name,
    "version": ver,
    "arch": arch,
    "filename": filename,
    "sha256": sha256,
    "size": int(size_str),
    "deps": deps,
    "description": desc,
})
packages.sort(key=lambda p: p["name"])

data["schema"] = 1
data["arch"] = arch
data["generated_at"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
data["packages"] = packages

tmp_path = index_path + ".tmp"
with open(tmp_path, "w", encoding="utf-8", newline="\n") as fh:
    json.dump(data, fh, indent=2)
    fh.write("\n")
os.replace(tmp_path, index_path)
PYEOF
}

collect_transitive_deps() {
    local pkg="$1"
    local out_var="$2"
    local recipe="$PACKAGES_DIR/$pkg/recipe.sh"

    if [[ ! -f "$recipe" ]]; then
        echo "Error: Dependency recipe not found: $recipe" >&2
        exit 1
    fi

    local deps_line
    deps_line="$(
        PKG_DEPS=()
        # shellcheck disable=SC1090
        source "$recipe"
        echo "${PKG_DEPS[*]:-}"
    )"

    local dep
    for dep in $deps_line; do
        collect_transitive_deps "$dep" "$out_var"
        local current
        eval "current=\"\${$out_var[*]:-}\""
        if [[ " $current " != *" $dep "* ]]; then
            eval "$out_var+=(\"$dep\")"
        fi
    done
}

build_package() {
    local pkg="$1"
    local force="${2:-0}"
    local recipe="$PACKAGES_DIR/$pkg/recipe.sh"

    if [[ ! -f "$recipe" ]]; then
        echo "Error: Recipe not found: $recipe" >&2
        exit 1
    fi

    if [[ -n "${_BUILT_THIS_RUN[$pkg]:-}" ]]; then
        return 0
    fi
    if [[ -n "${_VISITING[$pkg]:-}" ]]; then
        echo "Error: Dependency cycle detected involving '$pkg'." >&2
        exit 1
    fi
    _VISITING[$pkg]=1

    # Load recipe metadata cleanly in current sub-scope
    local PKG_NAME="" PKG_VER="" PKG_URL="" PKG_SHA256="" PKG_DESC=""
    local PKG_DEPS=()
    unset -f build 2>/dev/null || true
    # shellcheck disable=SC1090
    source "$recipe"

    if [[ -z "$PKG_NAME" || -z "$PKG_VER" || -z "$PKG_URL" || -z "$PKG_SHA256" ]]; then
        echo "Error: $recipe must define PKG_NAME, PKG_VER, PKG_URL, and PKG_SHA256." >&2
        exit 1
    fi
    if ! declare -f build >/dev/null 2>&1; then
        echo "Error: $recipe must define a build() function." >&2
        exit 1
    fi

    local deps=()
    read -ra deps <<< "${PKG_DEPS[*]:-}"

    # Build dependencies first
    local dep
    for dep in "${deps[@]}"; do
        build_package "$dep" "$force"
    done

    local pkg_filename="${PKG_NAME}-${PKG_VER}-${DISTRO_ARCH}.tar.zst"
    local pkg_archive="$REPO_DIR/$pkg_filename"

    if [[ "$force" -eq 0 && -f "$pkg_archive" ]]; then
        echo "[SKIP] $pkg_filename already built (use --force to rebuild)"
        local existing_sha existing_size
        existing_sha="$(sha256sum "$pkg_archive" | awk '{print $1}')"
        existing_size="$(stat -c '%s' "$pkg_archive")"
        update_index_json "$PKG_NAME" "$PKG_VER" "$DISTRO_ARCH" "$pkg_filename" "$existing_sha" "$existing_size" "${PKG_DESC:-$PKG_NAME}" "${deps[*]:-}"
        unset "_VISITING[$pkg]"
        _BUILT_THIS_RUN[$pkg]=1
        return 0
    fi

    echo "[PKG] Building ${PKG_NAME}-${PKG_VER}..."
    local tarball_name
    tarball_name="$(basename "${PKG_URL%%\?*}")"
    local src_tarball="$SOURCES_DIR/$tarball_name"
    download_file "$PKG_URL" "$src_tarball" "$PKG_SHA256"

    local work_dir="$PKG_WORK_ROOT/${PKG_NAME}-${PKG_VER}"
    local src_parent="$work_dir/src"
    local pkg_sysroot="$work_dir/sysroot"
    local destdir="$work_dir/destdir"
    rm -rf "$work_dir"
    mkdir -p "$src_parent" "$pkg_sysroot" "$destdir"

    # Stage isolated sysroot with base sysroot + transitive dependencies
    cp -al "$SYSROOT_DIR"/. "$pkg_sysroot/" 2>/dev/null || cp -a "$SYSROOT_DIR"/. "$pkg_sysroot/"

    local all_deps=()
    collect_transitive_deps "$pkg" all_deps
    for dep in "${all_deps[@]}"; do
        local dep_recipe="$PACKAGES_DIR/$dep/recipe.sh"
        local dep_name dep_ver dep_archive
        dep_name="$(PKG_NAME=""; source "$dep_recipe"; echo "$PKG_NAME")"
        dep_ver="$(PKG_VER=""; source "$dep_recipe"; echo "$PKG_VER")"
        dep_archive="$REPO_DIR/${dep_name}-${dep_ver}-${DISTRO_ARCH}.tar.zst"
        if [[ ! -f "$dep_archive" ]]; then
            echo "Error: Missing built dependency archive $dep_archive" >&2
            exit 1
        fi
        echo "[SYSROOT] Staging dependency ${dep_name}-${dep_ver} into isolated sysroot..."
        tar -I zstd -xf "$dep_archive" -C "$pkg_sysroot"
    done

    echo "[EXTRACT] Extracting $tarball_name..."
    tar -xf "$src_tarball" -C "$src_parent"
    local src_dir
    src_dir="$(find "$src_parent" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    if [[ -z "$src_dir" || ! -d "$src_dir" ]]; then
        src_dir="$src_parent"
    fi

    local build_triplet
    build_triplet="$(detect_build_triplet)"

    (
        export DISTRO_ROOT DISTRO_TGT DISTRO_ARCH JOBS
        export BUILD_TRIPLET="$build_triplet"
        export PKG_NAME PKG_VER DESTDIR="$destdir" PKG_SYSROOT="$pkg_sysroot" SRC_DIR="$src_dir"
        export CC="${DISTRO_TGT}-gcc --sysroot=${pkg_sysroot}"
        export CXX="${DISTRO_TGT}-g++ --sysroot=${pkg_sysroot}"
        export AR="${DISTRO_TGT}-ar"
        export AS="${DISTRO_TGT}-as"
        export LD="${DISTRO_TGT}-ld --sysroot=${pkg_sysroot}"
        export NM="${DISTRO_TGT}-nm"
        export RANLIB="${DISTRO_TGT}-ranlib"
        export STRIP="${DISTRO_TGT}-strip"
        export CPPFLAGS="-I${pkg_sysroot}/usr/include"
        export CFLAGS="-O2"
        export CXXFLAGS="-O2"
        export LDFLAGS="-L${pkg_sysroot}/usr/lib -Wl,-rpath-link,${pkg_sysroot}/usr/lib"
        export PKG_CONFIG_DIR=""
        export PKG_CONFIG_LIBDIR="${pkg_sysroot}/usr/lib/pkgconfig:${pkg_sysroot}/usr/share/pkgconfig"
        export PKG_CONFIG_SYSROOT_DIR="${pkg_sysroot}"

        cd "$src_dir"
        build
    )

    # Remove libtool .la files with build paths and strip ELF binaries cleanly
    find "$destdir" -type f -name '*.la' -delete 2>/dev/null || true
    if command -v "${DISTRO_TGT}-strip" >/dev/null 2>&1; then
        find "$destdir" -type f \( -perm -0100 -o -name '*.so*' \) -print0 2>/dev/null | while IFS= read -r -d '' bin; do
            "${DISTRO_TGT}-strip" --strip-unneeded "$bin" 2>/dev/null || true
        done
    fi

    echo "[PACK] Creating $pkg_archive..."
    local tmp_archive="${pkg_archive}.tmp"
    tar -I 'zstd -T0 -3' -cf "$tmp_archive" -C "$destdir" .
    mv -f "$tmp_archive" "$pkg_archive"

    local pkg_sha pkg_size
    pkg_sha="$(sha256sum "$pkg_archive" | awk '{print $1}')"
    pkg_size="$(stat -c '%s' "$pkg_archive")"
    update_index_json "$PKG_NAME" "$PKG_VER" "$DISTRO_ARCH" "$pkg_filename" "$pkg_sha" "$pkg_size" "${PKG_DESC:-$PKG_NAME}" "${deps[*]:-}"

    rm -rf "$work_dir"
    unset "_VISITING[$pkg]"
    _BUILT_THIS_RUN[$pkg]=1
    echo "[OK] Built $pkg_filename (sha256: $pkg_sha)"
}

main() {
    local force=0
    local build_all=0
    local targets=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --all)
                build_all=1
                shift
                ;;
            --force)
                force=1
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            -*)
                echo "Error: Unknown option: $1" >&2
                usage >&2
                exit 1
                ;;
            *)
                targets+=("$1")
                shift
                ;;
        esac
    done

    mkdir -p "$SOURCES_DIR" "$PKG_WORK_ROOT" "$REPO_DIR"
    require_toolchain

    if [[ "$build_all" -eq 1 || "${#targets[@]}" -eq 0 ]]; then
        local recipe
        for recipe in "$PACKAGES_DIR"/*/recipe.sh; do
            [[ -f "$recipe" ]] || continue
            targets+=("$(basename "$(dirname "$recipe")")")
        done
    fi

    if [[ "${#targets[@]}" -eq 0 ]]; then
        echo "No package recipes found in $PACKAGES_DIR." >&2
        exit 1
    fi

    local pkg
    for pkg in "${targets[@]}"; do
        build_package "$pkg" "$force"
    done

    echo "[OK] Repository index updated: $INDEX_FILE"
}

main "$@"

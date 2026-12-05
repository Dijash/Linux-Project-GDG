#!/usr/bin/env bash
set -euo pipefail

DISTRO_ROOT="${DISTRO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DISTRO_TGT="${DISTRO_TGT:-x86_64-custom-linux-gnu}"

SOURCES_DIR="$DISTRO_ROOT/sources"
TOOLS_DIR="$DISTRO_ROOT/tools"
SYSROOT_DIR="$DISTRO_ROOT/build/sysroot"
BUILD_DIR="$DISTRO_ROOT/build/pkgmgr"
NATIVE_ROOTFS="$DISTRO_ROOT/build/rootfs-native"
OVERLAY_DIR="$DISTRO_ROOT/rootfs-overlay"
IMAGES_DIR="$DISTRO_ROOT/images"
DISK_IMG="$IMAGES_DIR/disk.img"
MNT_ROOT="$DISTRO_ROOT/build/mnt-root"
JOBS="${JOBS:-$(nproc)}"
LOOP_DEV=""

ZSTD_VER="${ZSTD_VER:-1.5.7}"
ZSTD_URL="https://github.com/facebook/zstd/releases/download/v${ZSTD_VER}/zstd-${ZSTD_VER}.tar.gz"
ZSTD_SHA256="eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3"

export PATH="$TOOLS_DIR/bin:$PATH"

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

require_prerequisites() {
    if [[ ! -d "$NATIVE_ROOTFS/usr" ]]; then
        echo "Error: Missing $NATIVE_ROOTFS. Run Phase 3/4 userspace build first." >&2
        exit 1
    fi
    if [[ ! -x "$TOOLS_DIR/bin/${DISTRO_TGT}-gcc" || ! -f "$SYSROOT_DIR/usr/lib/libc.so.6" ]]; then
        echo "Error: Cross-toolchain not found at $TOOLS_DIR or $SYSROOT_DIR." >&2
        exit 1
    fi
    if [[ ! -f "$DISK_IMG" ]]; then
        echo "Error: Missing $DISK_IMG." >&2
        exit 1
    fi
}

verify_sha256() {
    echo "$2  $1" | sha256sum -c -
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

install_zstd_target() {
    if [[ -x "$NATIVE_ROOTFS/usr/bin/zstd" ]]; then
        echo "[SKIP] Target zstd already installed in $NATIVE_ROOTFS"
        return 0
    fi

    echo "[PKGMGR] Cross-compiling zstd-${ZSTD_VER} for target rootfs..."
    mkdir -p "$SOURCES_DIR" "$BUILD_DIR"
    local tarball="$SOURCES_DIR/zstd-${ZSTD_VER}.tar.gz"
    download_file "$ZSTD_URL" "$tarball" "$ZSTD_SHA256"

    local src="$BUILD_DIR/zstd-${ZSTD_VER}"
    rm -rf "$src"
    tar -xf "$tarball" -C "$BUILD_DIR"

    pushd "$src" >/dev/null
    make -j"$JOBS" \
        CC="${DISTRO_TGT}-gcc --sysroot=${SYSROOT_DIR}" \
        AR="${DISTRO_TGT}-ar" \
        RANLIB="${DISTRO_TGT}-ranlib" \
        PREFIX=/usr \
        LIBDIR=/usr/lib \
        HAVE_ZLIB=0 \
        HAVE_LZMA=0 \
        HAVE_LZ4=0 \
        ZSTD_LEGACY_SUPPORT=0
    make \
        PREFIX=/usr \
        LIBDIR=/usr/lib \
        DESTDIR="$NATIVE_ROOTFS" \
        install
    popd >/dev/null

    rm -rf "$src"
    echo "[OK] Installed zstd into $NATIVE_ROOTFS/usr/bin/zstd"
}

install_gpkg_cli() {
    echo "[PKGMGR] Installing /usr/bin/gpkg and /var/lib/gpkg/db into $NATIVE_ROOTFS..."
    mkdir -p \
        "$NATIVE_ROOTFS/usr/bin" \
        "$NATIVE_ROOTFS/etc/gpkg" \
        "$NATIVE_ROOTFS/var/lib/gpkg/db/installed" \
        "$NATIVE_ROOTFS/var/lib/gpkg/db/cache/packages"

    cat <<'EOF' > "$NATIVE_ROOTFS/usr/bin/gpkg"
#!/bin/sh
set -eu

GPKG_ROOT="${GPKG_ROOT:-}"
GPKG_CONF="${GPKG_CONF:-${GPKG_ROOT}/etc/gpkg/repos.conf}"
GPKG_DB="${GPKG_DB:-${GPKG_ROOT}/var/lib/gpkg/db}"
GPKG_INSTALLED="${GPKG_DB}/installed"
GPKG_CACHE="${GPKG_DB}/cache"
GPKG_PKG_CACHE="${GPKG_CACHE}/packages"
GPKG_INDEX="${GPKG_CACHE}/INDEX.json"

usage() {
    cat <<USAGE
gpkg - lightweight package manager for Custom x86_64 Linux

Usage:
  gpkg update
  gpkg search [query]
  gpkg list [-a|--available]
  gpkg install [--reinstall] <pkg>...
  gpkg remove [--force] <pkg>...
  gpkg help

Environment:
  GPKG_REPO   Override repository base URL (default from /etc/gpkg/repos.conf)
  GPKG_ROOT   Operate on an alternate root directory
USAGE
}

die() {
    printf 'gpkg: error: %s\n' "$*" >&2
    exit 1
}

init_dirs() {
    mkdir -p "$GPKG_INSTALLED" "$GPKG_PKG_CACHE"
}

get_repo_urls() {
    if [ -n "${GPKG_REPO:-}" ]; then
        printf '%s\n' "$GPKG_REPO"
        return 0
    fi
    if [ ! -f "$GPKG_CONF" ]; then
        die "repository config not found: $GPKG_CONF"
    fi
    awk '
        /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
        {
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", $0)
            sub(/\/+$/, "", $0)
            print $0
        }
    ' "$GPKG_CONF"
}

fetch_url() {
    url="$1"
    dest="$2"
    tmp="${dest}.tmp.$$"
    rm -f "$tmp"

    if command -v curl >/dev/null 2>&1; then
        curl -fLsS --connect-timeout 10 --retry 2 -o "$tmp" "$url" || { rm -f "$tmp"; return 1; }
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 15 -O "$tmp" "$url" || { rm -f "$tmp"; return 1; }
    elif command -v busybox >/dev/null 2>&1; then
        busybox wget -q -O "$tmp" "$url" || { rm -f "$tmp"; return 1; }
    else
        die "no HTTP client found (need curl, wget, or busybox wget)"
    fi

    mv -f "$tmp" "$dest"
}

parse_index() {
    [ -f "$GPKG_INDEX" ] || die "package index not found; run 'gpkg update' first"
    awk '
        BEGIN { in_packages = 0; in_obj = 0; in_deps = 0 }
        /"packages"[[:space:]]*:[[:space:]]*\[/ { in_packages = 1; next }
        in_packages && /^[[:space:]]*\]/ { in_packages = 0; next }
        in_packages && /^[[:space:]]*\{/ {
            in_obj = 1
            name = ""; ver = ""; arch = ""; file = ""; sha = ""; size = ""; deps = ""; desc = ""
            next
        }
        in_obj && /^[[:space:]]*\}/ {
            if (name != "") {
                printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", name, ver, arch, file, sha, size, deps, desc
            }
            in_obj = 0
            in_deps = 0
            next
        }
        in_obj && in_deps {
            line = $0
            if (line ~ /\]/) {
                sub(/\].*/, "", line)
                in_deps = 0
            }
            while (match(line, /"[^"]+"/)) {
                d = substr(line, RSTART + 1, RLENGTH - 2)
                deps = (deps == "" ? d : deps " " d)
                line = substr(line, RSTART + RLENGTH)
            }
            next
        }
        in_obj && /"deps"[[:space:]]*:/ {
            line = $0
            sub(/.*"deps"[[:space:]]*:[[:space:]]*\[/, "", line)
            if (line ~ /\]/) {
                sub(/\].*/, "", line)
            } else {
                in_deps = 1
            }
            while (match(line, /"[^"]+"/)) {
                d = substr(line, RSTART + 1, RLENGTH - 2)
                deps = (deps == "" ? d : deps " " d)
                line = substr(line, RSTART + RLENGTH)
            }
            next
        }
        in_obj {
            if (match($0, /"name"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
                s = substr($0, RSTART, RLENGTH); sub(/^"name"[[:space:]]*:[[:space:]]*"/, "", s); sub(/"$/, "", s); name = s
            } else if (match($0, /"version"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
                s = substr($0, RSTART, RLENGTH); sub(/^"version"[[:space:]]*:[[:space:]]*"/, "", s); sub(/"$/, "", s); ver = s
            } else if (match($0, /"arch"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
                s = substr($0, RSTART, RLENGTH); sub(/^"arch"[[:space:]]*:[[:space:]]*"/, "", s); sub(/"$/, "", s); arch = s
            } else if (match($0, /"filename"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
                s = substr($0, RSTART, RLENGTH); sub(/^"filename"[[:space:]]*:[[:space:]]*"/, "", s); sub(/"$/, "", s); file = s
            } else if (match($0, /"sha256"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
                s = substr($0, RSTART, RLENGTH); sub(/^"sha256"[[:space:]]*:[[:space:]]*"/, "", s); sub(/"$/, "", s); sha = s
            } else if (match($0, /"description"[[:space:]]*:[[:space:]]*"[^"]*"/)) {
                s = substr($0, RSTART, RLENGTH); sub(/^"description"[[:space:]]*:[[:space:]]*"/, "", s); sub(/"$/, "", s); desc = s
            } else if (match($0, /"size"[[:space:]]*:[[:space:]]*[0-9]+/)) {
                s = substr($0, RSTART, RLENGTH); sub(/^"size"[[:space:]]*:[[:space:]]*/, "", s); size = s
            }
        }
    ' "$GPKG_INDEX"
}

lookup_pkg() {
    target="$1"
    parse_index | awk -F'\t' -v t="$target" '$1 == t { print; found=1; exit } END { if (!found) exit 1 }'
}

is_installed() {
    [ -f "$GPKG_INSTALLED/$1/meta" ]
}

installed_version() {
    awk -F= '$1 == "VERSION" { print substr($0, 9); exit }' "$GPKG_INSTALLED/$1/meta"
}

cmd_update() {
    init_dirs
    repos="$(get_repo_urls)"
    [ -n "$repos" ] || die "no repositories configured in $GPKG_CONF"

    fetched=0
    for repo in $repos; do
        printf 'Fetching %s/INDEX.json...\n' "$repo"
        if fetch_url "${repo}/INDEX.json" "$GPKG_INDEX"; then
            fetched=1
            break
        fi
    done
    [ "$fetched" -eq 1 ] || die "failed to fetch INDEX.json from any configured repository"

    count="$(parse_index | wc -l | tr -d ' ')"
    printf 'Updated package index (%s packages available).\n' "$count"
}

cmd_search() {
    init_dirs
    query="${1:-}"
    [ -f "$GPKG_INDEX" ] || cmd_update

    parse_index | awk -F'\t' -v q="$query" -v inst_dir="$GPKG_INSTALLED" '
        BEGIN { ql = tolower(q); found = 0 }
        {
            name = $1; ver = $2; desc = $8
            if (ql == "" || index(tolower(name), ql) > 0 || index(tolower(desc), ql) > 0) {
                cmd = "test -f \"" inst_dir "/" name "/meta\""
                status = (system(cmd) == 0) ? " [installed]" : ""
                printf "%-18s %-12s %s%s\n", name, ver, desc, status
                found++
            }
        }
        END {
            if (found == 0) {
                print "No matching packages found."
            }
        }
    '
}

cmd_list() {
    init_dirs
    if [ "${1:-}" = "-a" ] || [ "${1:-}" = "--available" ]; then
        cmd_search ""
        return 0
    fi

    found=0
    for meta in "$GPKG_INSTALLED"/*/meta; do
        [ -f "$meta" ] || continue
        found=1
        name="$(awk -F= '$1=="NAME"{print substr($0,6); exit}' "$meta")"
        ver="$(awk -F= '$1=="VERSION"{print substr($0,9); exit}' "$meta")"
        desc="$(awk -F= '$1=="DESCRIPTION"{print substr($0,13); exit}' "$meta")"
        printf '%-18s %-12s %s\n' "$name" "$ver" "$desc"
    done
    if [ "$found" -eq 0 ]; then
        printf 'No packages installed.\n'
    fi
}

resolve_install_order() {
    pkg="$1"
    visiting_list="$2"
    resolved_list="$3"

    case " $resolved_list " in
        *" $pkg "*) printf '%s\n' "$resolved_list"; return 0 ;;
    esac
    case " $visiting_list " in
        *" $pkg "*) die "dependency cycle detected at '$pkg'" ;;
    esac

    row="$(lookup_pkg "$pkg")" || die "package '$pkg' not found in index"
    deps="$(printf '%s\n' "$row" | awk -F'\t' '{print $7}')"

    next_visiting="$visiting_list $pkg"
    for dep in $deps; do
        resolved_list="$(resolve_install_order "$dep" "$next_visiting" "$resolved_list")"
    done

    case " $resolved_list " in
        *" $pkg "*) ;;
        *) resolved_list="${resolved_list}${resolved_list:+ }$pkg" ;;
    esac
    printf '%s\n' "$resolved_list"
}

verify_sha256() {
    file="$1"
    expected="$2"
    actual="$(sha256sum "$file" | awk '{print $1}')"
    [ "$actual" = "$expected" ]
}

install_one() {
    pkg="$1"
    reinstall="$2"

    row="$(lookup_pkg "$pkg")" || die "package '$pkg' not found in index"
    ver="$(printf '%s\n' "$row" | awk -F'\t' '{print $2}')"
    arch="$(printf '%s\n' "$row" | awk -F'\t' '{print $3}')"
    filename="$(printf '%s\n' "$row" | awk -F'\t' '{print $4}')"
    sha256="$(printf '%s\n' "$row" | awk -F'\t' '{print $5}')"
    deps="$(printf '%s\n' "$row" | awk -F'\t' '{print $7}')"
    desc="$(printf '%s\n' "$row" | awk -F'\t' '{print $8}')"

    if is_installed "$pkg" && [ "$reinstall" -eq 0 ]; then
        cur_ver="$(installed_version "$pkg")"
        if [ "$cur_ver" = "$ver" ]; then
            printf 'Package %s (%s) is already installed.\n' "$pkg" "$ver"
            return 0
        fi
    fi

    archive="${GPKG_PKG_CACHE}/${filename}"
    need_dl=1
    if [ -f "$archive" ] && verify_sha256 "$archive" "$sha256"; then
        need_dl=0
    fi

    if [ "$need_dl" -eq 1 ]; then
        rm -f "$archive"
        repos="$(get_repo_urls)"
        dl_ok=0
        for repo in $repos; do
            printf 'Downloading %s...\n' "$filename"
            if fetch_url "${repo}/${filename}" "$archive"; then
                dl_ok=1
                break
            fi
        done
        [ "$dl_ok" -eq 1 ] || die "failed to download ${filename}"
    fi

    if ! verify_sha256 "$archive" "$sha256"; then
        rm -f "$archive"
        die "SHA256 verification failed for ${filename}"
    fi
    printf 'Verified %s (sha256 OK)\n' "$filename"

    command -v zstd >/dev/null 2>&1 || die "'zstd' is required to unpack ${filename}"
    command -v tar >/dev/null 2>&1 || die "'tar' is required to unpack ${filename}"

    target_root="${GPKG_ROOT:-/}"
    manifest_tmp="${GPKG_CACHE}/manifest.$$"
    zstd -d -c "$archive" | tar -tf - | sed 's|^\./||' | grep -v '^$' | grep -v '^\.$' > "$manifest_tmp"

    printf 'Installing %s (%s)...\n' "$pkg" "$ver"
    zstd -d -c "$archive" | tar -C "$target_root" -xpf -

    pkg_db="$GPKG_INSTALLED/$pkg"
    mkdir -p "$pkg_db"
    : > "$pkg_db/files"
    : > "$pkg_db/dirs"
    while IFS= read -r entry; do
        case "$entry" in
            */)
                printf '%s\n' "${entry%/}" >> "$pkg_db/dirs"
                ;;
            *)
                if [ -d "${target_root%/}/$entry" ] && [ ! -L "${target_root%/}/$entry" ]; then
                    printf '%s\n' "$entry" >> "$pkg_db/dirs"
                else
                    printf '%s\n' "$entry" >> "$pkg_db/files"
                fi
                ;;
        esac
    done < "$manifest_tmp"
    rm -f "$manifest_tmp"

    sort -ru "$pkg_db/dirs" -o "$pkg_db/dirs" 2>/dev/null || true
    sort -u "$pkg_db/files" -o "$pkg_db/files" 2>/dev/null || true

    cat <<META > "$pkg_db/meta"
NAME=${pkg}
VERSION=${ver}
ARCH=${arch}
SHA256=${sha256}
DEPS=${deps}
DESCRIPTION=${desc}
INSTALLED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)
META

    if grep -q '\.so' "$pkg_db/files" 2>/dev/null && command -v ldconfig >/dev/null 2>&1; then
        if [ -n "$GPKG_ROOT" ]; then
            ldconfig -r "$GPKG_ROOT" 2>/dev/null || true
        else
            ldconfig 2>/dev/null || true
        fi
    fi

    printf 'Installed %s (%s).\n' "$pkg" "$ver"
}

cmd_install() {
    init_dirs
    reinstall=0
    pkgs=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --reinstall) reinstall=1; shift ;;
            -*) die "unknown install option: $1" ;;
            *) pkgs="${pkgs}${pkgs:+ }$1"; shift ;;
        esac
    done
    [ -n "$pkgs" ] || die "usage: gpkg install [--reinstall] <pkg>..."
    [ -f "$GPKG_INDEX" ] || cmd_update

    order=""
    for p in $pkgs; do
        order="$(resolve_install_order "$p" "" "$order")"
    done

    for p in $order; do
        install_one "$p" "$reinstall"
    done
}

is_file_owned_by_other() {
    rel_path="$1"
    skip_pkg="$2"
    for f in "$GPKG_INSTALLED"/*/files; do
        [ -f "$f" ] || continue
        owner="$(basename "$(dirname "$f")")"
        [ "$owner" = "$skip_pkg" ] && continue
        if grep -Fxq "$rel_path" "$f"; then
            return 0
        fi
    done
    return 1
}

check_reverse_deps() {
    target="$1"
    for meta in "$GPKG_INSTALLED"/*/meta; do
        [ -f "$meta" ] || continue
        owner="$(basename "$(dirname "$meta")")"
        [ "$owner" = "$target" ] && continue
        deps="$(awk -F= '$1=="DEPS"{print substr($0,6); exit}' "$meta")"
        for d in $deps; do
            if [ "$d" = "$target" ]; then
                printf '%s\n' "$owner"
                break
            fi
        done
    done
}

cmd_remove() {
    init_dirs
    force=0
    pkgs=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --force) force=1; shift ;;
            -*) die "unknown remove option: $1" ;;
            *) pkgs="${pkgs}${pkgs:+ }$1"; shift ;;
        esac
    done
    [ -n "$pkgs" ] || die "usage: gpkg remove [--force] <pkg>..."

    target_root="${GPKG_ROOT:-/}"
    for pkg in $pkgs; do
        is_installed "$pkg" || die "package '$pkg' is not installed"
        if [ "$force" -eq 0 ]; then
            rdeps="$(check_reverse_deps "$pkg" | tr '\n' ' ' | sed 's/[[:space:]]*$//')"
            if [ -n "$rdeps" ]; then
                die "cannot remove '$pkg'; required by: $rdeps (use --force to override)"
            fi
        fi

        pkg_db="$GPKG_INSTALLED/$pkg"
        if [ -f "$pkg_db/files" ]; then
            while IFS= read -r rel; do
                [ -n "$rel" ] || continue
                if ! is_file_owned_by_other "$rel" "$pkg"; then
                    rm -f "${target_root%/}/$rel"
                fi
            done < "$pkg_db/files"
        fi

        if [ -f "$pkg_db/dirs" ]; then
            while IFS= read -r d; do
                [ -n "$d" ] || continue
                case "$d" in
                    usr|usr/bin|usr/lib|usr/sbin|usr/include|usr/share|etc|var) continue ;;
                esac
                rmdir "${target_root%/}/$d" 2>/dev/null || true
            done < "$pkg_db/dirs"
        fi

        rm -rf "$pkg_db"
        if command -v ldconfig >/dev/null 2>&1; then
            if [ -n "$GPKG_ROOT" ]; then
                ldconfig -r "$GPKG_ROOT" 2>/dev/null || true
            else
                ldconfig 2>/dev/null || true
            fi
        fi
        printf 'Removed %s.\n' "$pkg"
    done
}

main() {
    [ $# -gt 0 ] || { usage; exit 1; }
    cmd="$1"
    shift
    case "$cmd" in
        update)  cmd_update "$@" ;;
        search)  cmd_search "$@" ;;
        list)    cmd_list "$@" ;;
        install) cmd_install "$@" ;;
        remove)  cmd_remove "$@" ;;
        help|-h|--help) usage ;;
        *) die "unknown command '$cmd' (run 'gpkg help')" ;;
    esac
}

main "$@"
EOF

    chmod 0755 "$NATIVE_ROOTFS/usr/bin/gpkg"
    echo "[OK] Installed $NATIVE_ROOTFS/usr/bin/gpkg"
}

sync_overlay_repo_config() {
    mkdir -p "$OVERLAY_DIR/etc/gpkg"
    if [[ ! -f "$OVERLAY_DIR/etc/gpkg/repos.conf" ]]; then
        cat <<'EOF' > "$OVERLAY_DIR/etc/gpkg/repos.conf"
# Default gpkg package repositories
# QEMU user-mode networking maps host 127.0.0.1 -> guest 10.0.2.2
http://10.0.2.2:8000
EOF
    fi
    cp -a "$OVERLAY_DIR/etc/gpkg" "$NATIVE_ROOTFS/etc/"
    echo "[OK] Synced repo config into $NATIVE_ROOTFS/etc/gpkg/repos.conf"
}

sync_to_disk() {
    echo "[DISK] Attaching $DISK_IMG via losetup..."
    LOOP_DEV="$(sudo losetup --find --show --partscan "$DISK_IMG")"
    if [[ -z "$LOOP_DEV" ]]; then
        echo "Error: losetup failed to attach $DISK_IMG" >&2
        exit 1
    fi
    sudo partprobe "$LOOP_DEV" 2>/dev/null || true
    sleep 0.5

    local part_root="${LOOP_DEV}p3"
    if [[ ! -b "$part_root" ]]; then
        echo "Error: Root partition $part_root not found." >&2
        exit 1
    fi

    mkdir -p "$MNT_ROOT"
    sudo mount "$part_root" "$MNT_ROOT"

    echo "[SYNC] Installing gpkg, zstd, and repo config onto $part_root..."
    sudo mkdir -p \
        "$MNT_ROOT/usr/bin" \
        "$MNT_ROOT/usr/lib" \
        "$MNT_ROOT/etc/gpkg" \
        "$MNT_ROOT/var/lib/gpkg/db/installed" \
        "$MNT_ROOT/var/lib/gpkg/db/cache/packages"

    sudo cp -a "$NATIVE_ROOTFS/usr/bin/gpkg" "$MNT_ROOT/usr/bin/gpkg"
    sudo chmod 0755 "$MNT_ROOT/usr/bin/gpkg"

    if [[ -x "$NATIVE_ROOTFS/usr/bin/zstd" ]]; then
        sudo cp -a "$NATIVE_ROOTFS/usr/bin/zstd" "$MNT_ROOT/usr/bin/zstd"
    fi
    if compgen -G "$NATIVE_ROOTFS/usr/lib/libzstd.so*" >/dev/null; then
        sudo cp -a "$NATIVE_ROOTFS"/usr/lib/libzstd.so* "$MNT_ROOT/usr/lib/"
    fi

    sudo cp -a "$OVERLAY_DIR/etc/gpkg/repos.conf" "$MNT_ROOT/etc/gpkg/repos.conf"
    sudo ldconfig -r "$MNT_ROOT" 2>/dev/null || true
    sync
    echo "[OK] Package manager and repo config synced to $DISK_IMG"
}

main() {
    require_prerequisites
    install_zstd_target
    install_gpkg_cli
    sync_overlay_repo_config
    sync_to_disk
}

main "$@"

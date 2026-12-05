# Community Packages

Each directory under `packages/<pkg-name>/` contains a declarative `recipe.sh` used by `scripts/pkg-build.sh` to cross-compile the software for `x86_64-custom-linux-gnu` and publish `<pkg-name>-<ver>-x86_64.tar.zst` to `images/repo/`.

## Recipe Format

Create `packages/<pkg-name>/recipe.sh`:

```bash
PKG_NAME="example"
PKG_VER="1.0.0"
PKG_URL="https://example.org/example-1.0.0.tar.xz"
PKG_SHA256="0000000000000000000000000000000000000000000000000000000000000000"
PKG_DEPS=()
PKG_DESC="Short one-line description"

build() {
    ./configure \
        --prefix=/usr \
        --host="$DISTRO_TGT" \
        --build="$BUILD_TRIPLET"
    make -j"$JOBS"
    make DESTDIR="$DESTDIR" install
}
```

## Contributing a Package via Pull Request

1. Ensure `PKG_NAME` matches the directory name `packages/<pkg-name>/`.
2. Provide an exact upstream `PKG_SHA256` checksum.
3. Declare all runtime/build dependencies in `PKG_DEPS` so `pkg-build.sh` stages them in the isolated build sysroot.
4. Install all files under `/usr` inside `"$DESTDIR"` (never overwrite `/bin`, `/lib`, or `/sbin` symlinks).
5. Test building with `./scripts/pkg-build.sh <pkg-name>` and installing inside QEMU with `gpkg update && gpkg install <pkg-name>`.

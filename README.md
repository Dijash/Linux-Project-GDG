# Custom x86_64 Linux Distribution

An open-source, reproducible x86_64 Linux distribution built from the Linux kernel (`6.18.66` LTS) up — featuring a custom `x86_64-custom-linux-gnu` cross-toolchain, SysVinit, `dhcpcd` + Dropbear SSH, the `pacman` (`libalpm`) package manager, and a hybrid UEFI/BIOS Live ISO.

## Architecture

```text
+-------------------------------------------------------------------+
|      Hybrid UEFI / BIOS Live ISO (custom-linux-x86_64.iso)        |
|   GRUB2 -> bzImage + initramfs -> SquashFS + tmpfs (overlayfs)    |
+---------------------------------+---------------------------------+
                                  |
        +-------------------------+-------------------------+
        v                                                   v
+-------------------+                               +-------------------+
|  Persistent Disk  |                               |  pacman + Repo    |
| (GPT + ext4 root) |                               | (.tar.zst + HTTP) |
+-------------------+                               +-------------------+
        ^                                                   ^
        |                                                   |
+-------+---------------------------------------------------+-------+
|    Native Userspace (glibc 2.41, bash, coreutils, SysVinit, SSH)  |
+-------------------------------------------------------------------+
|         Isolated Cross-Toolchain (x86_64-custom-linux-gnu)        |
+-------------------------------------------------------------------+
```

## Directory Layout

- `config/` — Kernel config ([x86_64.config](config/kernel/x86_64.config)) and package lists ([desktop.list](config/packages/desktop.list))
- `docker/` — Reproducible Debian-based build container ([Dockerfile](docker/Dockerfile))
- `packages/` — Declarative package recipes (`ncurses`, `iputils`, `cmatrix`, `htop`, Wayland stack)
- `rootfs-overlay/` — System configs, SysVinit scripts, and `/etc/pacman.conf`
- `scripts/` — End-to-end build, QEMU, repo server, and automated test scripts
- `.github/workflows/` — GitHub Actions CI pipeline ([ci.yml](.github/workflows/ci.yml))

## Build Pipeline (Fish Shell)

```fish
source env.fish

# Phase 1: Kernel (6.18.66 LTS) + BusyBox initramfs
./scripts/01-build-core.sh

# Phase 2: 10 GB GPT disk image + GRUB2 (UEFI & BIOS)
./scripts/02-build-disk.sh

# Phase 3: Cross-toolchain (SDK) + core GNU userspace
./scripts/03-build-toolchain.sh
./scripts/04-build-userspace.sh

# Phase 4: SysVinit, iproute2, dhcpcd, Dropbear SSH, shadow, procps-ng
./scripts/05-build-init-net.sh

# Phase 5: pacman (libalpm) + .pkg.tar.zst repo packages
./scripts/06-build-pkgmgr.sh

# Phase 6: Hybrid UEFI/BIOS Live ISO (SquashFS + overlayfs)
./scripts/07-build-live-iso.sh
```

## Running & Testing in QEMU

```fish
# Boot persistent disk image (UEFI + SSH on port 2222+)
./scripts/run-qemu-disk.sh

# Boot Live ISO directly from CD-ROM (UEFI, no hard disk)
./scripts/run-qemu-iso.sh

# Boot graphical Sway/Wayland desktop (4 cores, 4G RAM)
./scripts/run-qemu-gui.sh --iso

# Serve local pacman repository on :8000
./scripts/serve-repo.sh

# Automated E2E tests
./scripts/test-phase4-5.sh
./scripts/test-phase6-iso.sh
```

## Installing to Disk & Updating In-Place

Inside the booted Live ISO:
```sh
# Install permanently to a target disk (GPT + EFI + ext4 + GRUB2)
sudo install-distro
```

On an installed system (or Live ISO), update in-place from GitHub Releases (with automatic fallback to `http://10.0.2.2:8000` in QEMU):
```sh
sudo pacman -Syu && sudo pacman -S htop
# Or use the convenience wrapper:
sudo system-update
```

Tagging a release (`git tag v0.1.0 && git push origin v0.1.0`) triggers `.github/workflows/ci.yml` to build and attach `custom-linux-x86_64.iso`, `.sha256`, `*.tar.zst`, and `INDEX.json` to GitHub Releases.

Default VM credentials: `root` / `root` and `user` / `user` (`user` has `sudo` access via `wheel`).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for branch workflow, container usage, and PR guidelines.

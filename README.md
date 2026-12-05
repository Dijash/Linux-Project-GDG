# Custom x86_64 Linux Distribution

An open-source, reproducible x86_64 Linux distribution built from the Linux kernel (`6.18.66` LTS) up.

## Architecture

```text
+-------------------------------------------------------+
|                Bootable ISO / Disk Image              |
|          (GRUB BIOS/UEFI + xorriso / parted)          |
+---------------------------+---------------------------+
                            |
        +-------------------+-------------------+
        v                                       v
+---------------+                       +---------------+
| Linux Kernel  |                       |   Initramfs   |
|  6.18.66 LTS  |                       |  & RootFS     |
+---------------+                       +---------------+
        ^                                       ^
        |                                       |
+-------+---------------------------------------+-------+
|      Cross-Toolchain (x86_64-custom-linux-gnu)        |
+-------------------------------------------------------+
```

## Directory Layout

- `config/` — Kernel configs (`kernel/`) and package manifests (`packages/`)
- `docker/` — Reproducible build container (`Dockerfile`)
- `packages/` — Package build recipes
- `patches/` — Upstream/custom source patches
- `rootfs-overlay/` — Files overlaid onto the target root filesystem
- `scripts/` — Build, image, and QEMU test automation
- `.github/workflows/` — CI build and verification pipelines

## Quick Start

```fish
source env.fish
# Or build inside the reproducible container:
docker build -t custom-distro-builder -f docker/Dockerfile .
docker run --rm -it -v "$PWD":/workspace custom-distro-builder
```

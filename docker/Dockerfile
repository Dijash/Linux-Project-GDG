FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    DISTRO_ROOT=/workspace \
    DISTRO_TGT=x86_64-custom-linux-gnu \
    KERNEL_VERSION=6.18.66 \
    LC_ALL=POSIX \
    PATH="/workspace/tools/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential bc bison flex libelf-dev libssl-dev dwarves \
    perl python3 cpio rsync kmod xz-utils zstd \
    git wget curl ca-certificates \
    parted gdisk dosfstools e2fsprogs mtools squashfs-tools \
    xorriso grub-common grub-pc-bin grub-efi-amd64-bin \
    qemu-system-x86 ovmf \
    meson ninja-build cmake pkg-config python3-mako wayland-protocols libwayland-bin glslang-tools gperf \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /workspace

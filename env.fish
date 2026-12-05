# Fish environment setup for building the custom x86_64 Linux distribution
set -gx DISTRO_ROOT (cd (dirname (status filename)); and pwd)
set -gx DISTRO_TGT "x86_64-custom-linux-gnu"
set -gx KERNEL_VERSION "6.18.66"
set -gx MAKEFLAGS "-j"(nproc)
set -gx LC_ALL POSIX

if not contains "$DISTRO_ROOT/tools/bin" $PATH
    set -gx PATH "$DISTRO_ROOT/tools/bin" $PATH
end

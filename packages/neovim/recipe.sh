PKG_NAME="neovim"
PKG_VER="0.10.4"
PKG_DESC="Vim-fork focused on extensibility and usability"
PKG_DEPS=""
PKG_TARBALL="nvim-linux-x86_64.tar.gz"
PKG_URL="https://github.com/neovim/neovim/releases/download/v0.10.4/nvim-linux-x86_64.tar.gz"
PKG_SHA256="95aaa8e89473f5421114f2787c13ae0ec6e11ebbd1a13a1bd6fcf63420f8073f"

build_pkg() {
    local stage="$1"
    mkdir -p "$stage/usr"
    cp -a bin lib share "$stage/usr/"
}

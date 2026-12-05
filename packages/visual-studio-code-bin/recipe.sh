PKG_NAME="visual-studio-code-bin"
PKG_VER="1.0.0"
PKG_DESC="Visual Studio Code (official Microsoft Linux x64 build with Wayland wrapper)"
PKG_DEPS=""
PKG_LOCAL=1

build_pkg() {
    local stage="$1"
    local tarball="$SOURCES_DIR/vscode-linux-x64.tar.gz"
    if [ ! -f "$tarball" ]; then
        echo "[DL] Downloading Visual Studio Code (linux-x64)..."
        curl -fL --retry 3 -o "$tarball" "https://update.code.visualstudio.com/latest/linux-x64/stable"
    fi
    mkdir -p "$stage/opt/visual-studio-code" "$stage/usr/bin" "$stage/usr/share/applications"
    tar -xf "$tarball" -C "$stage/opt/visual-studio-code" --strip-components=1

    cat <<'EOF' > "$stage/usr/bin/code"
#!/bin/sh
exec /opt/visual-studio-code/bin/code --ozone-platform=wayland --enable-features=UseOzonePlatform --no-sandbox "$@"
EOF
    chmod 0755 "$stage/usr/bin/code"

    cat <<'EOF' > "$stage/usr/share/applications/code.desktop"
[Desktop Entry]
Name=Visual Studio Code
Comment=Code Editing. Redefined.
Exec=/usr/bin/code %F
Icon=/opt/visual-studio-code/resources/app/resources/linux/code.png
Type=Application
Categories=Development;IDE;
EOF
}

# Wayland runtime directory and auto-launch on tty1
if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
    export XDG_RUNTIME_DIR="/tmp/xdg-$(id -u)"
    mkdir -p "$XDG_RUNTIME_DIR"
    chmod 0700 "$XDG_RUNTIME_DIR"
fi

if [ "$(tty 2>/dev/null)" = "/dev/tty1" ] && [ -z "${WAYLAND_DISPLAY:-}" ] && command -v labwc >/dev/null 2>&1; then
    export WLR_RENDERER_ALLOW_SOFTWARE=1
    if [ -S /run/seatd.sock ]; then
        exec labwc >/tmp/labwc.log 2>&1
    elif command -v seatd-launch >/dev/null 2>&1; then
        exec seatd-launch labwc >/tmp/labwc.log 2>&1
    else
        exec labwc >/tmp/labwc.log 2>&1
    fi
fi

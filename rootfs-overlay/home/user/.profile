if [ "$(tty 2>/dev/null)" = "/dev/tty1" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
    export XDG_RUNTIME_DIR=/tmp/runtime-user
    mkdir -p "$XDG_RUNTIME_DIR"
    chmod 0700 "$XDG_RUNTIME_DIR"
    export WLR_RENDERER=pixman
    export WLR_RENDERER_ALLOW_SOFTWARE=1
    export WLR_NO_HARDWARE_CURSORS=1
    if command -v sway >/dev/null 2>&1; then
        if [ -S /run/seatd.sock ]; then
            exec sway > /tmp/sway.log 2>&1
        else
            exec seatd-launch sway > /tmp/sway.log 2>&1
        fi
    elif command -v labwc >/dev/null 2>&1; then
        if [ -S /run/seatd.sock ]; then
            exec labwc > /tmp/labwc.log 2>&1
        else
            exec seatd-launch labwc > /tmp/labwc.log 2>&1
        fi
    fi
fi

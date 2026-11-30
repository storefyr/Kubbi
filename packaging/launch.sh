#!/bin/sh
# Launcher for VoxeLibre on Sailfish OS. Started from the launcher icon via
# /bin/sh (sailjail refuses to sandbox a shell script directly, so the
# desktop file uses X-Nemo-Application-Type=no-invoker + Sandboxing=Disabled).
#
# Everything user-specific (config, worlds, mods) lives in
# ~/.local/share/luanti (MINETEST_USER_PATH). The game itself is read-only
# under /usr/share/luanti/games/voxelibre.

set -u

USER_PATH="${MINETEST_USER_PATH:-$HOME/.local/share/luanti}"
CONF="$USER_PATH/minetest.conf"
DEFAULT_CONF=/usr/share/harbour-voxelibre/minetest.conf

# Luanti reads MINETEST_USER_PATH to decide where worlds/configs live.
# Without this export, data silently lands in ~/.minetest instead.
export MINETEST_USER_PATH="$USER_PATH"

# Luanti's IrrlichtMt touch layer handles gestures itself; SDL must not also
# synthesise mouse events from the same fingers.
export SDL_TOUCH_MOUSE_EVENTS=0
export SDL_MOUSE_TOUCH_EVENTS=0
# Sailfish SDL2 is built Wayland-only; make it explicit.
export SDL_VIDEODRIVER=wayland

# Software-GL (Mesa llvmpipe) is the DEFAULT render path on Jolla Phone 2026:
# the Mali/libhybris EGL stack SIGSEGVs on this device when a real GL context
# is created (world join), so the game instead gets a pure-CPU GL context that
# Mesa's Wayland EGL platform presents via wl_shm — the Mali driver is never
# loaded (the Fastgrundr principle; see storefyr/Smidr). The Mesa libs live in
# a private bundle and are picked up via LD_LIBRARY_PATH; the system libhybris
# stack stays untouched. KUBBI_SOFTGL=0 forces the old Mali/libhybris path.
SOFTGL_DIR=""
if [ "${KUBBI_SOFTGL:-1}" != "0" ]; then
    for d in /usr/share/kubbi-softgl/lib /opt/kubbi-mesa/usr/lib64; do
        if [ -f "$d/libEGL.so.1" ]; then SOFTGL_DIR="$d"; break; fi
    done
fi
if [ -n "$SOFTGL_DIR" ]; then
    export LD_LIBRARY_PATH="$SOFTGL_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export LIBGL_ALWAYS_SOFTWARE=1
    export GALLIUM_DRIVER=llvmpipe
    export MESA_LOADER_DRIVER_OVERRIDE=swrast
    if [ -d "$SOFTGL_DIR/dri" ]; then export LIBGL_DRIVERS_PATH="$SOFTGL_DIR/dri"; fi
    export EGL_PLATFORM=wayland
    echo "[launch] software-GL (llvmpipe) active: $SOFTGL_DIR" >&2
else
    echo "[launch] no software-GL bundle found — falling back to system EGL (Mali/libhybris); KUBBI_SOFTGL=0 forces this path" >&2
fi

mkdir -p "$USER_PATH"

# First start: seed a phone-friendly config if none exists yet.
if [ ! -f "$CONF" ] && [ -f "$DEFAULT_CONF" ]; then
    cp "$DEFAULT_CONF" "$CONF"
fi

cd "$USER_PATH" || exit 1

exec /usr/bin/luanti \
    --gameid voxelibre \
    --config "$CONF" \
    "$@"

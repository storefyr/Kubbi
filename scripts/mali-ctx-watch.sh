#!/bin/sh
# ============================================================================
# Kubbi — mali-ctx-watch.sh: start luanti (devtest) i baggrunden og sample
# mali_kbase debugfs (/sys/kernel/debug/mali0/ctx + active_groups) hvert
# sekund mens det kører, for at se om luanti's GL-kontekst får tildelt en
# address space (AS/slot) eller ej — root cause for SIGSEGV ved world-join.
#
# Én kommando på telefonen:
#   curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/vibe/voxelibre-sailfish-02fdb3/scripts/mali-ctx-watch.sh | sh
# Valgfrit argument: antal sekunder at sample (default 15).
# ============================================================================
set -u
ulimit -c 0 2>/dev/null || true

REPO="storefyr/Kubbi"
SELF_PATH="scripts/mali-ctx-watch.sh"
TRY_REFS="${KUBBI_BRANCH:-} main vibe/voxelibre-sailfish-02fdb3"

fetch() {
    url="$1"; out="${2:-}"
    if command -v curl >/dev/null 2>&1; then
        if [ -n "$out" ]; then curl -fsSL "$url" -o "$out"; else curl -fsSL "$url"; fi
    elif command -v wget >/dev/null 2>&1; then
        if [ -n "$out" ]; then wget -qO "$out" "$url"; else wget -qO- "$url"; fi
    else
        echo "Fejl: curl eller wget kræves" >&2; return 1
    fi
}

# Bootstrap: hent komplet kopi (EOF-markør) og re-exec med /dev/tty så
# devel-su kan spørge om kodeord også ved pipe.
if [ ! -t 0 ] && [ -z "${KUBBI_REEXEC:-}" ]; then
    tmp="/tmp/kubbi-$(basename "$SELF_PATH")"
    ok=0
    for ref in $TRY_REFS; do
        [ -n "$ref" ] || continue
        url="https://raw.githubusercontent.com/${REPO}/${ref}/${SELF_PATH}"
        if fetch "$url" "$tmp" 2>/dev/null && [ -s "$tmp" ] && tail -n 1 "$tmp" | grep -q '__KUBBI_SCRIPT_EOF__'; then
            ok=1; break
        fi
    done
    if [ "$ok" -eq 1 ]; then
        export KUBBI_REEXEC=1
        if sh -c 'exec < /dev/tty' 2>/dev/null; then
            exec sh "$tmp" "$@" < /dev/tty
        else
            exec sh "$tmp" "$@"
        fi
    fi
    echo "Fejl: kunne ikke hente komplet $SELF_PATH." >&2
    exit 1
fi

SECS="${1:-15}"
USER_PATH="${KUBBI_CHECK_USER_PATH:-/tmp/kubbi-devtest}"
GAMEID="${KUBBI_CHECK_GAMEID:-devtest}"
CONF="$USER_PATH/minetest.conf"
RUN_LOG=/tmp/kubbi-watch-run.log
SAMPLES=/tmp/kubbi-ctx-samples.txt

mkdir -p "$USER_PATH"
if [ ! -f "$CONF" ]; then
    if [ -f /usr/share/harbour-voxelibre/minetest.conf ]; then
        cp /usr/share/harbour-voxelibre/minetest.conf "$CONF" 2>/dev/null || true
    fi
fi
if [ ! -f "$CONF" ]; then
    printf 'video_driver = ogles2\nfullscreen = true\n' > "$CONF"
fi

export MINETEST_USER_PATH="$USER_PATH"
export SDL_VIDEODRIVER=wayland
export SDL_TOUCH_MOUSE_EVENTS=0
export SDL_MOUSE_TOUCH_EVENTS=0

if command -v pkill >/dev/null 2>&1; then
    pkill -9 -f '/usr/bin/luanti' 2>/dev/null
    sleep 1
fi

echo "Starter luanti (gameid=$GAMEID, user path=$USER_PATH), sampler ${SECS}s ..."
( cd "$USER_PATH" && exec /usr/bin/luanti --gameid "$GAMEID" --config "$CONF" --go ) > "$RUN_LOG" 2>&1 &
PID=$!

# Root-sampling i FORGRUNDEN (én devel-su-prompt; i baggrunden kan devel-su
# ikke læse kodeordet): ctx + active_groups pr. sekund i $SECS sekunder.
rm -f "$SAMPLES"
echo "Sampler ctx/active_groups i ${SECS}s (root — tast kodeord når du bliver spurgt) ..."
devel-su sh -c "i=0; while [ \$i -lt $SECS ]; do sleep 1; i=\$((i+1)); echo \"--- t=\${i}s ---\" >> $SAMPLES; ls /sys/kernel/debug/mali0/ctx/ >> $SAMPLES 2>/dev/null; cat /sys/kernel/debug/mali0/ctx/* >> $SAMPLES 2>/dev/null; echo '[gpu_memory]' >> $SAMPLES; head -n 8 /sys/kernel/debug/mali0/gpu_memory >> $SAMPLES 2>/dev/null; cat /sys/kernel/debug/mali0/active_groups >> $SAMPLES 2>/dev/null; done"

if kill -0 "$PID" 2>/dev/null; then
    echo "luanti kørte stadig efter ${SECS}s (ingen crash i vinduet) — dræber med -9"
    kill -9 "$PID" 2>/dev/null
else
    echo "luanti døde inden for ${SECS}s (crash)"
fi
wait "$PID" 2>/dev/null

echo
echo "=== CTX/ACTIVE_GROUPS samples (root) ==="
cat "$SAMPLES" 2>/dev/null || echo "(ingen samples)"
echo
echo "=== luanti run-log tail ==="
tail -n 10 "$RUN_LOG" 2>/dev/null
echo
echo "=== dmesg: AS-fejl (seneste 8) ==="
devel-su dmesg 2>/dev/null | grep -i 'valid AS' | tail -n 8
echo "=== dmesg: mali (seneste 10) ==="
devel-su dmesg 2>/dev/null | grep -i mali | tail -n 10
# __KUBBI_SCRIPT_EOF__

#!/bin/sh
# ============================================================================
# Kubbi / VoxeLibre — softgl-setup.sh (EKSPERIMENTEL).
#
# Henter Mesa llvmpipe GL-biblioteker (software-rendering, ingen Mali/GPU)
# fra Sailfish-repoet og pakker dem ud i /opt/kubbi-mesa — UDEN at installere
# dem systemvidt (libhybris/lipstick behøver deres egne libEGL/libGLES).
#
# NB: Dette er FALLBACK. Standard er nu pakken kubbi-softgl (samme Mesa-biblioteker
# i /usr/share/kubbi-softgl/lib, bygget i CI fra SDK-målet), som installeres
# sammen med luanti/harbour-voxelibre af scripts/install.sh. Kør kun dette
# script, hvis kubbi-softgl ikke findes i releasen.
#
# Bagefter kan spillet køres med software-GL via:
#   KUBBI_SOFTGL=1 sh /tmp/kubbi-check.sh v0.1.7      (on-device check)
#   KUBBI_SOFTGL=1 /usr/share/harbour-voxelibre/launch.sh   (app-grid, hvis
#        launch.sh er opdateret til at sætte LD_LIBRARY_PATH)
#
# ÉN kommando i telefonens terminal:
#   curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/main/scripts/softgl-setup.sh | sh
# (indtil PR #1 er merget: brug branch-URL'en vibe/voxelibre-sailfish-02fdb3)
#
# Kræver at repoet faktisk har mesa-llvmpipe-pakker til aarch64 — ellers
# fejler scriptet med en klar besked.
# ============================================================================
set -u
ulimit -c 0 2>/dev/null || true

REPO="storefyr/Kubbi"
SELF_PATH="scripts/softgl-setup.sh"
TRY_REFS="${KUBBI_BRANCH:-} main vibe/voxelibre-sailfish-02fdb3"
DEST=/opt/kubbi-mesa
DL=/tmp/kubbi-mesa-dl

fetch() {
    url="$1"
    out="${2:-}"
    if command -v curl >/dev/null 2>&1; then
        if [ -n "$out" ]; then curl -fsSL "$url" -o "$out"; else curl -fsSL "$url"; fi
    elif command -v wget >/dev/null 2>&1; then
        if [ -n "$out" ]; then wget -qO "$out" "$url"; else wget -qO- "$url"; fi
    else
        return 1
    fi
}

if [ ! -t 0 ] && [ -z "${KUBBI_REEXEC:-}" ]; then
    tmp="/tmp/kubbi-$(basename "$SELF_PATH")"
    ok=0
    for ref in $TRY_REFS; do
        [ -n "$ref" ] || continue
        url="https://raw.githubusercontent.com/${REPO}/${ref}/${SELF_PATH}"
        if fetch "$url" "$tmp" && [ -s "$tmp" ] && tail -n 1 "$tmp" | grep -q '__KUBBI_SCRIPT_EOF__'; then
            ok=1
            break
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
    echo "Fejl: kunne ikke hente komplet script (prøvede refs: $TRY_REFS). Brug to-trins-formen." >&2
    exit 1
fi

echo "[1/3] Tjekker om repoet har mesa-llvmpipe til aarch64 ..."
if ! pkcon search mesa 2>/dev/null | grep -qi llvmpipe; then
    echo "Ingen mesa-llvmpipe-pakker i de konfigurerede repoer — software-GL via Mesa ikke mulig her." >&2
    pkcon search mesa 2>/dev/null | head -n 8
    exit 1
fi
pkcon search mesa 2>/dev/null | head -n 8

echo "[2/3] Downloader mesa-llvmpipe-pakker (kun download, ingen installation) ..."
rm -rf "$DL"
mkdir -p "$DL"
touch "$DL/.marker"
for p in mesa-llvmpipe-libEGL mesa-llvmpipe-libGLESv1 mesa-llvmpipe-libGLESv2; do
    devel-su pkcon download -y "$p" >/dev/null 2>&1 || echo "  (kunne ikke downloade $p)" >&2
done
# afhængigheder der ofte mangler (llvm, glapi m.fl.) — download dem også hvis de findes
for p in $(pkcon search name llvm 2>/dev/null | awk '{print $1}' | head -n 3) libglapi; do
    devel-su pkcon download -y "$p" >/dev/null 2>&1 || true
done
RPMS=$(find "$DL" /var/cache /tmp -name '*.rpm' -newer "$DL/.marker" 2>/dev/null | sort -u)
if [ -z "$RPMS" ]; then
    echo "Fejl: fandt ingen downloadede RPM'er (pkcon download gemmer måske et andet sted)." >&2
    exit 1
fi
echo "$RPMS" | sed 's/^/  /'

echo "[3/3] Pakker ud i $DEST ..."
devel-su sh -c "mkdir -p '$DEST'"
for r in $RPMS; do
    (cd "$DL" 2>/dev/null; rpm2cpio "$r" 2>/dev/null || true) | (devel-su sh -c "cd '$DEST' && cpio -idm --quiet" 2>/dev/null) || true
done
# fallback hvis rpm2cpio ikke fandtes som normal bruger:
if [ ! -f "$DEST/usr/lib64/libEGL.so.1" ]; then
    for r in $RPMS; do
        devel-su sh -c "cd '$DEST' && rpm2cpio '$r' | cpio -idm --quiet" 2>/dev/null || true
    done
fi
if [ -f "$DEST/usr/lib64/libEGL.so.1" ]; then
    echo "OK: Mesa ligger nu i $DEST/usr/lib64"
    ls "$DEST/usr/lib64/" | grep -iE 'egl|gles|glapi|llvm' | head -n 10
    echo
    echo "Kør checket med software-GL:"
    echo "  KUBBI_SOFTGL=1 curl -fsSL https://raw.githubusercontent.com/${REPO}/main/scripts/on-device-check.sh | sh"
else
    echo "Fejl: libEGL.so.1 ikke fundet i $DEST — pakkerne dækker måske ikke llvmpipe på denne arkitektur." >&2
    exit 1
fi
# __KUBBI_SCRIPT_EOF__

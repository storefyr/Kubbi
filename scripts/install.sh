#!/bin/sh
# ============================================================================
# Kubbi / VoxeLibre — on-device installation på Jolla Phone 2026.
#
# ÉN kommando i telefonens terminal (scriptet re-exec'er sig selv med stdin
# fra /dev/tty, så devel-su stadig kan spørge om kodeord, også ved pipe):
#   curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/main/scripts/install.sh | sh
# Indtil PR #1 er merget til main, hent fra branch i stedet:
#   curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/vibe/voxelibre-sailfish-02fdb3/scripts/install.sh | sh
# To-trins-form (robust ved dårlig forbindelse):
#   curl -fsSL <samme URL> -o /tmp/kubbi-install.sh && sh /tmp/kubbi-install.sh
#
# Valgfrit argument = ønsket release-tag (f.eks. v0.1.4 eller 0.1.4).
# Hvis releasen ikke findes endnu, ventes der og prøves hver 12. sekund.
#
# Scriptet downloader luanti-*.aarch64.rpm og
# harbour-voxelibre-*.noarch.rpm fra GitHub-releasen og installerer dem med
# `rpm -Uvh --replacepkgs` (så samme versionsnummer også overskrives —
# ellers nægter pkcon at "opgradere" v0.1.0 -> v0.1.4 med samme Release).
# Hvis releasen også indeholder kubbi-softgl-*.aarch64.rpm (Mesa llvmpipe
# software-GL-bundt — standard-renderstien, der omgår den ustabile
# Mali/libhybris-EGL), downloades og installeres den også.
# Bagefter verificeres med rpm -q at pakkerne faktisk er installeret.
# ============================================================================
set -u

REPO="storefyr/Kubbi"
SELF_PATH="scripts/install.sh"
# Prøv flere refs så én-linjen virker både før og efter PR-merge:
TRY_REFS="${KUBBI_BRANCH:-} main vibe/voxelibre-sailfish-02fdb3"
ENGINE_RPM=/tmp/kubbi-luanti.aarch64.rpm
GAME_RPM=/tmp/kubbi-harbour-voxelibre.noarch.rpm
SOFTGL_RPM=/tmp/kubbi-softgl.aarch64.rpm

fetch() {
    url="$1"
    out="${2:-}"
    if command -v curl >/dev/null 2>&1; then
        if [ -n "$out" ]; then curl -fsSL "$url" -o "$out"; else curl -fsSL "$url"; fi
    elif command -v wget >/dev/null 2>&1; then
        if [ -n "$out" ]; then wget -qO "$out" "$url"; else wget -qO- "$url"; fi
    else
        echo "Fejl: curl eller wget kræves" >&2
        return 1
    fi
}

# Bootstrap til én-linjes-kørsel (curl ... | sh): hvis stdin ikke er en
# terminal, hent en KOMPLET kopi af scriptet (tjekker EOF-markør, så en
# afbrudt download aldrig køres) og kør den igen med stdin fra /dev/tty,
# så devel-su stadig kan spørge om kodeord på terminalen.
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
    echo "Fejl: kunne ikke hente en komplet udgave af $SELF_PATH (prøvede refs: $TRY_REFS)." >&2
    echo "Tip: brug to-trins-formen:  curl -fsSL https://raw.githubusercontent.com/${REPO}/main/${SELF_PATH} -o $tmp && sh $tmp" >&2
    exit 1
fi

WANT="${1:-}"
if [ -n "$WANT" ]; then
    WANT=$(printf '%s' "$WANT" | sed -E 's/^v//')
    API="https://api.github.com/repos/${REPO}/releases/tags/v${WANT}"
    echo "Ønsker release-tag: v${WANT} (venter indtil den findes; prøver hver 12. sekund)"
else
    API="https://api.github.com/repos/${REPO}/releases/latest"
fi

echo "[1/4] Henter release-info for ${REPO} ..."
attempt=0
ENGINE_URL=""
GAME_URL=""
SOFTGL_URL=""
while :; do
    attempt=$((attempt + 1))
    ENGINE_URL=""
    GAME_URL=""
    SOFTGL_URL=""
    if JSON=$(fetch "$API"); then
        ENGINE_URL=$(printf '%s\n' "$JSON" | grep -oE '"browser_download_url": *"[^"]*luanti-[^"]*\.aarch64\.rpm"' \
            | sed -E 's/^.*"([^"]*)"$/\1/' | sort -V | tail -n 1)
        GAME_URL=$(printf '%s\n' "$JSON" | grep -oE '"browser_download_url": *"[^"]*harbour-voxelibre-[^"]*\.noarch\.rpm"' \
            | sed -E 's/^.*"([^"]*)"$/\1/' | sort -V | tail -n 1)
        # softgl-bundtet er valgfrit (ældre releases har det ikke)
        SOFTGL_URL=$(printf '%s\n' "$JSON" | grep -oE '"browser_download_url": *"[^"]*kubbi-softgl-[^"]*\.aarch64\.rpm"' \
            | sed -E 's/^.*"([^"]*)"$/\1/' | sort -V | tail -n 1)
    fi
    if [ -n "$ENGINE_URL" ] && [ -n "$GAME_URL" ]; then
        break
    fi
    if [ "$attempt" -ge 100 ]; then
        echo "Fejl: fandt ikke begge RPM'er efter 100 forsøg (~20 min)." >&2
        exit 1
    fi
    echo "Ikke klar endnu (forsøg ${attempt}) — prøver igen om 12s ..."
    sleep 12
done
echo "Engine-RPM: ${ENGINE_URL##*/}"
echo "Spil-RPM:   ${GAME_URL##*/}"
if [ -n "$SOFTGL_URL" ]; then echo "SoftGL-RPM: ${SOFTGL_URL##*/}"; else echo "SoftGL-RPM: (ikke i denne release — spillet falder tilbage til system-EGL)"; fi

echo "[2/4] Downloader RPM'er ..."
fetch "$ENGINE_URL" "$ENGINE_RPM" || { echo "Fejl: download af engine-RPM fejlede." >&2; exit 1; }
fetch "$GAME_URL" "$GAME_RPM"   || { echo "Fejl: download af spil-RPM fejlede." >&2; exit 1; }
if [ -n "$SOFTGL_URL" ]; then
    fetch "$SOFTGL_URL" "$SOFTGL_RPM" || { echo "Advarsel: softgl-RPM kunne ikke downloades — fortsætter uden." >&2; SOFTGL_RPM=""; }
fi

echo "[3/4] Installerer pakker (rpm -Uvh --replacepkgs) ..."
install_rpms() {
    set -- "$ENGINE_RPM" "$GAME_RPM"
    if [ -n "${SOFTGL_RPM:-}" ]; then set -- "$@" "$SOFTGL_RPM"; fi
    if command -v rpm >/dev/null 2>&1; then
        devel-su rpm -Uvh --replacepkgs "$@"
    else
        for r in "$@"; do devel-su pkcon install-local -y --allow-untrusted "$r"; done
    fi
}
rc=1
attempt=0
while [ "$attempt" -lt 2 ]; do
    if install_rpms; then
        rc=0
        break
    fi
    rc=$?
    attempt=$((attempt + 1))
    if [ "$rc" -ne 1 ]; then
        break
    fi
    echo "devel-su fejlede (exit 1) — prøv igen og tast kodeordet." >&2
done
if [ "$rc" -ne 0 ]; then
    echo "Advarsel: installation returnerede exit $rc — verificerer med rpm -q alligevel." >&2
fi

echo "[4/4] Verificerer installation ..."
if rpm -q luanti >/dev/null 2>&1 && rpm -q harbour-voxelibre >/dev/null 2>&1; then
    echo "OK — installeret nu: $(rpm -q luanti harbour-voxelibre | tr '\n' ' ')"
    if rpm -q kubbi-softgl >/dev/null 2>&1; then
        echo "software-GL (llvmpipe) aktiv som standard: $(rpm -q kubbi-softgl)"
    else
        echo "Bemærk: kubbi-softgl ikke installeret — launcheren falder tilbage til system-EGL (Mali/libhybris)."
    fi
    echo "Start VoxeLibre fra app-rækken — eller kør røgtjekket:"
    echo "  curl -fsSL https://raw.githubusercontent.com/${REPO}/main/scripts/on-device-check.sh | sh"
    exit 0
else
    echo "FEJL: ikke begge pakker er installeret: $(rpm -q luanti harbour-voxelibre 2>&1 | tr '\n' ' ')" >&2
    exit 1
fi
# __KUBBI_SCRIPT_EOF__

#!/bin/sh
# ============================================================================
# Kubbi / VoxeLibre — on-device installation på Jolla Phone 2026.
#
# ÉN kommando i telefonens terminal (scriptet re-exec'er sig selv med stdin
# fra /dev/tty, så devel-su stadig kan spørge om kodeord, også ved pipe):
#   curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/main/scripts/install.sh | sh
# Indtil PR #1 er merget til main, brug branch-URL'en i stedet:
#   curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/vibe/voxelibre-sailfish-02fdb3/scripts/install.sh | sh
#
# Valgfrit argument = ønsket release-tag (f.eks. v0.1.4 eller 0.1.4).
# Hvis releasen ikke findes endnu, ventes der og prøves hver 12. sekund.
#
# Scriptet downloader både luanti-*.aarch64.rpm og
# harbour-voxelibre-*.noarch.rpm fra GitHub-releasen og installerer dem med
# devel-su pkcon install-local. Bagefter kan du starte VoxeLibre fra app-
# rækken — eller køre den fulde røgtjek:
#   curl -fsSL .../scripts/on-device-check.sh | sh
# ============================================================================
set -u

REPO="storefyr/Kubbi"
BRANCH="${KUBBI_BRANCH:-main}"
SELF_URL="https://raw.githubusercontent.com/${REPO}/${BRANCH}/scripts/install.sh"
ENGINE_RPM=/tmp/kubbi-luanti.aarch64.rpm
GAME_RPM=/tmp/kubbi-harbour-voxelibre.noarch.rpm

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
# terminal, hent scriptet til en fil og kør det igen med stdin fra /dev/tty,
# så devel-su stadig kan spørge om kodeord på terminalen.
if [ ! -t 0 ] && [ -z "${KUBBI_REEXEC:-}" ]; then
    tmp="/tmp/$(basename "$SELF_URL")"
    ok=0
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$SELF_URL" -o "$tmp" && ok=1
    fi
    if [ "$ok" -eq 0 ] && command -v wget >/dev/null 2>&1; then
        wget -qO "$tmp" "$SELF_URL" && ok=1
    fi
    if [ "$ok" -eq 1 ] && [ -s "$tmp" ]; then
        export KUBBI_REEXEC=1
        if sh -c 'exec < /dev/tty' 2>/dev/null; then
            exec sh "$tmp" "$@" < /dev/tty
        else
            exec sh "$tmp" "$@"
        fi
    fi
    echo "Advarsel: kører uden terminal på stdin — devel-su kan muligvis ikke spørge om kodeord." >&2
    echo "Tip: brug to-trins-formen:  curl -fsSL $SELF_URL -o $tmp && sh $tmp" >&2
fi

WANT="${1:-}"
if [ -n "$WANT" ]; then
    WANT=$(printf '%s' "$WANT" | sed -E 's/^v//')
    API="https://api.github.com/repos/${REPO}/releases/tags/v${WANT}"
    echo "Ønsker release-tag: v${WANT} (venter indtil den findes; prøver hver 12. sekund)"
else
    API="https://api.github.com/repos/${REPO}/releases/latest"
fi

echo "[1/3] Henter release-info for ${REPO} ..."
attempt=0
ENGINE_URL=""
GAME_URL=""
while :; do
    attempt=$((attempt + 1))
    ENGINE_URL=""
    GAME_URL=""
    if JSON=$(fetch "$API"); then
        ENGINE_URL=$(printf '%s\n' "$JSON" | grep -oE '"browser_download_url": *"[^"]*luanti-[^"]*\.aarch64\.rpm"' \
            | sed -E 's/^.*"([^"]*)"$/\1/' | sort -V | tail -n 1)
        GAME_URL=$(printf '%s\n' "$JSON" | grep -oE '"browser_download_url": *"[^"]*harbour-voxelibre-[^"]*\.noarch\.rpm"' \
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

echo "[2/3] Downloader RPM'er ..."
fetch "$ENGINE_URL" "$ENGINE_RPM" || { echo "Fejl: download af engine-RPM fejlede." >&2; exit 1; }
fetch "$GAME_URL" "$GAME_RPM"   || { echo "Fejl: download af spil-RPM fejlede." >&2; exit 1; }

echo "[3/3] Installerer pakker (devel-su pkcon) ..."
if command -v devel-su >/dev/null 2>&1; then
    for rpm in "$ENGINE_RPM" "$GAME_RPM"; do
        rc=1
        attempt=0
        while [ "$attempt" -lt 2 ]; do
            if devel-su pkcon install-local -y --allow-untrusted "$rpm"; then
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
        case "$rc" in
            0) echo "OK: $(basename "$rpm") installeret/opdateret" ;;
            5) echo "OK: $(basename "$rpm") var allerede nyeste version" ;;
            *) echo "Advarsel: pkcon exit $rc for $(basename "$rpm")." >&2 ;;
        esac
    done
else
    echo "Advarsel: devel-su ikke fundet — antager at pakkerne allerede er installeret." >&2
fi

echo
echo "Installeret nu: $(rpm -q luanti harbour-voxelibre 2>/dev/null | tr '\n' ' ')"
echo "Start VoxeLibre fra app-rækken — eller kør røgtjekket:"
echo "  curl -fsSL ${SELF_URL%install.sh}on-device-check.sh | sh"

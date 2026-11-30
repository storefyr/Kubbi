#!/bin/sh
# ============================================================================
# Kubbi / VoxeLibre — on-device røgtjek på Jolla Phone 2026.
#
# ÉN kommando i telefonens terminal (scriptet re-exec'er sig selv med stdin
# fra /dev/tty, så devel-su stadig kan spørge om kodeord, også ved pipe):
#   curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/main/scripts/on-device-check.sh | sh
# Indtil PR #1 er merget til main, hent fra branch i stedet:
#   curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/vibe/voxelibre-sailfish-02fdb3/scripts/on-device-check.sh | sh
# To-trins-form (robust ved dårlig forbindelse):
#   curl -fsSL <samme URL> -o /tmp/kubbi-check.sh && sh /tmp/kubbi-check.sh v0.1.4
#
# Valgfrit argument = ønsket release-tag (f.eks. v0.1.4); scriptet venter
# hver 12. sekund indtil releasen findes.
#
# Scriptet:
#   1. henter + installerer begge RPM'er fra GitHub-releasen
#      (rpm -Uvh --replacepkgs, så samme Release-agens også overskrives),
#   2. migrerer worlds fra gamle ~/.minetest hvis nødvendigt,
#   3. kører spillet RUN_SECS sekunder (default 40) med --go, så verden
#      loades med det samme (SFOS har ingen `timeout`: baggrund+sleep+kill),
#   4. analyserer debug.txt for crash-markører (assertion/SIGABRT/SIGSEGV,
#      "texture not created") og tjekker at verden faktisk blev joinet,
#   5. udskriver en kopier-venlig PASS/FAIL-rapport mellem
#      === KOPIÉR FRA HER === / === KOPIÉR TIL HER ===
#      og gemmer den på /tmp/voxelibre-check-rapport.txt.
#
# PASS kræver: begge pakker installeret (rpm -q), processen overlevede hele
# kørslen, ingen crash-markører i debug.txt, og verden blev joinet.
# Exit-kode 0 kun ved PASS (kan gates i CI).
#
# Miljøvariabler: RUN_SECS (default 40), KUBBI_BRANCH,
# KUBBI_CHECK_KEEP_CONF=1 (brug eksisterende minetest.conf i stedet for den
# friske default fra pakken — ellers back'es den op og gendannes bagefter),
# KUBBI_CHECK_WINDOWED=1 / KUBBI_CHECK_NO_RTT=1 (test-overrides),
# KUBBI_CHECK_SMALLWIN=1 (320x240 vindue som kubbi-gles2-probe bruger),
# KUBBI_CHECK_VSYNC=1 (vsync=true), KUBBI_CHECK_PROBE_MATRIX=0 (spring
# probe-matrix over; default kører den når proben understøtter --modes),
# KUBBI_CHECK_GLTRACE=0 (spring GL-trace-kørslen over ved FAIL; default kører
# den luanti igen med LD_PRELOAD=/usr/lib64/kubbi-gltrace.so og viser hvilket
# GL/EGL-kald der crasher), KUBBI_CHECK_GDB=0 (spring gdb over ved FAIL),
# KUBBI_SOFTGL=0 tvinger gammel Mali/libhybris-sti; standard (1) vælger
# automatisk kubbi-softgl-bundtet (/usr/share/kubbi-softgl/lib), ellers
# /opt/kubbi-mesa (scripts/softgl-setup.sh).
#
# Isolationstest (motor vs. indhold): kør devtest (Luantis indbyggede
# test-spil, følger med i engine-RPM'en siden v0.1.9) i en FRISK user-path,
# så den eksisterende VoxeLibre-verden ikke hænger ved:
#   curl -fsSL <samme URL> -o /tmp/kubbi-check.sh && \
#     KUBBI_CHECK_GAMEID=devtest KUBBI_CHECK_USER_PATH=/tmp/kubbi-devtest \
#     sh /tmp/kubbi-check.sh v0.1.9
# devtest PASS + voxelibre FAIL => indholdets volumen (teksturer/mods) er
# synderen. devtest FAIL også => motor/GL-stakken på telefonen.
# ============================================================================
set -u
# Ingen core dumps (de fylder /tmp på telefonen) — jf. Malmfeida-erfaring.
ulimit -c 0 2>/dev/null || true

REPO="storefyr/Kubbi"
SELF_PATH="scripts/on-device-check.sh"
# Prøv flere refs så én-linjen virker både før og efter PR-merge:
TRY_REFS="${KUBBI_BRANCH:-} main vibe/voxelibre-sailfish-02fdb3"
RUN_SECS="${RUN_SECS:-40}"
GAMEID="${KUBBI_CHECK_GAMEID:-voxelibre}"
USER_PATH="${KUBBI_CHECK_USER_PATH:-$HOME/.local/share/luanti}"
DEBUG_TXT="$USER_PATH/debug.txt"
RUN_LOG=/tmp/voxelibre-check-run.log
RAPPORT=/tmp/voxelibre-check-rapport.txt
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

# Test-overrides skrives til en conf-fil (bruges både til kørslen og gdb):
#   KUBBI_CHECK_WINDOWED=1  -> vindue 540x1140 i stedet for fullscreen
#                              (mistænkt: fullscreen/mode-skift ved world-join
#                               dræber EGL-contexten på libhybris-Wayland)
#   KUBBI_CHECK_SMALLWIN=1  -> vindue 320x240 ligesom kubbi-gles2-probe
#   KUBBI_CHECK_VSYNC=1     -> vsync = true
#   KUBBI_CHECK_NO_RTT=1    -> undersampling=1 (ingen render-to-texture ved join)
apply_check_overrides() {
    c="$1"
    # Log GL-fejl (glGetError) i kørselsloggen — viser præcis hvilket GL-kald
    # der fejler før "texture not created".
    printf 'opengl_debug = true\n' >> "$c"
    if [ "${KUBBI_CHECK_WINDOWED:-0}" = "1" ]; then
        printf 'fullscreen = false\nwindow_maximized = false\nscreen_w = 540\nscreen_h = 1140\n' >> "$c"
    fi
    if [ "${KUBBI_CHECK_SMALLWIN:-0}" = "1" ]; then
        printf 'fullscreen = false\nwindow_maximized = false\nscreen_w = 320\nscreen_h = 240\n' >> "$c"
    fi
    if [ "${KUBBI_CHECK_VSYNC:-0}" = "1" ]; then
        printf 'vsync = true\n' >> "$c"
    fi
    if [ "${KUBBI_CHECK_NO_RTT:-0}" = "1" ]; then
        printf 'undersampling = 1\n' >> "$c"
    fi
    # KUBBI_CHECK_NULLDRV=1 -> video_driver=null (ingen GL overhovedet):
    # hvis det overlever, er crash 100% i GL/vendor-stakken, ikke i motorens logik.
    if [ "${KUBBI_CHECK_NULLDRV:-0}" = "1" ]; then
        printf 'video_driver = null\n' >> "$c"
    fi
    return 0
}

# Oversætter adresser i en gdb-bt til "modul + offset" vha. 'info proc mappings',
# så vi kan se præcis hvilken .so (og hvor langt inde i den) der crasher —
# også når gdb's frame-unwinding gennem vendor-blob'en giver ugyldige adresser.
resolve_frames() {
    glog="$1"
    mapf="/tmp/kubbi-mappings.$$"
    awk '$1 ~ /^0x[0-9a-fA-F]+$/ && $2 ~ /^0x[0-9a-fA-F]+$/ {
        obj = $NF
        if (obj !~ /^\// && obj !~ /^\[/) obj = "(anon)"
        print $1, $2, obj
    }' "$glog" > "$mapf" 2>/dev/null
    {
        grep -E '^#[0-9]+ +0x[0-9a-fA-F]+' "$glog" 2>/dev/null
        grep -E '^=> +0x[0-9a-fA-F]+' "$glog" 2>/dev/null | sed -E 's/^=> (0x[0-9a-fA-F]+):.*/#pc \1/'
    } | while read -r nr addr rest; do
        res="(umappet)"
        aa=$((addr))
        while read -r s e obj; do
            if [ "$aa" -ge "$((s))" ] && [ "$aa" -lt "$((e))" ]; then
                res="$obj + $(printf '0x%x' $((aa - s)))"
                break
            fi
        done < "$mapf"
        echo "$nr $addr -> $res"
    done
    rm -f "$mapf"
}

# Kør gdb 'info symbol' + disassemble på en opløst "fil + offset"-lokation
# (virker på strippede libs via dynsym — ingen debuginfo nødvendig).
disasm_at() {
    f="$1"; off="$2"
    [ -r "$f" ] || return 0
    gdb -batch -ex "file $f" -ex "info symbol $off" \
        -ex "disassemble $((off-0x20)),$((off+0x10))" 2>/dev/null | head -n 30
}

# Bootstrap til én-linjes-kørsel (curl ... | sh): se install.sh for detaljer.
# Henter en KOMPLET kopi (EOF-markør tjekkes) og re-exec'er med /dev/tty.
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

echo "[1/5] Henter release-info for ${REPO} ..."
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
ENGINE_NAME=${ENGINE_URL##*/}
GAME_NAME=${GAME_URL##*/}
echo "Engine-RPM: $ENGINE_NAME"
echo "Spil-RPM:   $GAME_NAME"

echo "[2/5] Downloader RPM'er ..."
fetch "$ENGINE_URL" "$ENGINE_RPM" || { echo "Fejl: download af engine-RPM fejlede." >&2; exit 1; }
fetch "$GAME_URL" "$GAME_RPM"   || { echo "Fejl: download af spil-RPM fejlede." >&2; exit 1; }

echo "[3/5] Installerer pakker (rpm -Uvh --replacepkgs) ..."
install_rpms() {
    if command -v rpm >/dev/null 2>&1; then
        devel-su rpm -Uvh --replacepkgs "$ENGINE_RPM" "$GAME_RPM"
    else
        devel-su pkcon install-local -y --allow-untrusted "$ENGINE_RPM"
        devel-su pkcon install-local -y --allow-untrusted "$GAME_RPM"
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
INSTALLED="$(rpm -q luanti harbour-voxelibre 2>/dev/null | tr '\n' ' ')"
if rpm -q luanti >/dev/null 2>&1 && rpm -q harbour-voxelibre >/dev/null 2>&1; then
    echo "OK — installeret nu: $INSTALLED"
else
    echo "FEJL: ikke begge pakker installeret (rpm -q: $(rpm -q luanti harbour-voxelibre 2>&1 | tr '\n' ' ')) — tjek devel-su-kodeord." >&2
    echo "FEJL: harbour-voxelibre/luanti mangler — kan ikke køre røgtjek." > "$RAPPORT"
    exit 1
fi

# Verden: migrer fra gammel ~/.minetest hvis den nye sti ikke har worlds endnu
# (kun ved default user-path — ved isolations-test i frisk sti vil vi IKKE
# have gamle voxelibre-worlds med).
MIGRERET=nej
if [ "$USER_PATH" = "$HOME/.local/share/luanti" ] && [ -d "$HOME/.minetest/worlds" ] && [ ! -d "$USER_PATH/worlds" ]; then
    mkdir -p "$USER_PATH"
    if cp -r "$HOME/.minetest/worlds" "$USER_PATH/" 2>/dev/null; then
        MIGRERET=ja
        echo "Verden(e) migreret fra ~/.minetest/worlds til $USER_PATH/worlds"
    fi
fi
HAS_WORLD=nej
if [ -n "$(ls -A "$USER_PATH/worlds" 2>/dev/null)" ]; then
    HAS_WORLD=ja
fi
# --go fejler hårdt (exit med "Provided world path doesn't exist") hvis verden
# ikke findes — opret derfor en tom verden, så isolations-test i frisk
# user-path faktisk når ind i spillet.
if [ "$HAS_WORLD" = nej ]; then
    mkdir -p "$USER_PATH/worlds/world"
    printf 'gameid = %s\nbackend = sqlite3\n' "$GAMEID" > "$USER_PATH/worlds/world/world.mt"
    HAS_WORLD=ja
    echo "Oprettede tom verden: $USER_PATH/worlds/world (gameid=$GAMEID, backend=sqlite3)"
fi

# Config: test releasen som den shipper — brug frisk default fra pakken.
# Eksisterende minetest.conf back'es op og gendannes efter kørslen.
# (KEEP_CONF=1: brug eksisterende conf som den er, ingen overrides.)
# Sørg for at user-path findes FØR conf seedes (frisk sti ved isolationstest
# med KUBBI_CHECK_USER_PATH — ellers fejler cp, og luanti dør med exit 1
# fordi --config peger på en ulæselig fil).
mkdir -p "$USER_PATH" 2>/dev/null || true
CONF_BAK=""
if [ -z "${KUBBI_CHECK_KEEP_CONF:-}" ]; then
    if [ -f "$USER_PATH/minetest.conf" ]; then
        CONF_BAK="$USER_PATH/minetest.conf.kubbi-check-bak"
        mv "$USER_PATH/minetest.conf" "$CONF_BAK"
    fi
    if [ -f /usr/share/harbour-voxelibre/minetest.conf ]; then
        cp /usr/share/harbour-voxelibre/minetest.conf "$USER_PATH/minetest.conf"
    fi
    apply_check_overrides "$USER_PATH/minetest.conf"
    if [ "${KUBBI_CHECK_WINDOWED:-0}" = "1" ] || [ "${KUBBI_CHECK_SMALLWIN:-0}" = "1" ] || [ "${KUBBI_CHECK_VSYNC:-0}" = "1" ] || [ "${KUBBI_CHECK_NO_RTT:-0}" = "1" ] || [ "${KUBBI_CHECK_NULLDRV:-0}" = "1" ]; then
        echo "Test-overrides aktive: windowed=${KUBBI_CHECK_WINDOWED:-0} smallwin=${KUBBI_CHECK_SMALLWIN:-0} vsync=${KUBBI_CHECK_VSYNC:-0} no_rtt=${KUBBI_CHECK_NO_RTT:-0} nulldrv=${KUBBI_CHECK_NULLDRV:-0}"
    fi
fi
# Sikr at der ALTID findes en læsbar conf — luanti fejler hårdt (exit 1) hvis
# --config peger på en fil der ikke kan læses.
if [ ! -f "$USER_PATH/minetest.conf" ]; then
    if [ -f /usr/share/harbour-voxelibre/minetest.conf ]; then
        cp /usr/share/harbour-voxelibre/minetest.conf "$USER_PATH/minetest.conf" 2>/dev/null || true
    fi
fi
if [ ! -f "$USER_PATH/minetest.conf" ]; then
    printf 'video_driver = ogles2\nfullscreen = true\n' > "$USER_PATH/minetest.conf"
    apply_check_overrides "$USER_PATH/minetest.conf"
    echo "ADVARSEL: seedede minimal minetest.conf i $USER_PATH"
fi

# Gammel debug.txt væk, så analysen kun ser denne kørsel.
mv "$DEBUG_TXT" "$DEBUG_TXT.kubbi-pre" 2>/dev/null || true

# Sørg for at ingen gammel luanti hænger og slås om GPU'en.
# NB: brug -9 — SIGTERM kan crashe libhybris' exit-path (ServerWaylandBuffer
# use-after-free, set i Malmfeida release 20), så vi aldrig får falsk FAIL.
if command -v pkill >/dev/null 2>&1; then
    pkill -9 -f '/usr/bin/luanti' 2>/dev/null
    sleep 1
fi

if [ ! -x /usr/bin/luanti ]; then
    echo "FEJL: /usr/bin/luanti findes ikke — pakken luanti ikke installeret korrekt." >&2
    echo "FEJL: /usr/bin/luanti mangler" > "$RAPPORT"
    exit 1
fi

echo "[4/5] Kører ${GAMEID} højst ${RUN_SECS}s med --go (verden loades straks; ingen 'timeout' på SFOS) ..."
# Software-GL (Mesa llvmpipe i privat bundt — rører ikke Mali/libhybris) er
# standard: samme auto-detektion som packaging/launch.sh. KUBBI_SOFTGL=0 tvinger
# den gamle Mali/libhybris-sti.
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
    echo "software-GL (llvmpipe) aktiv: LD_LIBRARY_PATH=$SOFTGL_DIR"
else
    echo "software-GL ikke fundet — kører på system-EGL (Mali/libhybris); KUBBI_SOFTGL=0 for samme valg"
fi
# Kør luanti direkte (samme env som launch.sh sætter) så KUBBI_CHECK_GAMEID virker.
export MINETEST_USER_PATH="$USER_PATH"
export SDL_VIDEODRIVER=wayland
export SDL_TOUCH_MOUSE_EVENTS=0
export SDL_MOUSE_TOUCH_EVENTS=0
mkdir -p "$USER_PATH"
(cd "$USER_PATH" && exec /usr/bin/luanti --gameid "$GAMEID" --config "$USER_PATH/minetest.conf" --go) > "$RUN_LOG" 2>&1 &
PID=$!
i=0
while [ "$i" -lt "$RUN_SECS" ] && kill -0 "$PID" 2>/dev/null; do
    sleep 1
    i=$((i + 1))
    if [ $((i % 10)) -eq 0 ]; then
        echo "  ... ${i}s gået, processen lever stadig"
    fi
done
ALIVE=nej
if kill -0 "$PID" 2>/dev/null; then
    ALIVE=ja
    # kill -9 (ikke TERM): libhybris' nedlukning kan crashe med SIGSEGV —
    # det er luk-ned-støj, ikke et spil-crash (Malmfeida release 20/21).
    kill -9 "$PID" 2>/dev/null
fi
wait "$PID" 2>/dev/null
EXIT_KODE=$?

# Verden kan være oprettet under kørslen (auto-created default world ved --go)
HAS_WORLD_POST=nej
if [ -n "$(ls -A "$USER_PATH/worlds" 2>/dev/null)" ]; then
    HAS_WORLD_POST=ja
fi

# Gendan config-backup.
if [ -n "$CONF_BAK" ]; then
    mv "$CONF_BAK" "$USER_PATH/minetest.conf"
fi

echo "[5/5] Analyserer debug.txt ..."
# Fald tilbage til den rå kørselslog (samme indhold som debug.txt) — ALDRIG til
# en muligvis forældet debug.txt fra en anden/sti (~/.minetest).
[ -f "$DEBUG_TXT" ] || DEBUG_TXT="$RUN_LOG"
crash=$(grep -Eic 'assertion|Forudsætningen|SIGABRT|SIGSEGV|Segmentation fault|[Aa]borted|core dumped' "$DEBUG_TXT" 2>/dev/null)
crash=${crash:-0}
texfail=$(grep -c 'texture not created' "$DEBUG_TXT" 2>/dev/null)
texfail=${texfail:-0}
joined=nej
if grep -qE 'joins game|TOCLIENT_MOVE_PLAYER|World created|Automatically selecting world|ACTION\[Server' "$DEBUG_TXT" 2>/dev/null; then
    joined=ja
fi

if [ "$ALIVE" = ja ] && [ "$EXIT_KODE" != "134" ] && [ "$EXIT_KODE" != "139" ] && [ "$crash" -eq 0 ] \
   && { [ "$joined" = ja ] || { [ "$HAS_WORLD" = nej ] && [ "$HAS_WORLD_POST" = nej ]; } }; then
    resultat=PASS
else
    resultat=FAIL
fi

if [ "$ALIVE" = ja ]; then s1="OK (levede efter ${RUN_SECS}s, exit=$EXIT_KODE ved dræb)"; else s1="FEJL — døde før tiden (exit=$EXIT_KODE)"; fi
if [ "$crash" -eq 0 ]; then s2="OK (0 fundet)"; else s2="CRASH-markører fundet: $crash"; fi
if [ "$HAS_WORLD" = nej ] && [ "$HAS_WORLD_POST" = nej ]; then s3="sprunget over (ingen verden oprettet)"; elif [ "$joined" = ja ]; then s3="OK"; else s3="FEJL — verden blev ikke joinet"; fi

sidste=$(tail -n 5 "$DEBUG_TXT" 2>/dev/null)

# Skriv KERNERAPPORTEN med det samme, så resultatet altid ligger på disken —
# også hvis vi afbrydes ved kodeordsprompten til dmesg nedenfor.
{
    echo "=============================================================="
    echo " RAPPORT — VoxeLibre on-device check, Jolla Phone 2026"
    echo "=============================================================="
    echo "Dato:        $(date '+%Y-%m-%d %H:%M:%S')"
    echo "RPMs:        $ENGINE_NAME + $GAME_NAME"
    echo "Spil:        $GAMEID"
    echo "User path:   $USER_PATH"
    echo "Installeret: $INSTALLED"
    echo "Kørsel:      exit=$EXIT_KODE efter højst ${RUN_SECS}s (137=KILL efter tiden=kørte stabilt; dræbes med -9 fordi TERM kan crashe libhybris ved nedlukning; 134=SIGABRT; 139=SIGSEGV)"
    echo "Verden:      findes før=${HAS_WORLD} efter=${HAS_WORLD_POST} (migreret fra ~/.minetest: ${MIGRERET}), joinet: ${joined}"
    echo "Overrides:   windowed=${KUBBI_CHECK_WINDOWED:-0} smallwin=${KUBBI_CHECK_SMALLWIN:-0} vsync=${KUBBI_CHECK_VSYNC:-0} no_rtt=${KUBBI_CHECK_NO_RTT:-0} nulldrv=${KUBBI_CHECK_NULLDRV:-0} softgl=${KUBBI_SOFTGL:-0} keep_conf=${KUBBI_CHECK_KEEP_CONF:-0}"
    echo
    echo "[1] Process overlevde hele kørslen ..... $s1"
    echo "[2] Ingen assertion/SIGABRT/SIGSEGV ... $s2"
    echo "[3] Verden loadet uden crash ........... $s3"
    echo "[4] 'texture not created'-advarsler ... $texfail (info: enkelte kan stadig forekomme ved GPU-OOM uden crash efter fix)"
    echo
    echo "--- sidste 5 linjer i debug.txt ---"
    if [ -n "$sidste" ]; then echo "$sidste"; else echo "(ingen debug.txt)"; fi
    echo
    echo "--------------------------------------------------------------"
    echo " SAMLET RESULTAT: $resultat"
    echo "=============================================================="
} > "$RAPPORT"

# --- Miljø (altid med i rapporten): GL-stack på enheden ---
{
    echo
    echo "--- GL-stack på enheden ---"
    echo "[rpm -qa mesa/hybris/egl/gles]"
    rpm -qa 2>/dev/null | grep -iE 'mesa|hybris|egl|gles' | head -n 15
    echo "[ls /usr/lib64 (egl/gles/hybris)]"
    ls /usr/lib64/ 2>/dev/null | grep -iE '^lib(egl|gles|hybris)' | head -n 15
    echo "[pkcon search mesa]"
    pkcon search mesa 2>/dev/null | head -n 8
} >> "$RAPPORT"

# --- Udvidet automatisk diagnostik ved FAIL ---
if [ "$resultat" = "FAIL" ]; then
    # Fælles conf til diagnostik-kørslerne (samme overrides som hovedkørslen).
    cp /usr/share/harbour-voxelibre/minetest.conf /tmp/minetest-gdb.conf 2>/dev/null || true
    echo "opengl_debug = true" >> /tmp/minetest-gdb.conf
    apply_check_overrides /tmp/minetest-gdb.conf
    # 0) GL-trace: kør igen med LD_PRELOAD=kubbi-gltrace.so — loggen viser
    # præcis HVILKET GL/EGL-kald der går ind i Mali vendor-blob'en og dør
    # (sidste "->" uden "<-" + "CRASH sig=.. last=.." linje).
    if [ "${KUBBI_CHECK_GLTRACE:-1}" = "1" ] && [ -f /usr/lib64/kubbi-gltrace.so ]; then
        echo "GL-trace: kører igen med LD_PRELOAD=kubbi-gltrace.so (højst ${RUN_SECS}s) ..."
        pkill -9 -f '/usr/bin/luanti' 2>/dev/null
        sleep 1
        rm -f /tmp/kubbi-gltrace.log
        export MINETEST_USER_PATH="$USER_PATH"
        export SDL_VIDEODRIVER=wayland
        export LD_PRELOAD=/usr/lib64/kubbi-gltrace.so
        export KUBBI_GLTRACE=/tmp/kubbi-gltrace.log
        (cd "$USER_PATH" && exec /usr/bin/luanti --gameid "$GAMEID" --config /tmp/minetest-gdb.conf --go) > /tmp/voxelibre-trace-run.log 2>&1 &
        TPID=$!
        i=0
        while [ "$i" -lt "$RUN_SECS" ] && kill -0 "$TPID" 2>/dev/null; do sleep 1; i=$((i + 1)); done
        kill -9 "$TPID" 2>/dev/null
        wait "$TPID" 2>/dev/null
        TEC=$?
        unset LD_PRELOAD KUBBI_GLTRACE
        pkill -9 -f '/usr/bin/luanti' 2>/dev/null
        {
            echo
            echo "--- GL-trace (LD_PRELOAD=kubbi-gltrace.so) — exit=$TEC, $(wc -l < /tmp/kubbi-gltrace.log 2>/dev/null || echo 0) spor-linjer i /tmp/kubbi-gltrace.log ---"
            echo "-- CRASH-linje(r) --"
            grep 'CRASH' /tmp/kubbi-gltrace.log 2>/dev/null | tail -n 3
            echo "-- sidste 40 spor-linjer før crash --"
            tail -n 40 /tmp/kubbi-gltrace.log 2>/dev/null
            echo "-- sidste 5 '->' kald (potentielt crash-kald) --"
            grep -E '^[0-9]+ t[0-9]+ ->' /tmp/kubbi-gltrace.log 2>/dev/null | tail -n 5
            echo "-- første glGetError/eglGetError != OK --"
            grep -E 'glGetError=0x[1-9a-f]|eglGetError=0x3' /tmp/kubbi-gltrace.log 2>/dev/null | head -n 5
            echo "-- første glGenTextures med id=0 (context død) --"
            grep -E 'glGenTextures ids=0,' /tmp/kubbi-gltrace.log 2>/dev/null | head -n 3
        } >> "$RAPPORT"
    fi
    # 1) gdb: signal + faultende instruction (x/i $pc) + memory mappings + bt
    if [ "${KUBBI_CHECK_GDB:-1}" = "1" ] && command -v gdb >/dev/null 2>&1; then
        echo "Crash — kører gdb-diagnose (x/i \$pc + mappings + bt, højst 90s) ..."
        export MINETEST_USER_PATH="$USER_PATH"
        export SDL_VIDEODRIVER=wayland
        gdb -batch -ex 'set pagination off' -ex run -ex 'x/i $pc' -ex 'x/8i $pc-16' \
            -ex 'info symbol $pc' -ex 'info registers' -ex 'info proc mappings' -ex 'bt 25' \
            --args /usr/bin/luanti --gameid "$GAMEID" --config /tmp/minetest-gdb.conf --go \
            > /tmp/voxelibre-gdb.log 2>&1 &
        GPID=$!
        j=0
        while [ "$j" -lt 90 ] && kill -0 "$GPID" 2>/dev/null; do
            sleep 1
            j=$((j + 1))
        done
        kill -9 "$GPID" 2>/dev/null
        pkill -9 -f '/usr/bin/luanti' 2>/dev/null
        wait "$GPID" 2>/dev/null
        {
            echo
            echo "--- gdb ved crash: signal / instruction / registre / symbol / bt ---"
            grep -E 'received signal|=>|in section|^x[0-9]+ +0x|^pc +0x|#[0-9]+ ' /tmp/voxelibre-gdb.log 2>/dev/null | head -n 70
            echo "-- bt med modul+offset (fra mappings) --"
            resolve_frames /tmp/voxelibre-gdb.log | tee /tmp/kubbi-frames.$$
            echo "-- symbol + disasm ved crash-frames #0/#1 (gdb på selve filen) --"
            grep -E '^#[01] ' /tmp/kubbi-frames.$$ 2>/dev/null | while read -r nr addr arrow loc; do
                case "$loc" in
                    *" + 0x"*)
                        f=${loc% + *}; off=${loc##* + }
                        case "$f" in
                            /*) echo "== $nr $f + $off =="; disasm_at "$f" "$off" ;;
                        esac
                        ;;
                esac
            done
            rm -f /tmp/kubbi-frames.$$
            echo "-- mappings (hybris/EGL/GLES/mali/luanti) --"
            grep -iE 'libhybris|libEGL|libGLES|mali|luanti' /tmp/voxelibre-gdb.log 2>/dev/null | head -n 20
        } >> "$RAPPORT"
    fi
    # 2) run-log omkring første 'texture not created' + head/tail
    {
        echo
        echo "--- run-log omkring første 'texture not created' ---"
        n=$(grep -m1 -n 'texture not created' "$RUN_LOG" 2>/dev/null | cut -d: -f1)
        if [ -n "$n" ] && [ "$n" -gt 1 ]; then
            lo=$(( n > 12 ? n - 12 : 1 ))
            sed -n "${lo},${n}p" "$RUN_LOG" 2>/dev/null
        fi
        echo "--- GL-fejl (opengl_debug) omkring første 'texture not created' ---"
        if [ -n "$n" ] && [ "$n" -gt 1 ]; then
            lo=$(( n > 20 ? n - 20 : 1 ))
            sed -n "${lo},${n}p" "$RUN_LOG" 2>/dev/null | grep -iE 'GL:|ERROR|WARNING' | head -n 20
        fi
        echo "--- run-log head/tail ---"
        head -n 2 "$RUN_LOG" 2>/dev/null
        tail -n 3 "$RUN_LOG" 2>/dev/null
    } >> "$RAPPORT"
fi

# --- GLES2-probe (hvis engine-RPM'en shipper den): kan telefonen overhovedet
# oprette GL-objekter i en frisk kontekst? Kører EFTER spillet, så proben ikke
# selv optager en Mali AS-slot før spillet starter. ---
if [ -x /usr/bin/kubbi-gles2-probe ]; then
    {
        echo
        echo "--- kubbi-gles2-probe (minimal GLES2 smoke test) ---"
        SDL_VIDEODRIVER=wayland /usr/bin/kubbi-gles2-probe 2>&1 | head -n 30
    } >> "$RAPPORT"
    # Probe-matrix: bisekt hvilken faktor der dræber Mali-contexten ved
    # world-join i luanti (fullscreen/attrs/vsync/burst/RTT/frames). Én
    # kompakt linje pr. mode; exit 139 = crash reproduceret i den mode.
    if [ "${KUBBI_CHECK_PROBE_MATRIX:-1}" = "1" ] && \
       SDL_VIDEODRIVER=wayland /usr/bin/kubbi-gles2-probe --modes 2>/dev/null | grep -q 'PROBE_MODES yes'; then
        echo "[probe-matrix] kører modes (hver højst 12s) ..."
        {
            echo
            echo "--- kubbi-gles2-probe MATRIX (én linje pr. mode; exit 139 = SIGSEGV reproduceret) ---"
            run_probe_mode() {
                # $1 = label, resten = env-assignments; output til fil så et
                # hængende barn ikke holder en pipe åben efter kill -9
                lbl="$1"; shift
                tmpf="/tmp/kubbi-probe-mode.$$"
                env SDL_VIDEODRIVER=wayland "$@" /usr/bin/kubbi-gles2-probe >"$tmpf" 2>&1 &
                p=$!
                i=0
                while [ $i -lt 12 ] && kill -0 $p 2>/dev/null; do sleep 1; i=$((i+1)); done
                kill -9 $p 2>/dev/null
                wait $p 2>/dev/null
                ec=$?
                summary=$(grep -E 'mode:|ntex_done|frames_done|FIRSTFAIL|CTXDEAD|PROBE RESULT|FAIL Create' "$tmpf" 2>/dev/null | head -n 6 | tr '\n' ' | ')
                rm -f "$tmpf"
                printf '  %-14s exit=%-3s %s\n' "$lbl" "$ec" "$summary"
            }
            run_probe_mode base
            run_probe_mode full        PROBE_LABEL=full        PROBE_FULLSCREEN=1 PROBE_HIDDEN=0 PROBE_HIGHDPI=1
            run_probe_mode full_attrs  PROBE_LABEL=full_attrs  PROBE_FULLSCREEN=1 PROBE_HIDDEN=0 PROBE_HIGHDPI=1 PROBE_RGB=8 PROBE_ALPHA=0 PROBE_DEPTH=24 PROBE_STENCIL=0
            run_probe_mode full_vsync  PROBE_LABEL=full_vsync  PROBE_FULLSCREEN=1 PROBE_HIDDEN=0 PROBE_HIGHDPI=1 PROBE_RGB=8 PROBE_ALPHA=0 PROBE_DEPTH=24 PROBE_STENCIL=0 PROBE_VSYNC=1
            run_probe_mode burst       PROBE_LABEL=burst       PROBE_NTEX=2800
            run_probe_mode full_burst  PROBE_LABEL=full_burst  PROBE_FULLSCREEN=1 PROBE_HIDDEN=0 PROBE_HIGHDPI=1 PROBE_RGB=8 PROBE_ALPHA=0 PROBE_DEPTH=24 PROBE_STENCIL=0 PROBE_NTEX=2800
            run_probe_mode frames      PROBE_LABEL=frames      PROBE_FULLSCREEN=1 PROBE_HIDDEN=0 PROBE_HIGHDPI=1 PROBE_RGB=8 PROBE_ALPHA=0 PROBE_DEPTH=24 PROBE_STENCIL=0 PROBE_RTT=1 PROBE_SWAPS=30
            run_probe_mode luanti_like PROBE_LABEL=luanti_like PROBE_FULLSCREEN=1 PROBE_HIDDEN=0 PROBE_HIGHDPI=1 PROBE_RGB=8 PROBE_ALPHA=0 PROBE_DEPTH=24 PROBE_STENCIL=0 PROBE_VSYNC=0 PROBE_NCTX=4 PROBE_NTEX=2800 PROBE_RTT=1 PROBE_SWAPS=30
            run_probe_mode nctx4       PROBE_LABEL=nctx4       PROBE_NCTX=4 PROBE_SWAPS=5
        } >> "$RAPPORT"
    fi
fi

# --- Mali-linjer fra dmesg + debugfs (altid; root-frit først, så devel-su) ---
trap 'echo; echo "Afbrudt — rapport ligger allerede i $RAPPORT"; exit 130' INT
echo "[5/5] Henter Mali-linjer fra dmesg (tast kodeord hvis spurgt; Ctrl+C = spring over) ..."
mali=$(dmesg 2>/dev/null | grep -iE 'mali|fault|hang|reset' | tail -n 15)
if [ -z "$mali" ]; then
    mali=$(devel-su dmesg 2>/dev/null | grep -iE 'mali|fault|hang|reset' | tail -n 40) || mali=""
fi
{
    echo
    echo "--- Mali-linjer fra dmesg ---"
    if [ -n "$mali" ]; then echo "$mali"; else echo "(ingen — dmesg ikke læsbar uden root)"; fi
    echo
    echo "--- Mali boot-log + debugfs (root: AS-slots, contexts, memory) ---"
    devel-su sh -c 'dmesg 2>/dev/null | grep -i mali | head -n 12; echo "--- debugfs ---"; ls /sys/kernel/debug/mali0/ 2>/dev/null; for f in /sys/kernel/debug/mali0/*; do [ -f "$f" ] && { echo "== $f"; head -n 6 "$f" 2>/dev/null; }; done 2>/dev/null | head -n 50' 2>/dev/null || echo "(kunne ikke hente debugfs)"
} >> "$RAPPORT"
trap - INT

echo
echo "=== KOPIÉR FRA HER (kopiér blokken ind i chat/PR/issue) ==="
cat "$RAPPORT"
echo "=== KOPIÉR TIL HER ==="
echo
echo "Fuld kørselslog: $RUN_LOG — rapport også gemt på enheden: $RAPPORT"
[ "$resultat" = "PASS" ]
# __KUBBI_SCRIPT_EOF__

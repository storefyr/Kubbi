# Kubbi — VoxeLibre on Sailfish OS

Packages the [VoxeLibre](https://codeberg.org/VoxeLibre/VoxeLibre) survival
sandbox game (a [Luanti](https://www.luanti.org/) game) for Sailfish OS,
targeted at the **Jolla Phone (2026)** (aarch64, Sailfish OS 5.2).

VoxeLibre is not a standalone game — it is game *data* that runs on the Luanti
engine. This repository therefore produces three RPMs:

| Package | Contents |
|---|---|
| `luanti` | Luanti 5.12.0 client engine, built with the SDL2/Wayland backend and the OpenGL ES 2 renderer (`/usr/bin/luanti`, `/usr/share/luanti`) |
| `harbour-voxelibre` | VoxeLibre 0.92.3 game data in `/usr/share/luanti/games/voxelibre`, plus a launcher icon, desktop file and a phone-friendly default config |
| `kubbi-softgl` | Mesa **llvmpipe** software-GL in a private bundle (`/usr/share/kubbi-softgl/lib`) — the default render path, see below |

## Rendering: software-GL (llvmpipe) by default — the Mali/libhybris EGL is bypassed

On Jolla Phone 2026 the Mali GPU stack via libhybris is unstable: creating a GL
context for a real Wayland window SIGSEGVs inside libhybris/Mali at world join
(reproduced on-device with `kubbi-gles2-probe`, `kubbi-gltrace.so` and
gdb — see PR #1). The stable path on this phone is the one proven by
`storefyr/Fastgrundr`: never load the GPU driver; render on the CPU and present
via wl_shm.

`kubbi-softgl` therefore bundles the SFOS `mesa-llvmpipe-*` libraries into a
**private** prefix (they must NOT be installed system-wide — they overwrite
libhybris' `libEGL.so.1` and can break Lipstick). `launch.sh` prepends
`/usr/share/kubbi-softgl/lib` to `LD_LIBRARY_PATH` and sets
`LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe MESA_LOADER_DRIVER_OVERRIDE=swrast
LIBGL_DRIVERS_PATH=... EGL_PLATFORM=wayland`, so Luanti's GLES2 renderer gets a
pure-CPU Mesa context and Mesa's Wayland EGL platform presents frames through
wl_shm. `KUBBI_SOFTGL=0` forces the old Mali/libhybris path for comparison.

Trade-off: CPU rendering is slower than the GPU would be; the default
`minetest.conf` keeps resolution (`undersampling = 2`), view distance and
effects low to compensate.

## Installing on the phone

1. Enable "allow untrusted software" in **Settings → System → Security**
   (or install [Storeman](https://openrepos.net/content/feeruvang/storeman)).
2. Copy both RPMs to the phone and install them. Use `rpm --replacepkgs` so a
   new release also replaces an installed build with the same version number
   (`pkcon install-local` alone would report "already installed" and keep the
   old binary):

   ```sh
   devel-su rpm -Uvh --replacepkgs luanti-*.aarch64.rpm harbour-voxelibre-*.noarch.rpm
   # fallback: devel-su pkcon install-local <begge .rpm-filer>
   ```

   Or from the CI artifacts / a release: download both `.rpm` files and install
   them the same way — or just use the one-command installer below.
3. Start **VoxeLibre** from the app grid. On first start the launcher creates
   `~/.local/share/luanti/minetest.conf` with GLES2/fullscreen/touch defaults.
   Worlds, screenshots and settings live in `~/.local/share/luanti/`.

## Testing on the phone (one command, no copy-paste middleman)

Two on-device scripts (pattern borrowed from `storefyr/Fastgrundr`) make the
phone test itself and print a copy-friendly report. In the phone's terminal:

```sh
# Install the latest release (both RPMs). If the release is not published
# yet, the script waits and retries every 12 s. Give a tag to test a
# specific release:
curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/main/scripts/install.sh | sh
curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/main/scripts/install.sh | sh -s -- v0.1.4

# Full check: install + launch the game for RUN_SECS (default 40) with --go
# (the world loads immediately) + analyse debug.txt for crashes (assertion /
# SIGABRT / SIGSEGV / "texture not created") + verify the world was joined,
# then print a PASS/FAIL report between === KOPIÉR FRA HER === / === KOPIÉR TIL HER ===
curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/main/scripts/on-device-check.sh | sh
```

# Isolation test (engine vs. game content): run Luanti's built-in devtest
# game (shipped in the engine RPM since v0.1.9) in a FRESH user path so the
# existing VoxeLibre world is not involved:
#   curl -fsSL https://raw.githubusercontent.com/storefyr/Kubbi/main/scripts/on-device-check.sh -o /tmp/kubbi-check.sh && \
#     KUBBI_CHECK_GAMEID=devtest KUBBI_CHECK_USER_PATH=/tmp/kubbi-devtest sh /tmp/kubbi-check.sh v0.1.9
# devtest PASS + voxelibre FAIL => the game content volume (textures/mods) is
# the trigger; devtest FAIL too => the engine/GL stack on the phone is.
#
# The engine RPM also ships /usr/bin/kubbi-gles2-probe (packaging/
# kubbi-gles2-probe.c): a minimal SDL2+GLES2 smoke test that reports whether
# the phone can create GL objects at all (glGenTextures/glGenBuffers/FBO/
# draw/swap) in a fresh context. The check script runs it automatically after
# the game and — on probes that support it — a "matrix" of env-driven modes
# (fullscreen, GL attrs, vsync, throwaway contexts, 2800-texture burst, RTT,
# 30 draw+swap frames) to bisect which factor kills the Mali context at
# world join; one compact line per mode, exit 139 = SIGSEGV reproduced.
# Run it manually with:
#   SDL_VIDEODRIVER=wayland /usr/bin/kubbi-gles2-probe
#   PROBE_FULLSCREEN=1 PROBE_HIDDEN=0 PROBE_RGB=8 PROBE_ALPHA=0 PROBE_DEPTH=24 \
#     PROBE_NTEX=2800 PROBE_RTT=1 PROBE_SWAPS=30 \
#     SDL_VIDEODRIVER=wayland /usr/bin/kubbi-gles2-probe
# Extra game knobs: KUBBI_CHECK_SMALLWIN=1 (320x240 window like the probe),
# KUBBI_CHECK_VSYNC=1 (vsync=true), KUBBI_CHECK_PROBE_MATRIX=0 (skip matrix).
#
# The engine RPM also ships %{_libdir}/kubbi-gltrace.so (packaging/
# kubbi-gltrace.c): an LD_PRELOAD shim that logs every GL/EGL call (also via
# SDL_GL_GetProcAddress/eglGetProcAddress overrides, so IrrlichtMt's function
# pointers are traced too). On FAIL the check reruns the game with it and the
# report shows the CRASH line and the last "->call" — i.e. exactly which GL
# call enters the Mali vendor blob and SIGSEGVs. Manual use:
#   LD_PRELOAD=/usr/lib64/kubbi-gltrace.so KUBBI_GLTRACE=/tmp/t.log \
#     /usr/bin/luanti --config ~/.local/share/luanti/minetest.conf --go
# KUBBI_CHECK_NULLDRV=1 runs the game with video_driver=null (no GL at all) to
# isolate "crash is in the GL/vendor path" vs "crash is in engine logic".
# On FAIL the check automatically runs gdb (signal, faulting instruction,
# registers, `info symbol`, backtrace resolved to module+offset via mappings)
# and appends Mali dmesg lines to the report.

The scripts re-exec themselves with stdin from `/dev/tty`, so `devel-su` can
still ask for the password even when piped (`curl | sh`); if the piped copy
was truncated by a bad connection, the script re-downloads a complete copy
(EOF marker check) and aborts safely instead of running a broken script.
Installs use `rpm -Uvh --replacepkgs` so re-releases with the same package
version still replace the old binary, and `rpm -q` verifies afterwards that
both packages really are installed. SFOS has no `timeout` command, so the
check runs the game in the background and kills it after `RUN_SECS` seconds.
PASS requires the process to survive the whole run with no crash markers and
the world to be joined; the report is also saved on the device at
`/tmp/voxelibre-check-rapport.txt`, and the exit code is 0 only on PASS (so
it can gate CI). `tools/collect-crash-logs.sh` remains available for deeper
crash diagnostics (gdb backtrace + Mali dmesg lines).

## Building

The engine is a C++ CMake project and must be cross-compiled with the Sailfish
SDK for `aarch64`. Two options:

### GitHub Actions (easiest)

Push to `main` (or open a PR) — the workflow in
`.github/workflows/build-rpm.yml` builds both RPMs against the
`SailfishOS-5.1.0.11-aarch64` target using the Platform SDK in Docker, and
uploads them as artifacts. (Apps built against the 5.1 target run on
Sailfish OS 5.2.)

### Locally with the Sailfish SDK

```sh
# one-time: install the Sailfish SDK and the aarch64 target
sfdk tooling install SailfishOS-5.1.0.11-aarch64
sfdk target install SailfishOS-5.1.0.11-aarch64

# then, from the repo root:
sfdk engine exec sh tools/build-rpms.sh
```

RPMs are written to `./RPMS/`.

### Locally with Docker

```sh
docker build -t kubbi-sailfish-sdk .
docker run --rm -v "$PWD":/home/mersdk/kubbi -w /home/mersdk/kubbi \
    kubbi-sailfish-sdk sh tools/build-rpms.sh
```

## How it fits together

- `rpm/luanti.spec` — engine. Builds with `-DENABLE_GLES2=ON
  -DENABLE_OPENGL=OFF -DENABLE_OPENGL3=OFF -DUSE_SDL2=ON` because Sailfish
  (Wayland + libhybris) only provides OpenGL ES. No Sailfish target ships
  LuaJIT or jsoncpp, so the engine uses its bundled Lua 5.1 interpreter and
  bundled jsoncpp (slower Lua, fully functional). Because the Jolla Phone's
  Mali-G610 under libhybris can fail `glGen*` allocations under load (which
  made IrrlichtMt's `assert()` SIGABRT on world load), all asserts in
  `irr/src` are compiled out (`SFL_ASSERT` no-op + `-DNDEBUG`), and the
  texture-cache `assert(name != 0)` is replaced with a graceful early return.
- `tools/downscale-textures.sh` — CI shrinks VoxeLibre's in-game textures to
  max 16×16 px before building the game RPM (Luanti creates one GL texture
  per PNG, ~2874 files; the allocation burst on world load was killing the
  GL context on the phone).
- `rpm/harbour-voxelibre.spec` — game data (noarch). Installs the VoxeLibre
  tree into the engine's games directory.
- `packaging/launch.sh` — launcher run from the icon. Seeds a default
  `minetest.conf` (GLES2, fullscreen, touch controls, conservative view
  distance) on first start, then runs
  `luanti --gameid voxelibre --config ~/.local/share/luanti/minetest.conf`.
- `packaging/harbour-voxelibre.desktop` — uses
  `X-Nemo-Application-Type=no-invoker` and `[X-Sailjail] Sandboxing=Disabled`,
  the proven pattern for fullscreen SDL2 games on Sailfish (sailjail cannot
  sandbox a shell-script `Exec`).
- `packaging/minetest.conf` — the first-start default config.
- `icons/hicolor/*/apps/harbour-voxelibre.png` — launcher icons derived from
  VoxeLibre's `menu/icon.png`.
- `scripts/install.sh` — on-device one-liner: download + install both RPMs
  from the latest (or a given tag) GitHub release.
- `scripts/on-device-check.sh` — on-device one-liner: install + run + analyse
  + copy-friendly PASS/FAIL report (see "Testing on the phone").
- `tools/collect-crash-logs.sh` — deeper on-device crash diagnostics (gdb
  backtrace, debug.txt tail, Mali dmesg, active graphics config).

## Known limitations / TODO

- **Orientation**: the Jolla Phone (2026) is a portrait device and the Wayland
  compositor hands out a portrait surface. Luanti currently renders in the
  native orientation; landscape/rotation handling (as done by e.g.
  `smatkovi/0ad-sailfish` with a self-rotation patch) is not implemented yet.
- **Touch controls** are enabled via `touch_controls = true`; in-game
  playability on the phone still needs on-device testing.
- **LuaJIT**: not packaged for Sailfish OS, so mods run on the bundled Lua
  5.1 interpreter (correct, but slower than LuaJIT).
- **Performance**: defaults are conservative (view distance 60). Tweak
  `~/.local/share/luanti/minetest.conf` to taste.
- The build has not yet been verified on-device; CI builds and structurally
  validates the RPMs, but the real test is `scripts/on-device-check.sh` on
  the phone.

## Distribution

The specs are Chum-ready (metadata block in `%description`, spec in `rpm/`,
see [sailfishos-chum/main](https://github.com/sailfishos-chum/main)). To
submit, add an `rpm/_service` file with a `tar_git` service pointing at this
repository and create the package on <https://build.sailfishos.org/>.

## License

Packaging: [GPL-3.0](LICENSE). Luanti: LGPL-2.1-or-later. VoxeLibre: GPL-3.0-or-later
(media under CC-BY-SA-4.0, see the game's `LEGAL.md`).

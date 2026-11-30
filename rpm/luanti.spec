%define luanti_version 5.12.0
%global debug_package %{nil}
# Keep .symtab in the binary (test builds): lets gdb on the phone resolve
# backtrace frames to function names instead of bare addresses.
%global __strip /bin/true

Name:     luanti
Version:  %{luanti_version}
Release:  2
Summary:  Luanti voxel game engine (client) for Sailfish OS
License:  LGPL-2.1-or-later
URL:      https://www.luanti.org/
# The GitHub tag archive contains IrrlichtMt (irr/) and bundled
# Lua/mini-gmp/jsoncpp in lib/, so no submodules are needed.
# SHA256 of the tarball:
#   ec853ac6a0020a38da9e9cecf51717d5b86de70a2e073843abeeeca943f9eac9
Source0:  https://github.com/luanti-org/luanti/archive/refs/tags/%{luanti_version}.tar.gz
# Minimal SDL2+GLES2 smoke test shipped as /usr/bin/kubbi-gles2-probe:
# checks on-device whether glGenTextures/glGenBuffers/FBO/draw/swap work at
# all in a fresh context (they return 0 / crash in luanti at world join).
# Env-driven modes (PROBE_FULLSCREEN/PROBE_W/H/PROBE_RGB/ALPHA/DEPTH/STENCIL/
# PROBE_VSYNC/PROBE_NCTX/PROBE_NTEX/PROBE_RTT/PROBE_SWAPS) let one binary
# bisect which factor kills the Mali context; `--modes` prints PROBE_MODES.
# Staged into rpm/ by the CI workflows from packaging/.
Source1:  kubbi-gles2-probe.c
# LD_PRELOAD GL/EGL call-tracer shipped as libdir/kubbi-gltrace.so:
# logs every GL/EGL call (incl. via SDL_GL_GetProcAddress overrides) so the
# on-device check can see WHICH call enters the Mali vendor blob and SIGSEGVs
# at world join. Staged into rpm/ by the CI workflows from packaging/.
Source2:  kubbi-gltrace.c
# Replace fatal assert(name != 0) in IrrlichtMt's texture cache with a
# graceful skip. On Sailfish OS (Mali-G610 via libhybris) glGenTextures
# can return 0 under GPU memory pressure when loading heavy texture
# atlases (e.g. VoxeLibre's 2874 textures). The assert caused SIGABRT.

BuildRequires:  cmake
BuildRequires:  gcc-c++
BuildRequires:  make
BuildRequires:  pkgconfig
BuildRequires:  desktop-file-utils
# SDL2 + Wayland/GLES stack (Sailfish SDL2 is built Wayland-only)
BuildRequires:  SDL2-devel
BuildRequires:  pkgconfig(sdl2)
BuildRequires:  pkgconfig(egl)
BuildRequires:  pkgconfig(glesv2)
BuildRequires:  mesa-llvmpipe-libGLESv1-devel
BuildRequires:  pkgconfig(wayland-egl)
BuildRequires:  pkgconfig(wayland-client)
BuildRequires:  pkgconfig(wayland-cursor)
BuildRequires:  pkgconfig(wayland-protocols)
BuildRequires:  pkgconfig(wayland-scanner)
BuildRequires:  pkgconfig(xkbcommon)
BuildRequires:  pkgconfig(libpulse-simple)
# Engine libraries
BuildRequires:  pkgconfig(zlib)
BuildRequires:  pkgconfig(libzstd)
BuildRequires:  pkgconfig(libpng)
# Sailfish ships libjpeg-turbo 1.2.1 whose devel package has no .pc file;
# IrrlichtMt's find_package(JPEG) only needs the headers and library.
BuildRequires:  libjpeg-turbo-devel
BuildRequires:  pkgconfig(freetype2)
BuildRequires:  pkgconfig(libcurl)
# Sailfish's SQLite devel package is named sqlite-devel (ships sqlite3.pc).
BuildRequires:  sqlite-devel
# Sound (Sailfish ships the "OpenAL" package, see sailfishos/libopenal)
BuildRequires:  OpenAL-devel
BuildRequires:  pkgconfig(openal)
BuildRequires:  libvorbis-devel
BuildRequires:  pkgconfig(vorbis)
BuildRequires:  pkgconfig(vorbisfile)
BuildRequires:  libogg-devel
BuildRequires:  pkgconfig(ogg)
# GMP is available on Sailfish. LuaJIT and jsoncpp are not; Luanti falls
# back to its bundled Lua 5.1 interpreter and bundled jsoncpp.
BuildRequires:  gmp-devel

%description
Luanti (formerly Minetest) is an open source voxel game engine. This package
contains the client, built for Sailfish OS with the SDL2/Wayland backend and
the OpenGL ES 2 renderer. Games (such as VoxeLibre) are packaged separately
and installed into /usr/share/luanti/games.

# https://github.com/sailfishos-chum/main/blob/main/Metadata.md
%if 0%{?_chum}
Title: Luanti
Type: desktop-application
PackagedBy: storefyr
Categories:
  - Game
Custom:
  - Repo: https://github.com/luanti-org/luanti
PackageIcon: https://raw.githubusercontent.com/storefyr/Kubbi/refs/heads/main/icons/hicolor/128x128/apps/harbour-voxelibre.png
Links:
  Homepage: https://www.luanti.org/
  Help: https://docs.luanti.org/
  Bugtracker: https://github.com/luanti-org/luanti/issues
%endif

%build
# Apply sed guard manually: mb2 runs rpmbuild --noprep so the Patch0
# directive has no effect. PWD is the project root where rpm/ lives.
cd luanti-%{luanti_version}
# Replace fatal assert(name != 0) in IrrlichtMt's texture cache with a
# graceful early-return. On Sailfish (Mali-G610 via libhybris) glGenTextures
# can return 0 under GPU memory pressure when loading VoxeLibre's 2874
# textures; the assert caused SIGABRT on world load. Fail build if the
# substitution did not apply.
sed -i 's|assert(name != 0);|if (name == 0) return false; /* Sailfish Mali GPU-OOM guard */|' irr/src/COpenGLCoreCacheHandler.h
grep -q 'Sailfish Mali GPU-OOM guard' irr/src/COpenGLCoreCacheHandler.h || { echo 'ERROR: GPU-OOM guard not applied' >&2; exit 1; }
# Targeted guards in the 3D draw path: when a VBO allocation fails
# (glGenBuffers returned 0 under Mali GPU pressure), binding buffer 0 and
# drawing anyway makes the driver dereference a near-null client pointer
# (SIGSEGV, seen on-device as exit 139). Skip the draw instead.
sed -i 's|assert(hwvert->Vbo.exists());|if (!hwvert->Vbo.exists()) return; /* Sailfish: VBO alloc failed, skip draw */|' irr/src/OpenGL/Driver.cpp
sed -i 's|assert(hwidx->Vbo.exists());|if (!hwidx->Vbo.exists()) return; /* Sailfish: same */|' irr/src/OpenGL/Driver.cpp
sed -i 's|assert(QuadIndexVBO.exists());|if (!QuadIndexVBO.exists()) return; /* Sailfish */|' irr/src/OpenGL/Driver.cpp
sed -i 's|assert(6 \* drawCount \* sizeof(u16) <= QuadIndexVBO.getSize());|if (6 * drawCount * sizeof(u16) > QuadIndexVBO.getSize()) return; /* Sailfish: quad VBO missing */|' irr/src/OpenGL/Driver.cpp
grep -q 'VBO alloc failed' irr/src/OpenGL/Driver.cpp || { echo 'ERROR: VBO draw guards not applied' >&2; exit 1; }
# Cap the per-frame texture-upload burst: TextureSource::processQueue()
# drains the whole queue at once (~2800 glGenTextures+glTexImage2D in one
# burst on world join), which floods the Mali command stream and kills the
# GL context mid-burst (SIGSEGV in libhybris afterwards). Spread it over
# frames instead; processQueues() runs every frame.
sed -i 's|while (!m_get_texture_queue.empty()) {|u32 sfl_batch = 0; while (!m_get_texture_queue.empty()) { if (++sfl_batch > 64) break; /* Sailfish: cap texture-upload burst per frame */|' src/client/texturesource.cpp
grep -q 'sfl_batch' src/client/texturesource.cpp || { echo 'ERROR: texture burst cap not applied' >&2; exit 1; }
# Guard TextureBufferOutput::activate(): if the render target could not be
# created (null video driver, or GLES2 whose glGenTextures/glGenFramebuffers
# fail when the Mali context has no address space), render_target stays NULL
# and render_target->setTexture() dereferences it -> SIGSEGV at first 3D frame
# after world join (seen on-device with video_driver=null). Skip instead.
sed -i 's|render_target = driver->addRenderTarget();|render_target = driver->addRenderTarget();\n\tif (!render_target)\n\t\treturn; /* Sailfish: RTT creation failed (null driver or GL without AS) */|' src/client/render/pipeline.cpp
grep -q 'RTT creation failed' src/client/render/pipeline.cpp || { echo 'ERROR: null-RT guard not applied' >&2; exit 1; }
# Also neutralize ALL remaining asserts in IrrlichtMt's sources (e.g.
# COpenGL3DriverBase::drawBuffers asserting hwvert->Vbo.exists()): when the
# Mali GPU under libhybris runs out of address space, glGenBuffers /
# glGenTextures return 0 and any assert would SIGABRT. Asserts are debug
# sanity checks only, so compile them out via a no-op macro.
find irr/src -type f \( -name '*.cpp' -o -name '*.h' \) | while read -r f; do
    { printf '#ifndef SFL_ASSERT\n#define SFL_ASSERT(x) ((void)0) /* Sailfish: irr asserts disabled (Mali GPU-OOM) */\n#endif\n'; cat "$f"; } > "$f.sfl" && mv "$f.sfl" "$f"
    sed -i 's|\bassert(|SFL_ASSERT(|g' "$f"
done
grep -q 'SFL_ASSERT' irr/src/OpenGL/Driver.cpp || { echo 'ERROR: Driver.cpp assert disable failed' >&2; exit 1; }
# GLES2-only: Sailfish (Wayland/libhybris) has no desktop GL. IrrlichtMt
# selects the SDL2 device automatically (USE_SDL2=ON) and therefore needs
# no X11. The runtime driver is chosen with "video_driver = ogles2" in
# minetest.conf. Force -DNDEBUG for the Release config in case the Sailfish
# toolchain omits it (asserts must never abort a release build on device).
%cmake \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_FLAGS_RELEASE="-O2 -DNDEBUG -g" \
    -DCMAKE_CXX_FLAGS_RELEASE="-O2 -DNDEBUG -g" \
    -DBUILD_CLIENT=ON \
    -DBUILD_SERVER=OFF \
    -DBUILD_UNITTESTS=OFF \
    -DBUILD_BENCHMARKS=OFF \
    -DINSTALL_DEVTEST=ON \
    -DENABLE_CURL=ON \
    -DENABLE_GETTEXT=OFF \
    -DENABLE_SOUND=ON \
    -DENABLE_CURSES=OFF \
    -DENABLE_LEVELDB=OFF \
    -DENABLE_POSTGRESQL=OFF \
    -DENABLE_REDIS=OFF \
    -DENABLE_SPATIAL=OFF \
    -DENABLE_PROMETHEUS=OFF \
    -DENABLE_LUAJIT=OFF \
    -DENABLE_LTO=OFF \
    -DENABLE_GLES2=ON \
    -DENABLE_OPENGL=OFF \
    -DENABLE_OPENGL3=OFF \
    -DUSE_SDL2=ON
%cmake_build
# Build the standalone GLES2 probe (uses only SDL2 + GLESv2, no engine code).
gcc -O2 -Wall -o kubbi-gles2-probe "%{SOURCE1}" $(pkg-config --cflags --libs sdl2) -lGLESv2
# Build the LD_PRELOAD GL/EGL call tracer.
gcc -O2 -Wall -shared -fPIC -o kubbi-gltrace.so "%{SOURCE2}" $(pkg-config --cflags sdl2) -ldl

%install
cd luanti-%{luanti_version}
%cmake_install
install -m 0755 kubbi-gles2-probe "%{buildroot}%{_bindir}/kubbi-gles2-probe"
mkdir -p "%{buildroot}%{_libdir}"
install -m 0755 kubbi-gltrace.so "%{buildroot}%{_libdir}/kubbi-gltrace.so"
# We ship our own .desktop/launcher for the game package; drop upstream's
# desktop file, icons, metainfo, docs, man pages, and the legacy minetest
# symlink.
rm -f %{buildroot}%{_datadir}/applications/org.luanti.luanti.desktop
rm -f %{buildroot}%{_bindir}/minetest
rm -rf %{buildroot}%{_datadir}/doc
rm -rf %{buildroot}%{_mandir}
rm -rf %{buildroot}%{_datadir}/icons
rm -rf %{buildroot}%{_datadir}/metainfo
# Games are installed by game packages, not by the engine — but keep
# devtest (INSTALL_DEVTEST=ON): a minimal test game used to isolate
# "any world load dies on this phone" vs "VoxeLibre's texture load".
if [ -d %{buildroot}%{_datadir}/luanti/games/devtest ]; then
    mv %{buildroot}%{_datadir}/luanti/games/devtest /tmp/devtest-keep
    rm -rf %{buildroot}%{_datadir}/luanti/games
    mkdir -p %{buildroot}%{_datadir}/luanti/games
    mv /tmp/devtest-keep %{buildroot}%{_datadir}/luanti/games/devtest
else
    rm -rf %{buildroot}%{_datadir}/luanti/games
fi

%files
%license luanti-%{luanti_version}/LICENSE.txt luanti-%{luanti_version}/COPYING.LESSER
%{_bindir}/luanti
%{_bindir}/kubbi-gles2-probe
%{_libdir}/kubbi-gltrace.so
%{_datadir}/luanti/

%changelog
* Wed Oct 21 2026 storefyr <storefyr@users.noreply.github.com> - 5.12.0-1
- Initial Sailfish OS package: SDL2/Wayland client with OpenGL ES 2 renderer

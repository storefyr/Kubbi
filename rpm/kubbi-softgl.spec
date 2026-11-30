# ============================================================================
# kubbi-softgl.spec — Mesa llvmpipe software-GL runtime (private bundle) for
# VoxeLibre on Sailfish OS / Jolla Phone 2026.
#
# Why: the Mali GPU stack via libhybris SIGSEGVs on this device when a GL
# context is created for a real window / when the world loads (documented in
# PR #1 and in storefyr/Smidr). The stable path on this phone is pure CPU
# rendering presented via wl_shm on Wayland (the Fastgrundr principle), so
# the game gets a Mesa llvmpipe GL context instead of touching the Mali
# driver at all.
#
# The mesa-llvmpipe-* packages must NEVER be installed system-wide: they
# install the same files as libhybris-libEGL/libhybris-libGLESv2 and would
# break Lipstick. This package therefore copies the Mesa libraries into a
# private prefix (/usr/share/kubbi-softgl/lib) that the launcher prepends to
# LD_LIBRARY_PATH; the system libhybris stack stays untouched.
#
# Built inside the Sailfish SDK (mb2/sb2): the BuildRequires below are
# resolved from the SFOS target repos into the disposable build target, where
# mesa-llvmpipe-libEGL legitimately replaces the hybris libEGL.so.1.
# ============================================================================
%global debug_package %{nil}
%define softgl_prefix %{_datadir}/kubbi-softgl

Name:           kubbi-softgl
Version:        1.0
Release:        1
Summary:        Mesa llvmpipe software-GL runtime (private bundle) for Sailfish OS
License:        MIT
URL:            https://github.com/storefyr/Kubbi
# No automatic requires: the bundled libs must not pull system packages;
# everything needed beyond the SFOS base is bundled during the install step.
AutoReqProv:    no

# Kun pakker der findes i SFOS-målrepoerne: libEGL, libGLESv2, libglapi.
# (mesa-llvmpipe-libGL/-libGLESv1 findes ikke i målrepoet; glob-beskyttet
# nedstroms, så libGL.so.1/libGLESv1_CM.so.1 pakkes hvis de alligevel ligger der.)
BuildRequires:  mesa-llvmpipe-libEGL
BuildRequires:  mesa-llvmpipe-libGLESv2
BuildRequires:  mesa-llvmpipe-libglapi
# swrast-driver: SFOS Mesa 24 ligger i libgallium-*.so (ikke swrast_dri.so)
BuildRequires:  mesa-llvmpipe-dri-drivers

%description
Private bundle of the Sailfish OS Mesa llvmpipe libraries (libEGL, libGLESv2,
libGLESv1_CM, libglapi, swrast DRI driver and their non-base dependencies such
as libLLVM) for VoxeLibre on Jolla Phone 2026. The launcher prepends
/usr/share/kubbi-softgl/lib to LD_LIBRARY_PATH and sets LIBGL_ALWAYS_SOFTWARE=1,
so Luanti's GLES2 renderer runs fully on the CPU (llvmpipe) and Mesa's Wayland
EGL platform presents frames via wl_shm — the Mali GPU/libhybris is never
loaded. Do NOT install the mesa-llvmpipe-* packages system-wide; use this
bundle only.

%prep

%build
# Guard: in the build target, libEGL.so.1 must be Mesa (depends on libglapi),
# not libhybris. Fail loudly if the mesa-llvmpipe package did not win the
# file slot.
if ! ldd "%{_libdir}/libEGL.so.1" 2>/dev/null | grep -q glapi; then
    echo "ERROR: %{_libdir}/libEGL.so.1 is not Mesa llvmpipe (libhybris won the slot)" >&2
    ldd "%{_libdir}/libEGL.so.1" >&2 || true
    exit 1
fi
# Guard: a swrast (llvmpipe) driver must exist under libdir. SFOS Mesa >= 24
# ships it inside libgallium-*.so; older Mesa ships dri/swrast_dri.so.
SWRast="$(find "%{_libdir}" \( -name 'libgallium-*.so' -o -name 'swrast_dri.so' \) 2>/dev/null | head -n 1)"
if [ -z "$SWRast" ]; then
    echo "ERROR: no libgallium-*.so / swrast_dri.so under %{_libdir} — mesa-llvmpipe DRI drivers missing" >&2
    exit 1
fi
echo "swrast driver: $SWRast"

%install
D="%{buildroot}%{softgl_prefix}/lib"
mkdir -p "$D" "$D/dri"
# Core GL stack: copy every file matching the soname globs (symlink + real).
for f in libEGL.so.1 libGLESv2.so.2 libGLESv1_CM.so.1 libGL.so.1 libglapi.so.0 libgbm.so.1 libgallium-*.so; do
    for p in "%{_libdir}/$f"*; do
        [ -e "$p" ] || continue
        cp -a "$p" "$D/"
    done
done
# DRI drivers: SFOS Mesa >= 24 keeps swrast inside libgallium-*.so (copied
# above); older Mesa keeps dri/swrast_dri.so — copy both layouts if present.
if [ -d "%{_libdir}/dri" ]; then cp -a "%{_libdir}/dri/"*.so "$D/dri/" 2>/dev/null || true; fi
mkdir -p "$D/gbm"
if [ -d "%{_libdir}/gbm" ]; then cp -a "%{_libdir}/gbm/"*.so "$D/gbm/" 2>/dev/null || true; fi
# Runtime dependencies of the bundled libs that are NOT part of the SFOS base
# system (libLLVM for llvmpipe, libdrm, libexpat, libffi, ...): bundle them
# too, otherwise the bundle is not self-contained on the phone.
BASIC='ld-linux|libc\.so|libm\.so|libmvec|libpthread|libdl\.|librt\.|libgcc_s|libstdc\+\+|libz\.so|libresolv|libutil\.|libhybris'
for lib in "$D"/libEGL.so.1* "$D"/libGL.so.1* "$D"/libGLESv2.so.2* "$D"/libGLESv1_CM.so.1* "$D"/libglapi.so.0* "$D"/libgallium-*.so "$D"/dri/*.so "$D"/gbm/*.so; do
    [ -e "$lib" ] || continue
    ldd "$lib" 2>/dev/null | awk '/=> \// {print $3} /^\// {print $1}' \
        | grep -E '^/usr/lib(64)?/' | grep -vE "$BASIC" | sort -u \
        | while read -r dep; do
            case "$dep" in */libhybris/*) continue ;; esac
            cp -L "$dep" "$D/" || true
        done
done
# Sanity: the bundle must now contain EGL + a swrast driver (libgallium or swrast_dri).
test -e "$D/libEGL.so.1"
ls "$D" "$D/dri" 2>/dev/null | grep -qiE 'gallium|swrast' 
du -sh "%{buildroot}%{softgl_prefix}"

%files
%dir %{softgl_prefix}
%{softgl_prefix}/lib/

%changelog
* Mon Dec 01 2026 storefyr <storefyr@users.noreply.github.com> - 1.0-1
- Initial private Mesa llvmpipe bundle for VoxeLibre on Jolla Phone 2026
  (bypasses the unstable Mali/libhybris EGL stack; wl_shm presentation).

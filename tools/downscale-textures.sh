#!/bin/sh
# ============================================================================
# downscale-textures.sh — shrink VoxeLibre's game textures to max 16x16 px.
#
# Luanti 5.12 creates ONE OpenGL texture per PNG (VoxeLibre ships ~2874).
# On the Jolla Phone 2026 (Mali-G610 via libhybris) the world-load burst of
# glGenTextures/glTexImage2D exhausts the GPU address space and the driver
# kills the GL context ("Could not get a valid AS", glGen* returns 0).
# 16x16 is VoxeLibre's native node-texture size, so this mostly shrinks the
# big doc/logo/mob images and cuts GPU memory per texture by 16-256x.
# Animated (vertically stacked) textures keep their frame count because
# -resize preserves the aspect ratio (frames stay square).
#
# Usage (CI, after extracting the VoxeLibre tarball):
#   sudo apt-get install -y imagemagick
#   sh tools/downscale-textures.sh VoxeLibre-0.92.3/textures
# ============================================================================
set -eu

TEXDIR="${1:?usage: downscale-textures.sh <VoxeLibre textures dir>}"
[ -d "$TEXDIR" ] || { echo "Fejl: $TEXDIR findes ikke" >&2; exit 1; }
command -v mogrify >/dev/null 2>&1 || { echo "Fejl: mogrify (imagemagick) kræves" >&2; exit 1; }

# doc_* and *_logo* are documentation/menu images, not in-game textures —
# keep them at full resolution.
count=$(find "$TEXDIR" -type f \( -name '*.png' -o -name '*.jpg' -o -name '*.bmp' \) \
    ! -name 'doc_*' ! -name '*_logo*' | wc -l)
echo "Downscaler $count teksturer i $TEXDIR til max 16x16 ..."
find "$TEXDIR" -type f \( -name '*.png' -o -name '*.jpg' -o -name '*.bmp' \) \
    ! -name 'doc_*' ! -name '*_logo*' -exec mogrify -resize '16x16>' {} +
echo "Færdig. Størrelse nu: $(du -sh "$TEXDIR" | cut -f1)"

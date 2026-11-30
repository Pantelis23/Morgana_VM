#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build an ApexRift ESP the way tools/make-usb.sh builds the laptop's stick,
# from a READ-ONLY source tree:
#
#   scripts/apexrift-build.sh SRCDIR STAMP OUTDIR [PATCH]
#
# SRCDIR is copied into a scratch tree (SRCDIR itself is never written), PATCH
# applied there if given (`patch -p1`), then that tree's OWN compiler pin (its
# ci/KERNRIFT_PIN) bootstrapped into a cache keyed by the pinned ref,
# ${G815_KRC_CACHE:-~/.cache/morgana-vm/apexrift-krc}/<ref> (on disk, not
# the RAM-backed /tmp: two KernRift trees are ~500 MB), and
# `APEX_STAMP=STAMP run.sh esp`. The ESP (EFI/BOOT/...) is copied to OUTDIR.
#
# KRC_REF=<KernRift commit> builds with that KernRift instead of the pin's --
# compiler and the krc.arx/kr.arx sources both. The laptop's stick of
# 2026-11-09 was built by tools/make-usb.sh from a ci/.krc that then held
# KernRift d8f2a56, not the boot-5 kernel's own pin c2ecc49: with d8f2a56 the
# ESP's three /bin sizes are the report's (krc.arx 1335264; with c2ecc49,
# 1335256), and kernel.img and BOOTX64.EFI are byte-identical either way
# (measured 2026-11-13).
#
# Exit 0 built; 1 the build failed (the log's tail printed); 2 usage.
set -u
SRC="${1:-}"; STAMP="${2:-}"; OUT="${3:-}"; PATCH="${4:-}"
[ -n "$SRC" ] && [ -n "$STAMP" ] && [ -n "$OUT" ] \
    || { echo "usage: $0 SRCDIR STAMP OUTDIR [PATCH]" >&2; exit 2; }
[ -f "$SRC/run.sh" ] && [ -f "$SRC/ci/KERNRIFT_PIN" ] || { echo "apexrift-build: $SRC is not an ApexRift source tree (no run.sh and ci/KERNRIFT_PIN)" >&2; exit 2; }
[ -z "$PATCH" ] || [ -r "$PATCH" ] || { echo "apexrift-build: no patch $PATCH" >&2; exit 2; }
W="$(mktemp -d "${TMPDIR:-/tmp}/morgana-apexbuild-XXXXXX")"
trap 'rm -rf "$W"' EXIT
mkdir "$W/src"
( cd "$SRC" && tar --exclude=./.git --exclude=./ci/.krc --exclude=./build-esp -cf - . ) | tar -x -C "$W/src" \
    || { echo "apexrift-build: could not copy $SRC" >&2; exit 1; }
if [ -n "$PATCH" ]; then
    patch -s -p1 -d "$W/src" < "$PATCH" || { echo "apexrift-build: $PATCH does not apply to $SRC" >&2; exit 1; }
fi
if [ -n "${KRC_REF:-}" ]; then
    sed -i "s/^KERNRIFT_REF=.*/KERNRIFT_REF=$KRC_REF/" "$W/src/ci/KERNRIFT_PIN"
fi
REF="$(sed -n 's/^KERNRIFT_REF=//p' "$W/src/ci/KERNRIFT_PIN")"
[ -n "$REF" ] || { echo "apexrift-build: $SRC's ci/KERNRIFT_PIN names no ref" >&2; exit 1; }
CACHE="${G815_KRC_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/morgana-vm/apexrift-krc}/$REF"
if [ ! -x "$CACHE/kernrift/build/krc2" ]; then
    KRC_BUILD_DIR="$CACHE" bash "$W/src/ci/bootstrap-krc.sh" >"$W/boot.log" 2>&1 \
        || { tail -5 "$W/boot.log" >&2; echo "apexrift-build: could not bootstrap KernRift $REF" >&2; exit 1; }
fi
KTREE="$CACHE/kernrift"
( cd "$W/src" && APEX_STAMP="$STAMP" KRC="$CACHE/kernrift/build/krc2" KERNRIFT="$KTREE" bash run.sh esp ) >"$W/build.log" 2>&1 \
    || { tail -15 "$W/build.log" >&2; echo "apexrift-build: the build failed" >&2; exit 1; }
[ -s "$W/src/build-esp/EFI/BOOT/BOOTX64.EFI" ] || { echo "apexrift-build: no BOOTX64.EFI was built" >&2; exit 1; }
mkdir -p "$OUT" && cp -r "$W/src/build-esp/." "$OUT/" || exit 1

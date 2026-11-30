#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# scripts/a64-preflight-arx.sh OUT.arx -- build morgana-a64 as an ApexRift ARX.
#
# The phone's half of the kernel preflight: an arm64 ARX (ApexRift
# docs/ARX_FORMAT.md) whose only mode is --preflight. Its run is fixed in the
# source -- staged.img from the volume, --machine=begonia, load 0x40080000,
# 700,000,000 steps, the KX SHELL tag, 192 MiB of guest memory -- and it
# takes no arguments.
#
# HOW: src/morgana-a64.kr, with its `import "../ci/...` lines made absolute
# (the concatenation is compiled from a scratch directory), then the pinned
# copy of ApexRift's arm64 shim, tools/phone/krc_shim_a64.kr, which routes
# write/file_*/alloc/exit/time_ns into ApexRift's twelve services. The shim's
# body is checked against the sha256 in its own header first.
#
# PREFLIGHT_SHIM= names another shim file (test.sh uses it to prove the check).
#
# Exit: 0 built (prints "preflight.arx <path> image_size <bytes>"), 1 the
# shim's body does not match its sha256, 2 usage, 3 the build failed.
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# -ne 1 ] || [ -z "$1" ]; then
    echo "usage: scripts/a64-preflight-arx.sh OUT.arx" >&2
    exit 2
fi
OUT="$1"
SHIM="${PREFLIGHT_SHIM:-$DIR/tools/phone/krc_shim_a64.kr}"
MARK='// ---- ApexRift tools/krc_shim_a64.kr below; do not edit ----'

WANT="$(sed -n 's|^// sha256  \([0-9a-f]\{64\}\)  .*$|\1|p' "$SHIM" 2>/dev/null | head -1)"
HAVE="$(sed -n "\\|^$MARK\$|,\$p" "$SHIM" 2>/dev/null | tail -n +2 | sha256sum | cut -c1-64)"
if [ -z "$WANT" ] || ! grep -qxF "$MARK" "$SHIM" 2>/dev/null || [ "$WANT" != "$HAVE" ]; then
    echo "a64-preflight-arx: the shim's body does not match the sha256 in its header ($SHIM)" >&2
    echo "  header ${WANT:-none}" >&2
    echo "  body   $HAVE" >&2
    exit 1
fi

. "$DIR/scripts/krc.sh" || exit 3
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
{
    sed "s|^import \"\\.\\./ci/|import \"$DIR/ci/|" "$DIR/src/morgana-a64.kr"
    sed -n "\\|^$MARK\$|,\$p" "$SHIM" | tail -n +2
} > "$WORK/preflight.kr"
if ! "$KRC" --asm-strict --arch=arm64 --target=none --emit=arx "$WORK/preflight.kr" -o "$WORK/preflight.arx" >"$WORK/krc.out" 2>&1; then
    echo "a64-preflight-arx: krc refused the ARX build; its diagnostics:" >&2
    grep -v 'warning' "$WORK/krc.out" | tail -20 >&2
    exit 3
fi
cp "$WORK/preflight.arx" "$OUT" || { echo "a64-preflight-arx: cannot write $OUT" >&2; exit 3; }
SIZE="$(od -An -tu8 -j32 -N8 "$OUT" | tr -d ' ')"
echo "preflight.arx $OUT image_size $SIZE"

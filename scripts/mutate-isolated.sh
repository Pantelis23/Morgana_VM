#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Run scripts/mutate-x86.sh's campaign from a clone of HEAD, with every scratch
# file on disk under ~/.cache/morgana-vm rather than in /tmp:
#
#   scripts/mutate-isolated.sh [-j N] [ID ...]
#
# WHY. /tmp here is a RAM-backed tmpfs with a quota, and a campaign runs whole
# gates in parallel -- each with its builds, ESP images and kernels -- so a
# campaign beside anything else filled it and lost a mutant's result
# (2026-11-13, twice). The CLONE is so the working tree can be edited while it
# runs: the campaign mutates HEAD, and bash reads a script as it runs, so an
# edit to scripts/ under a running campaign once crashed it.
#
# Environment as for mutate-x86.sh (MORGANA_X86_KERNEL, MORGANA_G815_APEX,
# ...). MORGANA_SCRATCH moves the base (default ~/.cache/morgana-vm).
set -u
DIR="$(cd "$(dirname "$0")/.." && pwd)"
BASE="${MORGANA_SCRATCH:-${XDG_CACHE_HOME:-$HOME/.cache}/morgana-vm}"
mkdir -p "$BASE/tmp" || exit 2
C="$(mktemp -d "$BASE/camp-XXXXXX")" || exit 2
trap 'rm -rf "$C"' EXIT
git clone -q "$DIR" "$C/tree" || exit 2
[ -x "$DIR/ci/.krc/kernrift/build/krc2" ] || { echo "no compiler in ci/.krc (ci/bootstrap-krc.sh)" >&2; exit 2; }
cp -rL "$DIR/ci/.krc" "$C/tree/ci/.krc" || exit 2
echo "mutate-isolated: HEAD $(git -C "$C/tree" rev-parse --short HEAD), scratch $BASE" >&2
cd "$C/tree" && TMPDIR="$BASE/tmp" scripts/mutate-x86.sh "$@"

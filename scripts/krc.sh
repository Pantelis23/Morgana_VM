# SPDX-License-Identifier: GPL-3.0-only
# scripts/krc.sh -- sourced, not run. Sets KRC to the KernRift compiler this
# tree builds with, and fails loudly when there is none.
#
# ORDER: an explicit $KRC wins (a caller that names a compiler means it); then
# the pinned build in ci/.krc (ci/bootstrap-krc.sh makes it, ci/KERNRIFT_PIN
# names it); then, ONLY with KRC_LOCAL=1, a sibling KernRift working tree. The
# sibling is opt-in rather than a silent fallback because a green run on an
# unpinned compiler is a result nobody can reproduce -- ci/krc-provenance.sh
# prints which one was used.
morgana_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -z "${KRC:-}" ]; then
    if [ -n "${KRC_LOCAL:-}" ]; then
        KRC="$morgana_root/../KernRift/build/krc2"
    else
        KRC="$morgana_root/ci/.krc/kernrift/build/krc2"
    fi
fi
if [ ! -x "$KRC" ]; then
    echo "no KernRift compiler at $KRC -- run ci/bootstrap-krc.sh (or set KRC=)" >&2
    return 1 2>/dev/null || exit 1
fi

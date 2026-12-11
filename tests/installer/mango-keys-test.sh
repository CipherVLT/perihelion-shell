#!/usr/bin/env bash
# Every Mango key Perihelion Settings can write is one the installed Mango
# reads: `perihelion-settings --mango-keys` prints each key with its default
# as a Mango config, and `mango -p` must accept that config. A key Mango
# drops upstream (dwindle_smart_resize in 0.19.1, drag_tile_small in 0.19.10)
# fails here instead of in a user's config. A deliberately unknown key must be
# refused, so a pass means something. Skipped, with a message, when Mango is not installed.
#   tests/installer/mango-keys-test.sh [PATH_TO_perihelion-settings]
# Default: perihelion-settings from PATH, else the build in perihelionbar/zig-out.
set -eu
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

if ! command -v mango > /dev/null 2>&1; then
    echo "SKIP: mango is not installed, so the Settings key list can't be checked against it"
    exit 0
fi

settings=${1:-}
if [ -z "${settings}" ]; then
    settings=$(command -v perihelion-settings 2> /dev/null || true)
    [ -n "${settings}" ] || settings="${repo}/perihelionbar/zig-out/bin/perihelion-settings"
fi
[ -x "${settings}" ] || { echo "FAIL: no perihelion-settings at ${settings} (build perihelionbar first)"; exit 1; }

t=$(mktemp -d)
[ -n "${t:-}" ] && [ -d "$t" ] || exit 1
trap 'rm -rf -- "${t:?}"' EXIT

echo "mango: $(mango -v 2>&1 | head -n 1)"
echo "settings: ${settings}"

fails=0
check() { if "$@"; then echo "  ok    $*"; else echo "  FAIL  $*"; fails=1; fi; }

keys="${t}/settings-keys.conf"
"${settings}" --mango-keys > "${keys}"
enough_keys() { [ "$(wc -l < "${keys}")" -gt 150 ]; }
check enough_keys
mango_accepts() { mango -p -c "${keys}"; }
check mango_accepts
printf 'perihelion_not_a_mango_key=1\n' > "${t}/bogus.conf"
mango_refuses_bogus() { ! mango -p -c "${t}/bogus.conf" > /dev/null 2>&1; }
check mango_refuses_bogus

if [ "${fails}" -ne 0 ]; then
    echo "Settings writes a key this Mango does not read (above). Remove its row from perihelionbar/src/mango_pages.zig and add it to RETIRED_KEYS in perihelionbar/src/mango.zig."
    exit 1
fi
echo "mango-keys: all passed ($(wc -l < "${keys}") keys)"

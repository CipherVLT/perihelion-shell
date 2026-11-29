#!/usr/bin/env bash
# The first Perihelion login of a new user (desktop/bin/perihelion-session)
# seeds ~/.config/mango from the shipped defaults: every file as shipped,
# except a new appearance.conf gets this machine's corner radius (12, or 0
# with NVIDIA's proprietary driver). Checked with the same helper e2e.sh
# uses (seed-check.sh), with and without a driver file, plus negative cases
# proving the helper rejects any other difference. Sandboxed: a throwaway
# home, defaults copied from the repo, a stand-in mango.
#   tests/installer/seed-radius-test.sh
set -eu
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# shellcheck source=tests/installer/seed-check.sh
. "${repo}/tests/installer/seed-check.sh"

t=$(mktemp -d)
[ -n "${t:-}" ] && [ -d "$t" ] || exit 1
trap 'rm -rf -- "${t:?}"' EXIT

mkdir -p "${t}/defaults/cfg" "${t}/stub"
cp "${repo}/desktop/mango/config.conf" "${t}/defaults/"
cp "${repo}"/desktop/mango/cfg/*.conf "${t}/defaults/cfg/"
printf '#!/bin/sh\nexit 0\n' > "${t}/stub/mango"
chmod 755 "${t}/stub/mango"
echo 'NVRM version: 620.73.04' > "${t}/nvidia-version"

fails=0
check() { if "$@"; then echo "  ok    $*"; else echo "  FAIL  $*"; fails=1; fi; }
refuses() { if "$@" > /dev/null 2>&1; then echo "  FAIL  accepted: $*"; fails=1; else echo "  ok    rejects: $*"; fi; }

login() { # DRIVER_FILE: a fresh home's first login
    rm -rf -- "${t:?}/home"
    mkdir -p "${t}/home"
    env -i HOME="${t}/home" PATH="${t}/stub:/usr/bin:/bin" PERIHELION_MANGO_DEFAULTS="${t}/defaults" \
        NVIDIA_DRIVER_FILE="$1" bash "${repo}/desktop/bin/perihelion-session"
}

echo "== no NVIDIA driver: rounded corners, everything else as shipped"
login "${t}/no-such-driver"
check seeded_as_expected "${t}/defaults" "${t}/home/.config/mango" "${t}/no-such-driver"
check grep -qx 'border_radius=12' "${t}/home/.config/mango/cfg/appearance.conf"

echo "== NVIDIA driver: the shipped file as is"
login "${t}/nvidia-version"
check seeded_as_expected "${t}/defaults" "${t}/home/.config/mango" "${t}/nvidia-version"
check cmp -s "${t}/defaults/cfg/appearance.conf" "${t}/home/.config/mango/cfg/appearance.conf"

echo "== the helper is strict"
login "${t}/no-such-driver"
refuses seeded_as_expected "${t}/defaults" "${t}/home/.config/mango" "${t}/nvidia-version"   # wrong radius for the machine
echo 'focused_opacity=0.5' >> "${t}/home/.config/mango/cfg/appearance.conf"
refuses seeded_as_expected "${t}/defaults" "${t}/home/.config/mango" "${t}/no-such-driver"   # any other change in appearance.conf
login "${t}/no-such-driver"
echo '# extra' >> "${t}/home/.config/mango/cfg/keybinds.conf"
refuses seeded_as_expected "${t}/defaults" "${t}/home/.config/mango" "${t}/no-such-driver"   # any change in another file

if [ "${fails}" = 0 ]; then echo "seed-radius-test: all passed"; else echo "seed-radius-test: FAILED"; fi
exit "${fails}"

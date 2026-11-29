# shellcheck shell=bash
# Sourced by tests/installer/e2e.sh and tests/installer/seed-radius-test.sh.
#
# seeded_as_expected DEFAULTS MANGO_DIR DRIVER_FILE
#   True when MANGO_DIR (a home's ~/.config/mango seeded by perihelion-session)
#   holds exactly the shipped DEFAULTS, except that cfg/appearance.conf has
#   this machine's corner radius on its border_radius line: 12, or the
#   shipped 0 when DRIVER_FILE (NVIDIA's /proc/driver/nvidia/version) exists.
#   Nothing else may differ.
seeded_as_expected() {
    local defaults=$1 mango=$2 driver=$3 radius=12
    [ -r "${driver}" ] && radius=0
    diff -r -x appearance.conf "${defaults}" "${mango}" || return 1
    cmp -s <(sed "s/^border_radius=0\$/border_radius=${radius}/" "${defaults}/cfg/appearance.conf") \
        "${mango}/cfg/appearance.conf" || return 1
    grep -qx "border_radius=${radius}" "${mango}/cfg/appearance.conf"
}

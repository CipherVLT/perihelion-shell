#!/usr/bin/env bash
# headless: Settings > System > Bluetooth on a throwaway headless Mango (own
# HOME and XDG_RUNTIME_DIR, pixman, no DRM).
#
#   1. Settings opened on another page: the Bluetooth page runs nothing.
#   2. The page shown: one event monitor (bluetoothctl --agent off), no
#      scan, and its RSS and CPU.
#   3. (stand-ins) Scan finds a speaker; Pair runs pair with the
#      NoInputNoOutput agent, then trust, then connect, after the scan was
#      stopped; a paired device whose keys went stale fails to connect, the
#      failure dialog's "Forget and Re-pair" removes it, scans, and pairs,
#      trusts and connects it again once it shows up; Forget asks first.
#   4. Another page picked: the monitor and any scan have stopped and
#      nothing runs.
#
# By default bluetoothctl and rfkill are the stand-ins in
# tests/fixtures/bluez/fake (a pretend adapter and devices). REAL_BT=1 uses
# this machine's BlueZ instead, for reading only: the test then clicks
# nothing but the sidebar, so nothing is scanned, paired or changed.
#
# Manual (needs mango and grim), not CI. Only processes it started are
# signalled: by PID, or found by the private XDG_RUNTIME_DIR in their
# environment.
#   tests/headless/bluetooth-page.sh BIN_DIR OUT_DIR
set -eu
bin=$(readlink -f "${1:?usage: bluetooth-page.sh BIN_DIR OUT_DIR}")
mkdir -p -- "${2:?usage: bluetooth-page.sh BIN_DIR OUT_DIR}"
out=$(readlink -f "$2")
repo=$(readlink -f "$(dirname "$0")/../..")
command -v mango > /dev/null || { echo "needs mango"; exit 1; }
command -v grim > /dev/null || { echo "needs grim"; exit 1; }

t=$(mktemp -d)
[ -n "${t:-}" ] && [ -d "$t" ] || exit 1
mg_pid=''
st_pid=''
fails=0
ours() {  # PIDs of processes started under this test's runtime dir
    local p
    for p in /proc/[0-9]*; do
        { tr '\0' '\n' < "${p}/environ"; } 2> /dev/null | grep -qx "XDG_RUNTIME_DIR=${t}/run" && echo "${p#/proc/}"
    done
    return 0
}
cleanup() {
    [ -n "${st_pid}" ] && kill "${st_pid}" 2> /dev/null || true
    [ -n "${mg_pid}" ] && kill "${mg_pid}" 2> /dev/null || true
    sleep 0.5
    for p in $(ours); do kill "${p}" 2> /dev/null || true; done
    sleep 0.5
    awk -v d="${t}/" 'index($2, d) == 1 { print $2 }' /proc/mounts | while read -r m; do
        fusermount3 -u "${m}" 2> /dev/null || true
    done
    wait 2> /dev/null || true
    if (( fails > 0 )); then
        echo "--- bluetoothctl calls"; tail -n 30 "${t}/bt.log" 2> /dev/null || true
        echo "--- settings.log"; tail -n 20 "${t}/settings.log" 2> /dev/null || true
    fi
    rm -rf -- "${t:?}"
}
trap cleanup EXIT

W=1280 H=900
mkdir -p "${t}/run" "${t}/home/.config/mango" "${t}/home/.config/perihelionbar" "${t}/fake" "${t}/bt/dev" "${t}/bt/nearby"
chmod 700 "${t}/run"
printf 'monitor_rule=name:HEADLESS-1,width:%d,height:%d,refresh:60\n' "${W}" "${H}" > "${t}/home/.config/mango/config.conf"
printf '#!/bin/sh\nexit 0\n' > "${t}/fake/nmcli"
# shellcheck disable=SC2016 # the stand-in's own $1
printf '#!/bin/sh\necho "$(date +%%s) pactl $*" >> "$FAKE_BT_LOG"\n[ "$1" = subscribe ] && exec sleep 3600\nexit 0\n' > "${t}/fake/pactl"
chmod +x "${t}/fake/nmcli" "${t}/fake/pactl"
# The pretend devices: earbuds whose stored keys went stale (connecting
# fails until they are forgotten and paired again), connected headphones
# with a battery, and a speaker a scan finds.
echo yes > "${t}/bt/power"
echo 'Nothing Ear|yes|no|no|stalekey' > "${t}/bt/dev/00:11:22:33:44:01"
echo 'Nothing Headphone (1)|yes|yes|yes|' > "${t}/bt/dev/00:11:22:33:44:02"
echo 'Desk Speaker' > "${t}/bt/nearby/00:11:22:33:44:0B"

bt_path="${repo}/tests/fixtures/bluez/fake:"
prefix=fake
if [ "${REAL_BT:-0}" = 1 ]; then
    bt_path=''
    prefix=real
fi
log="${t}/bt.log"
: > "${log}"
E=(env -i HOME="${t}/home" XDG_RUNTIME_DIR="${t}/run" FAKE_BT_LOG="${log}" FAKE_BT_STATE="${t}/bt"
    PATH="${t}/fake:${bt_path}${bin}:/usr/bin:/bin"
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1
    GSK_RENDERER=cairo GTK_A11Y=none ADW_DISABLE_PORTAL=1 NO_AT_BRIDGE=1
    GDK_DEBUG=no-portals GIO_USE_VFS=local GSETTINGS_BACKEND=memory)
if [ "${prefix}" = real ]; then
    # bluetoothctl reaches bluetoothd over the system bus.
    E+=(DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket)
fi

"${E[@]}" mango -c "${t}/home/.config/mango/config.conf" > "${t}/mango.log" 2>&1 &
mg_pid=$!
for _ in $(seq 50); do [ -S "${t}/run/wayland-0" ] && break; sleep 0.1; done
[ -S "${t}/run/wayland-0" ] || { echo "headless mango did not start"; exit 1; }
W_ENV=("${E[@]}" WAYLAND_DISPLAY=wayland-0)

start() {  # $1 = --page value
    "${W_ENV[@]}" dbus-run-session -- perihelion-settings --page "$1" >> "${t}/settings.log" 2>&1 &
    st_pid=$!
    sleep 4
}
stop() {
    local p
    p=$(settings_pid)
    [ -n "${p}" ] && kill "${p}" 2> /dev/null
    for _ in $(seq 20); do
        if [ -z "${p}" ] || ! kill -0 "${p}" 2> /dev/null; then break; fi
        sleep 0.1
    done
    kill "${st_pid}" 2> /dev/null || true
    wait "${st_pid}" 2> /dev/null || true
    st_pid=''
    sleep 0.5
}
settings_pid() { pgrep -n -x perihelion-sett -P "${st_pid:-0}" || true; }
alive() { [ -n "$(settings_pid)" ]; }
shot() { "${W_ENV[@]}" grim "${out}/$1.png" && echo "  saved $1.png"; }
pass() { echo "  ok   $*"; }
fail() { echo "  FAIL $*"; fails=$((fails + 1)); }
check() {  # $1 = ok message, $2 = failure message, rest = test
    local ok=$1 bad=$2; shift 2
    if "$@"; then pass "${ok}"; else fail "${bad}"; fi
}
calls_of() { grep -c -- "$1" "${log}" || true; }
has() { grep -q -- "$1" "${log}"; }
click() { "${W_ENV[@]}" python3 -I "${repo}/tests/headless/vpointer.py" "${W}" "${H}" "$@"; }
# The bluetoothctl commands run, in order, without the timestamps.
calls() { cut -d' ' -f2- "${log}" | grep -v "'show'\|'devices'\|'info'\|'--agent' 'off'" | tr '\n' ';'; }
measure() {
    local p s0 s1 c0 c1 hz
    hz=$(getconf CLK_TCK)
    p=$(settings_pid)
    [ -n "${p}" ] || { echo "  (Settings is not running)"; return; }
    read -r s0 c0 < <(awk '{ print $14 + $15, $16 + $17 }' "/proc/${p}/stat")
    sleep "$1"
    read -r s1 c1 < <(awk '{ print $14 + $15, $16 + $17 }' "/proc/${p}/stat")
    printf '  %-28s RSS %6.1f MB   CPU %5.2f %% (Settings) + %5.2f %% (tools it ran)\n' "$2" \
        "$(awk '/^VmRSS:/ { print $2 / 1024 }' "/proc/${p}/status")" \
        "$(awk -v a="${s0}" -v b="${s1}" -v hz="${hz}" -v d="$1" 'BEGIN { print (b - a) * 100 / hz / d }')" \
        "$(awk -v a="${c0}" -v b="${c1}" -v hz="${hz}" -v d="$1" 'BEGIN { print (b - a) * 100 / hz / d }')"
}
# The page's tools among Settings' children (GTK's sandboxed icon loader,
# bwrap, is not one); the stand-in scan leaves its own sleep behind.
tools() { pgrep -a -P "$(settings_pid)" | awk '$2 !~ /bwrap$/ { $1 = ""; print }' | tr '\n' ';'; }

echo "== Settings > Bluetooth, headless, ${prefix} bluetoothctl"

echo "1. Opened on another page"
start Appearance
n=$(calls_of bluetoothctl)
check "the Bluetooth page ran nothing" "it ran ${n} bluetoothctl command(s) while never shown" [ "${n}" -eq 0 ]
measure 10 "never shown"
stop

echo "2. Shown"
: > "${log}"
start Bluetooth
alive || { fail "Settings exited on the Bluetooth page"; exit 1; }
shot "bluetooth-${prefix}-open"
if [ "${prefix}" = fake ]; then
    n=$(calls_of "bluetoothctl '--agent' 'off'")
    check "one event monitor (bluetoothctl --agent off)" "the monitor ran ${n} times" [ "${n}" -eq 1 ]
    n=$(calls_of "'scan'")
    check "no scan until Scan is pressed" "scanned ${n} times unasked" [ "${n}" -eq 0 ]
fi
echo "  running while shown: $(tools)"
measure 10 "Bluetooth open"

if [ "${prefix}" = fake ]; then
    echo "3. Scan, pair, a failure and Forget and re-pair (stand-ins only)"
    : > "${log}"
    click 1095,445   # Nearby devices: Scan
    sleep 3
    check "Scan runs bluetoothctl --timeout 30 scan on" "no scan: $(calls)" has "bluetoothctl '--timeout' '30' 'scan' 'on'"
    shot bluetooth-fake-scan
    : > "${log}"
    click 1090,540   # Desk Speaker: Pair
    sleep 4
    check "Pair: pair with its own NoInputNoOutput agent, then trust, then connect" "pair: $(calls)" \
        test "$(calls)" = "bluetoothctl '--agent' 'NoInputNoOutput' '--timeout' '60' 'pair' '00:11:22:33:44:0B';bluetoothctl 'trust' '00:11:22:33:44:0B';bluetoothctl '--timeout' '20' 'connect' '00:11:22:33:44:0B';"
    check "the scan was stopped before pairing" "still scanning while pairing" test ! -f "${t}/bt/scanning"
    check "the speaker is paired, trusted and connected" "speaker: $(cat "${t}/bt/dev/00:11:22:33:44:0B")" \
        grep -qx 'Desk Speaker|yes|yes|yes|' "${t}/bt/dev/00:11:22:33:44:0B"
    shot bluetooth-fake-paired
    : > "${log}"
    click 1045,396   # Nothing Ear: Connect (fails: stale keys)
    sleep 2
    shot bluetooth-fake-failure-dialog
    check "a failed connect asks before doing anything else" "ran after the failure: $(calls)" \
        test "$(calls)" = "bluetoothctl '--timeout' '20' 'connect' '00:11:22:33:44:01';"
    : > "${log}"
    click 760,560    # the dialog's Forget and Re-pair
    sleep 6
    check "Forget and Re-pair: remove, scan, then pair, trust and connect once it shows up" "re-pair: $(calls)" \
        test "$(calls)" = "bluetoothctl 'remove' '00:11:22:33:44:01';bluetoothctl '--timeout' '30' 'scan' 'on';bluetoothctl '--agent' 'NoInputNoOutput' '--timeout' '60' 'pair' '00:11:22:33:44:01';bluetoothctl 'trust' '00:11:22:33:44:01';bluetoothctl '--timeout' '20' 'connect' '00:11:22:33:44:01';"
    check "the earbuds are paired, trusted and connected again" "earbuds: $(cat "${t}/bt/dev/00:11:22:33:44:01" 2> /dev/null)" \
        grep -qx 'Nothing Ear|yes|yes|yes|' "${t}/bt/dev/00:11:22:33:44:01"
    shot bluetooth-fake-repaired
    : > "${log}"
    click 600,286    # open a paired device's row (Trusted, Sound, Forget)
    sleep 1
    shot bluetooth-fake-expanded
    click 1090,454   # Forget
    sleep 1
    shot bluetooth-fake-forget-dialog
    check "Forget asks first" "removed without asking: $(calls)" test -z "$(calls)"
    click 724,524    # the dialog's Forget
    sleep 2
    check "Forget: bluetoothctl remove after the confirmation" "forget: $(calls)" has "bluetoothctl 'remove' '00:11:22:33:44:"
    : > "${log}"
    click 600,286    # open the first paired row again
    sleep 1
    click 1056,396   # Sound: Open Sound
    sleep 2
    shot bluetooth-fake-open-sound
    check "Open Sound shows the Sound page (it starts asking PipeWire)" "no Sound page: $(cat "${log}")" has "pactl subscribe"
    left=$(tools)
    check "the Bluetooth page's monitor stopped when Sound opened" "still running: ${left}" \
        test -z "$(echo "${left}" | grep -v 'sleep 3600')"
fi

echo "4. Hidden"
click 110,120   # the sidebar's Appearance row
sleep 1.5
left=$(tools)
check "nothing left running once hidden" "still running once hidden: ${left}" [ -z "${left}" ]
sleep 3
n0=$(wc -l < "${log}")
measure 10 "Bluetooth hidden"
n1=$(wc -l < "${log}")
if [ "${prefix}" = fake ]; then
    check "no command in 10 s while hidden" "$((n1 - n0)) command(s) while hidden" [ "${n1}" -eq "${n0}" ]
fi
shot "bluetooth-${prefix}-hidden"
stop

echo
if (( fails > 0 )); then echo "${fails} check(s) failed"; exit 1; fi
echo "All checks passed; pictures in ${out}"

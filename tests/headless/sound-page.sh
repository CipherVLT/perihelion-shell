#!/usr/bin/env bash
# headless: Settings > System > Sound on a throwaway headless Mango (own
# HOME and XDG_RUNTIME_DIR, pixman, no DRM).
#
#   1. Settings opened on another page: the Sound page asks PipeWire
#      nothing (no pactl, pw-* or bluetoothctl from it).
#   2. Each tab is shown and photographed; the Engine tab samples pw-top
#      about once a second and watches pw-metadata; the Devices tab does
#      neither.
#   3. Sound shown, then another page picked (a click through the
#      compositor's virtual pointer): every tool the page started has
#      stopped and nothing new runs.
# Settings' RSS and CPU are printed with Sound open on Engine and after it
# was hidden.
#
# By default the audio tools are the stand-ins in tests/fixtures/audio/fake
# (the synthetic fixtures: Easy Effects, UR-RT2, a Bluetooth headset).
# REAL_AUDIO=1 uses this machine's PipeWire instead, for reading only: the
# test clicks nothing but the sidebar, so no setting is changed.
#
# Manual (needs mango and grim), not CI. Only processes it started are
# signalled: by PID, or found by the private XDG_RUNTIME_DIR in their
# environment.
#   tests/headless/sound-page.sh BIN_DIR OUT_DIR
set -eu
bin=$(readlink -f "${1:?usage: sound-page.sh BIN_DIR OUT_DIR}")
out=$(readlink -f "${2:?usage: sound-page.sh BIN_DIR OUT_DIR}")
repo=$(readlink -f "$(dirname "$0")/../..")
command -v mango > /dev/null || { echo "needs mango"; exit 1; }
command -v grim > /dev/null || { echo "needs grim"; exit 1; }
mkdir -p "${out}"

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
    # D-Bus-activated helpers (portals, gvfs) and stand-in tools left behind.
    for p in $(ours); do kill "${p}" 2> /dev/null || true; done
    sleep 0.5
    awk -v d="${t}/" 'index($2, d) == 1 { print $2 }' /proc/mounts | while read -r m; do
        fusermount3 -u "${m}" 2> /dev/null || true
    done
    wait 2> /dev/null || true
    if (( fails > 0 )); then
        echo "--- settings.log"; tail -n 20 "${t}/settings.log" 2> /dev/null || true
    fi
    rm -rf -- "${t:?}"
}
trap cleanup EXIT

W=1280 H=900
mkdir -p "${t}/run" "${t}/home/.config/mango" "${t}/home/.config/perihelionbar" "${t}/fake"
chmod 700 "${t}/run"
printf 'monitor_rule=name:HEADLESS-1,width:%d,height:%d,refresh:60\n' "${W}" "${H}" > "${t}/home/.config/mango/config.conf"
# Other pages' tools: kept away from the real system.
printf '#!/bin/sh\nexit 0\n' > "${t}/fake/nmcli"
chmod +x "${t}/fake/nmcli"
audio_path="${repo}/tests/fixtures/audio/fake:"
real=()
prefix=fake
if [ "${REAL_AUDIO:-0}" = 1 ]; then
    audio_path=''
    prefix=real
    real=(PULSE_SERVER="unix:/run/user/$(id -u)/pulse/native" PIPEWIRE_RUNTIME_DIR="/run/user/$(id -u)")
fi
log="${t}/audio.log"
: > "${log}"
E=(env -i HOME="${t}/home" XDG_RUNTIME_DIR="${t}/run" FAKE_AUDIO_LOG="${log}" "${real[@]}"
    PATH="${t}/fake:${audio_path}${bin}:/usr/bin:/bin"
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1
    GSK_RENDERER=cairo GTK_A11Y=none ADW_DISABLE_PORTAL=1 NO_AT_BRIDGE=1
    GDK_DEBUG=no-portals GIO_USE_VFS=local GSETTINGS_BACKEND=memory)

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
between() { [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; }
# Calls the Sound page makes (the Modules page's own `pactl list sinks
# short` at startup is not the Sound page's).
sound_calls() { grep -cv "pactl 'list' 'sinks' 'short'" "${log}" || true; }
calls_of() { grep -c -- "$1" "${log}" || true; }
click() { "${W_ENV[@]}" python3 -I "${repo}/tests/headless/vpointer.py" "${W}" "${H}" "$@"; }
# RSS (MB) and CPU (% of one core) of Settings over $1 seconds, itself and
# the tools it ran and reaped meanwhile.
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

echo "== Settings > Sound, headless, ${prefix} audio tools"

echo "1. Opened on another page"
start Appearance
n=$(sound_calls)
check "the Sound page ran nothing" "the Sound page ran ${n} command(s) while never shown" [ "${n}" -eq 0 ]
measure 10 "never shown"
stop

echo "2. Tabs"
for tab in Devices Bluetooth Apps Engine; do
    : > "${log}"
    start "Sound/${tab}"
    alive || { fail "Settings exited on Sound/${tab}"; continue; }
    shot "sound-${prefix}-$(echo "${tab}" | tr '[:upper:]' '[:lower:]')"
    if [ "${prefix}" = fake ]; then
        n=$(calls_of "pactl 'subscribe'")
        check "${tab}: one pactl subscribe" "${tab}: pactl subscribe ran ${n} times" [ "${n}" -eq 1 ]
        if [ "${tab}" = Engine ]; then
            : > "${log}"
            sleep 5
            n=$(calls_of "pw-top")
            check "Engine: pw-top ${n} times in 5 s" "Engine: pw-top ${n} times in 5 s" between "${n}" 4 6
            n=$(calls_of "pw-metadata '-m'")
            check "Engine: one pw-metadata watch" "Engine: pw-metadata -m ran ${n} times" [ "${n}" -le 1 ]
        else
            n=$(calls_of "pw-top")
            check "${tab}: no pw-top" "${tab}: pw-top ran ${n} times" [ "${n}" -eq 0 ]
        fi
        if [ "${tab}" = Bluetooth ]; then
            n=$(calls_of "bluetoothctl '--timeout' '2' 'info' '00:11:22:33:44:55'")
            check "Bluetooth: battery asked for the headset" "Bluetooth: no bluetoothctl info" [ "${n}" -ge 1 ]
        fi
    fi
    stop
done

echo "3. Shown, then hidden"
: > "${log}"
start Sound/Engine
measure 10 "Sound open (Engine tab)"
p=$(settings_pid)
# The page's tools (GTK's own sandboxed icon loader, bwrap, is not one).
tools() { pgrep -a -P "${p}" | awk '$2 !~ /bwrap$/ { $1 = ""; print }' | tr '\n' ';'; }
echo "  running while shown: $(tools)"
click 110,120   # the sidebar's Appearance row
sleep 1.5
left=$(tools)
check "nothing left running once hidden" "still running once hidden: ${left}" [ -z "${left}" ]
sleep 3   # the page transition and the last redraws
n0=$(wc -l < "${log}")
measure 10 "Sound hidden"
n1=$(wc -l < "${log}")
check "no command in 10 s while hidden" "$((n1 - n0)) command(s) while hidden" [ "${n1}" -eq "${n0}" ]
shot "sound-${prefix}-hidden"
stop

if [ "${prefix}" = fake ]; then
    echo "4. Changes (stand-ins only)"
    : > "${log}"
    start Sound/Devices
    click 776,270   # Output: mute
    sleep 1
    check "mute runs pactl set-sink-mute on the default sink's index" "no set-sink-mute: $(tail -n 3 "${log}")" \
        grep -q "pactl '--' 'set-sink-mute' '41' 'toggle'" "${log}"
    click 929,270   # Output volume: the middle of the slider
    sleep 1
    check "the slider sets every channel, by index" "no set-sink-volume: $(grep set-sink-volume "${log}")" \
        grep -Eq "pactl '--' 'set-sink-volume' '41' '3[0-9]{4}' '3[0-9]{4}'" "${log}"
    click 1085,325  # Speaker test
    sleep 2
    check "speaker test: pw-play left then right, the node name as one argument" "speaker test: $(grep pw-play "${log}")" \
        test "$(grep pw-play "${log}" | cut -d' ' -f2-)" = "pw-play '--target=easyeffects_sink' '/usr/share/sounds/freedesktop/stereo/audio-channel-front-left.oga'
pw-play '--target=easyeffects_sink' '/usr/share/sounds/freedesktop/stereo/audio-channel-front-right.oga'"
    shot sound-fake-after-clicks
    click 1094,576   # Allow volume above 100%
    sleep 1
    cfg="${t}/home/.config/perihelionbar/config.json"
    check "the switch is saved (sound.allow_over_amplification) and config.json still parses" "config.json: $(cat "${cfg}" 2> /dev/null)" \
        python3 -I -c 'import json, sys; sys.exit(0 if json.load(open(sys.argv[1]))["sound"]["allow_over_amplification"] is True else 1)' "${cfg}"
    : > "${log}"
    click 1045,270   # the slider's far end, now 150%
    sleep 1
    check "the slider reaches 150%" "no 150% volume: $(grep set-sink-volume "${log}")" \
        grep -Eq "pactl '--' 'set-sink-volume' '41' '9[0-9]{4}' '9[0-9]{4}'" "${log}"
    shot sound-fake-over-amplification
    stop
    : > "${log}"
    start Sound/Engine
    click 780,600,15   # scroll to the bottom
    shot sound-fake-engine-bottom
    click 1019,601 1079,601   # Offset: + (256 -> 288 frames), Apply
    sleep 1
    check "offset: pw-cli sets ProcessLatency as one SPA-JSON argument" "offset: $(grep "pw-cli 's'" "${log}")" \
        grep -Eq "pw-cli 's' '[0-9]+' 'ProcessLatency' '\{ rate = 288, ns = 0 \}'" "${log}"
    : > "${log}"
    click 1080,656   # Reset all
    sleep 1
    n=$(calls_of "'ProcessLatency' '{ rate = 0, ns = 0 }'")
    check "Reset all: every device back to 0 (${n} devices)" "Reset all: ${n} pw-cli calls" [ "${n}" -ge 5 ]
    click 1067,829   # Restart PipeWire...
    sleep 1
    shot sound-fake-restart-dialog
    n=$(calls_of systemctl)
    check "Restart PipeWire asks first" "systemctl ran before the dialog was answered" [ "${n}" -eq 0 ]
    click 724,524    # the dialog's Restart
    sleep 1
    check "Restart PipeWire: the user services, restarted" "restart: $(grep systemctl "${log}")" \
        grep -q "systemctl '--user' 'restart' 'pipewire.service' 'pipewire-pulse.service' 'wireplumber.service'" "${log}"
    click 1090,90    # Force quantum's list
    sleep 1
    shot sound-fake-force-quantum-list
    click 1088,278   # 256 (5.3 ms)
    sleep 1
    check "Force quantum: pw-metadata sets clock.force-quantum" "force quantum: $(grep "pw-metadata '-n' 'settings' '0'" "${log}")" \
        grep -q "pw-metadata '-n' 'settings' '0' 'clock.force-quantum' '256'" "${log}"
    stop
fi

echo
if (( fails > 0 )); then echo "${fails} check(s) failed"; exit 1; fi
echo "All checks passed; pictures in ${out}"

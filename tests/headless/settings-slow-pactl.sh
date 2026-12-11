#!/usr/bin/env bash
# headless: Perihelion Settings must not wait on pactl at startup. The Bar >
# Appearance > Sound > "Volume Device" row lists sinks with `pactl list
# sinks short`; here a stand-in pactl takes its time, on a throwaway
# headless Mango (own HOME and XDG_RUNTIME_DIR, pixman, no DRM).
#
#   1. pactl answers after 4 s: the window is on screen well before that,
#      Settings is still running afterwards, and config.json (whose saved
#      volume device is not in pactl's list) is left as it was.
#   2. pactl never answers: it is stopped after 5 s and Settings carries on.
#
# Manual (needs mango and grim), not CI. Only processes it started are
# signalled: by PID, or found by the private XDG_RUNTIME_DIR in their
# environment.
#   tests/headless/settings-slow-pactl.sh BIN_DIR
set -eu
bin=$(readlink -f "${1:?usage: settings-slow-pactl.sh BIN_DIR}")
command -v mango > /dev/null || { echo "needs mango"; exit 1; }
command -v grim > /dev/null || { echo "needs grim"; exit 1; }
[ -x "${bin}/perihelion-settings" ] || { echo "no perihelion-settings in ${bin}"; exit 1; }

t=$(mktemp -d)
[ -n "${t:-}" ] && [ -d "$t" ] || exit 1
mg_pid=''
st_pid=''
fails=0
d=never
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
        echo "--- pactl.log"; cat "${t}/pactl.log" 2> /dev/null || true
        echo "--- settings.log"; tail -n 20 "${t}/settings.log" 2> /dev/null || true
    fi
    rm -rf -- "${t:?}"
}
trap cleanup EXIT

W=1280 H=900
mkdir -p "${t}/run" "${t}/home/.config/mango" "${t}/home/.config/perihelionbar" "${t}/fake"
chmod 700 "${t}/run"
printf 'monitor_rule=name:HEADLESS-1,width:%d,height:%d,refresh:60\n' "${W}" "${H}" > "${t}/home/.config/mango/config.conf"
printf '#!/bin/sh\nexit 0\n' > "${t}/fake/nmcli"
# The stand-in: notes when it starts and ends, sleeps PACTL_DELAY seconds.
cat > "${t}/fake/pactl" << 'EOF'
#!/bin/sh
echo "start $(date +%s.%N) $*" >> "${PACTL_LOG}"
sleep "${PACTL_DELAY}"
if [ "$*" = "list sinks short" ]; then
    printf '1\tslow_sink_a\tPipeWire\ts32le 2ch 48000Hz\tSUSPENDED\n'
    printf '2\tslow_sink_b\tPipeWire\ts32le 2ch 48000Hz\tSUSPENDED\n'
fi
echo "end $(date +%s.%N) $*" >> "${PACTL_LOG}"
EOF
chmod +x "${t}/fake/nmcli" "${t}/fake/pactl"
cfg="${t}/home/.config/perihelionbar/config.json"
printf '{"appearance":{"volume_sink":"usb_dac_not_plugged_in"}}\n' > "${cfg}"

E=(env -i HOME="${t}/home" XDG_RUNTIME_DIR="${t}/run" PACTL_LOG="${t}/pactl.log"
    PATH="${t}/fake:${bin}:/usr/bin:/bin"
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1
    GSK_RENDERER=cairo GTK_A11Y=none ADW_DISABLE_PORTAL=1 NO_AT_BRIDGE=1
    GDK_DEBUG=no-portals GIO_USE_VFS=local GSETTINGS_BACKEND=memory)
"${E[@]}" mango -c "${t}/home/.config/mango/config.conf" > "${t}/mango.log" 2>&1 &
mg_pid=$!
for _ in $(seq 50); do [ -S "${t}/run/wayland-0" ] && break; sleep 0.1; done
[ -S "${t}/run/wayland-0" ] || { echo "headless mango did not start"; exit 1; }
W_ENV=("${E[@]}" WAYLAND_DISPLAY=wayland-0)

pass() { echo "  ok   $*"; }
fail() { echo "  FAIL $*"; fails=$((fails + 1)); }
check() {  # $1 = ok message, $2 = failure message, rest = test
    local ok=$1 bad=$2; shift 2
    if "$@"; then pass "${ok}"; else fail "${bad}"; fi
}
alive() { [ -n "$(settings_pid)" ]; }
cfg_same() { [ "$(md5sum < "${cfg}")" = "${before}" ]; }
not_running() { ! pactl_running; }
settings_pid() { pgrep -n -x perihelion-sett -P "${st_pid:-0}" || true; }
pactl_running() {
    local p
    for p in $(ours); do
        tr '\0' ' ' < "/proc/${p}/cmdline" 2> /dev/null | grep -q "fake/pactl list sinks short" && return 0
    done
    return 1
}
"${W_ENV[@]}" grim "${t}/empty.png"
empty=$(md5sum < "${t}/empty.png")

# Starts Settings; sets d to how many seconds after pactl started the
# window showed (a frame that differs from the empty desktop), or "never".
start() {  # $1 = PACTL_DELAY
    : > "${t}/pactl.log"
    "${W_ENV[@]}" PACTL_DELAY="$1" dbus-run-session -- perihelion-settings --page Appearance \
        >> "${t}/settings.log" 2>&1 &
    st_pid=$!
    local shown=''
    for _ in $(seq 150); do
        if "${W_ENV[@]}" grim "${t}/now.png" 2> /dev/null && [ "$(md5sum < "${t}/now.png")" != "${empty}" ]; then
            shown=$(date +%s.%N)
            break
        fi
        sleep 0.1
    done
    local started
    started=$(awk '/^start .*list sinks short/ { print $2; exit }' "${t}/pactl.log")
    if [ -z "${shown}" ] || [ -z "${started}" ]; then d=never; return; fi
    d=$(awk -v a="${started}" -v b="${shown}" 'BEGIN { printf "%.1f", b - a }')
}
stop() {
    local p
    p=$(settings_pid)
    [ -n "${p}" ] && kill "${p}" 2> /dev/null
    sleep 0.5
    kill "${st_pid}" 2> /dev/null || true
    wait "${st_pid}" 2> /dev/null || true
    st_pid=''
    for p in $(ours); do [ "${p}" != "${mg_pid}" ] && kill "${p}" 2> /dev/null; done
    sleep 0.5
}

echo "== Settings with a slow pactl, headless"
before=$(md5sum < "${cfg}")

echo "1. pactl answers after 4 s"
start 4
if [ "${d}" != never ] && awk -v d="${d}" 'BEGIN { exit !(d < 2.0) }'; then
    pass "the window showed ${d} s after pactl started, without waiting for it"
else
    fail "the window showed ${d} s after pactl started (waited for it)"
fi
sleep 7
check "pactl answered" "pactl did not finish" grep -q '^end .*list sinks short' "${t}/pactl.log"
check "Settings still running after the answer" "Settings exited" alive
check "config.json untouched (the unlisted saved device kept)" "config.json was rewritten" cfg_same
stop

echo "2. pactl never answers"
start 60
if [ "${d}" != never ] && awk -v d="${d}" 'BEGIN { exit !(d < 2.0) }'; then
    pass "the window showed ${d} s after pactl started"
else
    fail "the window showed ${d} s after pactl started"
fi
sleep 6
check "pactl stopped after its 5 s" "pactl still running after 6 s" not_running
check "Settings still running" "Settings exited" alive
check "config.json untouched" "config.json was rewritten" cfg_same
stop

echo
if (( fails > 0 )); then echo "${fails} check(s) failed"; exit 1; fi
echo "All checks passed"

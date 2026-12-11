#!/usr/bin/env bash
# headless, supplementary: perihelion-shell idling on a throwaway headless
# Mango (own HOME and XDG_RUNTIME_DIR, pixman, no DRM) with its default
# desktop cards; every STEP seconds for DUR seconds prints the shell's RSS,
# shm RSS (the desktop buffers) and how many perihelion-buffer memfds it
# maps, so idle buffer trimming shows as a number. Manual (needs mango),
# not CI; only processes it started are signalled, by PID.
#   tests/headless/desk-idle.sh SHELL_BIN [DUR=40] [STEP=5]
# OUTPUT_SIZE=WxH sizes the headless output (default 1280x720).
set -eu
bin=$(readlink -f "${1:?usage: desk-idle.sh SHELL_BIN [DUR] [STEP]}")
dur=${2:-40}
step=${3:-5}
command -v mango > /dev/null || { echo "needs mango"; exit 1; }

t=$(mktemp -d)
[ -n "${t:-}" ] && [ -d "$t" ] || exit 1
mg_pid=''
sh_pid=''
cleanup() {
    [ -n "${sh_pid}" ] && kill "${sh_pid}" 2> /dev/null || true
    [ -n "${mg_pid}" ] && kill "${mg_pid}" 2> /dev/null || true
    wait 2> /dev/null || true
    rm -rf -- "${t:?}"
}
trap cleanup EXIT

mkdir -p "${t}/run" "${t}/home/.config/mango"
chmod 700 "${t}/run"
: > "${t}/home/.config/mango/config.conf"
if [ -n "${OUTPUT_SIZE:-}" ]; then
    printf 'monitor_rule=name:HEADLESS-1,width:%s,height:%s,refresh:60\n' "${OUTPUT_SIZE%x*}" "${OUTPUT_SIZE#*x}" > "${t}/home/.config/mango/config.conf"
fi
E=(env -i HOME="${t}/home" XDG_RUNTIME_DIR="${t}/run" PATH="${PATH}"
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1)

"${E[@]}" mango -c "${t}/home/.config/mango/config.conf" > "${t}/mango.log" 2>&1 &
mg_pid=$!
for _ in $(seq 50); do [ -S "${t}/run/wayland-0" ] && break; sleep 0.1; done
[ -S "${t}/run/wayland-0" ] || { echo "headless mango did not start"; exit 1; }
"${E[@]}" WAYLAND_DISPLAY=wayland-0 "${bin}" > "${t}/shell.log" 2>&1 &
sh_pid=$!

row() {
    local p=${sh_pid}
    printf '%s t=%3ss  rss %6.1f  shm %6.1f MB  buffers %d\n' "$(date +%T)" "$1" \
        "$(awk '/^VmRSS:/{print $2/1024}' "/proc/${p}/status")" \
        "$(awk '/^RssShmem:/{print $2/1024}' "/proc/${p}/status")" \
        "$(grep -c 'memfd:perihelion-buffer' "/proc/${p}/maps" || true)"
    awk '/^[0-9a-f]+-[0-9a-f]+ .*memfd:perihelion-buffer/ { split($1, a, "-"); printf "         buffer %.2f MB\n", (strtonum("0x" a[2]) - strtonum("0x" a[1])) / 1048576 }' "/proc/${p}/maps"
}
echo "== $(basename "${bin}") — headless, supplementary${OUTPUT_SIZE:+, output ${OUTPUT_SIZE}}"
s=0
sleep 3
while [ "${s}" -le "${dur}" ]; do
    kill -0 "${sh_pid}" 2> /dev/null || { echo "shell exited"; tail -20 "${t}/shell.log"; exit 1; }
    row "${s}"
    sleep "${step}"
    s=$((s + step))
done
grep -h 'idle spare' "${t}/home/.config/perihelionbar-config/logs/perihelion-shell/trace.log" 2> /dev/null | sed 's/^/  log: /' | head -5 || true

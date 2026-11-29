#!/usr/bin/env bash
# headless, supplementary: Glance open/close cycles on a throwaway headless
# Mango (own HOME and XDG_RUNTIME_DIR, pixman, no DRM), RUNS runs of N
# cycles each, printing the shell's RSS / PSS / anon / fds / memfds after
# every run, so growth that levels off (first-open caches, allocator
# retention) shows apart from growth that keeps climbing. Not a CI test: it
# needs mango installed. Never touches the real session: only processes it
# started itself are signalled, by PID.
#   tests/headless/glance-cycles.sh SHELL_BIN [RUNS=3] [N=20]
#
# LEAK_REPORT=1 with a Debug build (DebugAllocator): after the runs the
# headless Mango is stopped, the shell's main() returns on the dead display
# and DebugAllocator prints every allocation never freed, with its stack;
# those leak reports are counted and the distinct allocation sites listed.
# Run once with N=0 for the baseline (startup allocations not freed at
# exit) and once with cycles: sites that only appear, or appear more often,
# with cycles are what Glance leaves behind per open.
set -eu
bin=$(readlink -f "${1:?usage: glance-cycles.sh SHELL_BIN [RUNS] [N]}")
runs=${2:-3}
n=${3:-20}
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
E=(env -i HOME="${t}/home" XDG_RUNTIME_DIR="${t}/run" PATH="${PATH}"
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1)

"${E[@]}" mango -c "${t}/home/.config/mango/config.conf" > "${t}/mango.log" 2>&1 &
mg_pid=$!
for _ in $(seq 50); do [ -S "${t}/run/wayland-0" ] && break; sleep 0.1; done
[ -S "${t}/run/wayland-0" ] || { echo "headless mango did not start"; tail -5 "${t}/mango.log"; exit 1; }

"${E[@]}" WAYLAND_DISPLAY=wayland-0 "${bin}" > "${t}/shell.log" 2>&1 &
sh_pid=$!
for _ in $(seq 50); do [ -S "${t}/run/perihelionbar-shell.sock" ] && break; sleep 0.1; done
sleep 1
kill -0 "${sh_pid}" 2> /dev/null || { echo "shell exited at start"; tail -20 "${t}/shell.log"; exit 1; }

cli() { "${E[@]}" WAYLAND_DISPLAY=wayland-0 "${bin}" "$@" > /dev/null 2>&1 || true; }
row() {
    local p=${sh_pid}
    printf '%-22s rss %6.1f  pss %6.1f  anon %6.1f MB  fds %3d  memfd %d\n' "$1" \
        "$(awk '/^VmRSS:/{print $2/1024}' "/proc/${p}/status")" \
        "$(awk '/^Pss:/{print $2/1024}' "/proc/${p}/smaps_rollup")" \
        "$(awk '/^RssAnon:/{print $2/1024}' "/proc/${p}/status")" \
        "$(find "/proc/${p}/fd" -mindepth 1 | wc -l)" \
        "$(find "/proc/${p}/fd" -mindepth 1 -lname 'memfd:*' | wc -l)"
}

echo "== $(basename "${bin}") $("${bin}" --version 2>/dev/null | head -1) — headless, supplementary"
row "start"
for r in $(seq "${runs}"); do
    for _ in $(seq "${n}"); do
        cli glance open; sleep 0.6
        cli glance close; sleep 0.5
    done
    sleep 2
    row "after run ${r} (${n} cycles)"
done
if kill -0 "${sh_pid}" 2> /dev/null; then
    echo "shell alive"
else
    echo "shell DIED"; tail -20 "${t}/shell.log"; exit 1
fi

if [ "${LEAK_REPORT:-0}" = 1 ]; then
    kill "${mg_pid}" 2> /dev/null || true
    for _ in $(seq 100); do kill -0 "${sh_pid}" 2> /dev/null || break; sleep 0.1; done
    if kill -0 "${sh_pid}" 2> /dev/null; then echo "shell did not exit on display loss"; exit 1; fi
    sh_pid=''
    echo "last shell log lines:"; tail -4 "${t}/shell.log" | sed 's/^/  | /'
    echo "leak reports: $(grep -c 'leaked:' "${t}/shell.log" || true)"
    # The first frame inside our own sources after each report = the site.
    awk '/leaked:/{want=1; next} want && /perihelion(bar)?-shell\/src\/|perihelionbar\/src\// {sub(/^[^ ]*\//, ""); print; want=0}' \
        "${t}/shell.log" | sed -E 's/: 0x[0-9a-f]+ in / in /' | sort | uniq -c | sort -rn | head -25
fi

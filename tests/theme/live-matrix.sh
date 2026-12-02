#!/usr/bin/env bash
# perihelion-theme on the LIVE desktop (manual, not CI). Two modes:
#
#   tests/theme/live-matrix.sh probe
#       Read only. kitty's color file, the live colors of a freshly started
#       kitty (its own private remote-control socket), fastfetch's ANSI
#       indexes mapped to those colors, and what perihelion-theme would make
#       now (--dry-run, nothing written).
#
#   tests/theme/live-matrix.sh matrix [SECOND_WALLPAPER]
#       Runs perihelion-theme --force for Material You and the palette in
#       your theme file, on the current wallpaper and a second one (the
#       swaybg picture is not changed: the image is passed to the theme
#       only), then Material -> palette -> Material, and checks every output
#       and reload. Your own btop.conf, kitty.conf, fastfetch config.jsonc
#       and gtk.css must come out byte-identical. At the end it themes once
#       more from your own settings and wallpaper, so the desktop is left as
#       a normal run would leave it.
#
# Only the kitty this script started is closed, by PID.
set -eu
mode=${1:-probe}
# PERIHELION_THEME=<checkout>/perihelion-theme tests a checkout before it is installed.
theme=${PERIHELION_THEME:-/usr/bin/perihelion-theme}
C="${XDG_CONFIG_HOME:-$HOME/.config}"
LOG="${XDG_STATE_HOME:-$HOME/.local/state}/perihelionbar/theme.log"

t=$(mktemp -d)
[ -n "${t:-}" ] && [ -d "$t" ] || exit 1
kpid='' bpid=''
cleanup() {
    [ -n "${kpid}" ] && kill "${kpid}" 2> /dev/null || true
    # SIGKILL: a btop that exits cleanly saves btop.conf, which is yours.
    [ -n "${bpid}" ] && kill -KILL "${bpid}" 2> /dev/null || true
    rm -rf -- "${t:?}"
}
trap cleanup EXIT

fails=0
check() { if "$@"; then echo "  ok    $*"; else echo "  FAIL  $*"; fails=1; fi; }

# A fresh kitty with the user's config plus a private socket: what a newly
# opened terminal shows. SIGUSR1 reloads it like every other kitty.
start_kitty() {
    kitty -o allow_remote_control=socket-only --listen-on "unix:${t}/kitty.sock" \
        --class perihelion-theme-check --title 'perihelion-theme check (closes itself)' \
        sh -c 'sleep 600' > /dev/null 2>&1 &
    kpid=$!
    local _
    for _ in $(seq 50); do
        [ -S "${t}/kitty.sock" ] && kitten @ --to "unix:${t}/kitty.sock" ls > /dev/null 2>&1 && return 0
        sleep 0.1
    done
    echo "could not start a kitty to read live colors" >&2
    return 1
}
live() { kitten @ --to "unix:${t}/kitty.sock" get-colors > "${t}/live"; }
lc() { awk -v k="$1" '$1 == k { print $2 }' "${t}/live"; }
fc() { awk -v k="$1" '$1 == k { print $2 }' "${C}/kitty/perihelion-colors.conf"; }

# fastfetch's escape codes: the ANSI index each part uses, and the live
# color that index has in the fresh kitty.
fastfetch_colors() {
    TERM=xterm-kitty script -qc 'fastfetch --logo-type builtin' /dev/null < /dev/null 2> /dev/null |
        head -n 12 > "${t}/ff" || true
    local logo key
    logo=$(grep -ao $'\e\\[1m\e\\[3[0-7]m *[^ \e]' "${t}/ff" | head -n 1 | grep -o '3[0-7]m' | head -n 1)
    key=$(grep -ao $'\e\\[1m\e\\[3[0-7]mOS' "${t}/ff" | grep -o '3[0-7]m' | head -n 1)
    logo=${logo%m}; key=${key%m}
    echo "    fastfetch logo: ANSI ${logo:-?} = color$(( ${logo:-30} - 30 )) = live $(lc "color$(( ${logo:-30} - 30 ))")"
    echo "    fastfetch OS key: ANSI ${key:-?} = color$(( ${key:-30} - 30 )) = live $(lc "color$(( ${key:-30} - 30 ))")"
    FF_LOGO=color$(( ${logo:-30} - 30 ))
}

show_kitty() {
    printf '    %-12s %-9s %-9s\n' role file live
    local k
    for k in foreground background color1 color2 color3 color6; do
        printf '    %-12s %-9s %-9s\n' "$k" "$(fc "$k")" "$(lc "$k")"
    done
}

if [ "${mode}" = probe ]; then
    echo "== kitty color file: $(head -n 1 "${C}/kitty/perihelion-colors.conf")"
    echo "    written $(date -r "${C}/kitty/perihelion-colors.conf" '+%F %T')"
    for p in $(pgrep -u "$(id -u)" -x kitty); do
        echo "    running kitty ${p}, started $(ps -o lstart= -p "$p")"
    done
    grep -qE '^[[:space:]]*allow_remote_control[[:space:]]+(yes|socket)' "${C}/kitty/kitty.conf" /etc/xdg/kitty/kitty.conf 2> /dev/null ||
        echo "    remote control is off in kitty.conf: running kittys can't be asked for their colors"
    start_kitty
    live
    echo "== fresh kitty: file vs live"
    show_kitty
    fastfetch_colors
    echo "== what perihelion-theme would make now (--dry-run, nothing written)"
    python3 -I "${theme}" --dry-run | python3 -I -c '
import json, sys
d = json.load(sys.stdin); m = d["matugen"]
print("    style", d["style"], "palette", d["palette"], "accents", d["accents"], "tint", d["tint"])
print("    bar  bg", m["bg_color"], "text", m["text_color"], "accent", m["border_color"])
t = d.get("terminal")
if t:
    print("    kitty", " ".join(f"{k}={t[k]}" for k in ("foreground", "background", "color1", "color2", "color3", "color6")))
'
    exit 0
fi

[ "${mode}" = matrix ] || { echo "usage: $0 probe | matrix [SECOND_WALLPAPER]" >&2; exit 2; }

# The wallpaper on screen, and a second one (argument, else another picture
# from the same folder).
read -r kind wall < "${C}/perihelion/wallpaper"
[ "${kind}" = image ] && [ -f "${wall}" ] || { echo "current wallpaper is not an image file" >&2; exit 1; }
second=${2:-}
if [ -z "${second}" ]; then
    second=$(find "$(dirname "${wall}")" -maxdepth 1 -type f \( -iname '*.png' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.webp' \) \
        ! -samefile "${wall}" -print 2> /dev/null | sort | head -n 1)
fi
[ -f "${second}" ] || { echo "no second wallpaper; pass one" >&2; exit 1; }
palette_line=$(grep -m1 '^palette=' "${C}/perihelionbar/theme" || echo palette=catppuccin-auto)

USER_FILES=("${C}/btop/btop.conf" "${C}/kitty/kitty.conf" "${C}/fastfetch/config.jsonc" "${C}/gtk-3.0/gtk.css" "${C}/gtk-4.0/gtk.css")
user_hash() { local f; for f in "${USER_FILES[@]}"; do [ -f "$f" ] && sha256sum "$f"; done | sha256sum | cut -c1-16; }
GENERATED=("perihelionbar/matugen.json" "kitty/perihelion-colors.conf" "btop/themes/perihelion.theme"
    "mango/colors.conf" "gtk-3.0/perihelion-glass.css" "gtk-4.0/perihelion-glass.css" "fuzzel/fuzzel.ini"
    "strata/themes/tokyo-night.toml" "mako/config" "perihelion/cmatrix-color")
gen_snapshot() { # DIR
    mkdir -p "$1"
    local g
    for g in "${GENERATED[@]}"; do [ -f "${C}/${g}" ] && install -D -m600 "${C}/${g}" "$1/${g}"; done
    return 0
}
BTOP_KEYS="main_bg main_fg title hi_fg selected_bg selected_fg inactive_fg graph_text meter_bg proc_misc
cpu_box mem_box net_box proc_box div_line proc_pause_bg proc_follow_bg proc_banner_bg proc_banner_fg
followed_bg followed_fg"
for g in temp cpu free cached available used download upload process; do
    BTOP_KEYS="${BTOP_KEYS} ${g}_start ${g}_mid ${g}_end"
done

# The bar and the shell reread matugen.json on SIGUSR1: count opens of the
# file (inotify, no root) while a run happens. The run itself opens it once
# to compare; the bar and the shell add one each.
watch_opens() { # SECONDS -> prints the number of opens of matugen.json
    python3 -I - "${C}/perihelionbar" "$1" <<'PY'
import ctypes, os, select, struct, sys, time
libc = ctypes.CDLL(None, use_errno=True)
fd = libc.inotify_init1(os.O_NONBLOCK)
libc.inotify_add_watch(fd, sys.argv[1].encode(), 0x20)  # IN_OPEN
print("ready", flush=True)
end, n = time.time() + float(sys.argv[2]), 0
while time.time() < end:
    if select.select([fd], [], [], 0.1)[0]:
        buf = os.read(fd, 65536); i = 0
        while i < len(buf):
            _wd, _mask, _cookie, ln = struct.unpack_from("iIII", buf, i)
            name = buf[i + 16:i + 16 + ln].rstrip(b"\0")
            n += name == b"matugen.json"; i += 16 + ln
print(n)
PY
}

run_case() { # STYLE IMAGE LABEL
    local style=$1 img=$2 label=$3 opens
    echo
    echo "== ${label}: style=${style} wallpaper=$(basename "${img}")"
    : > "${t}/w"
    watch_opens 4 > "${t}/w" &
    local wpid=$!
    until grep -q ready "${t}/w" 2> /dev/null; do sleep 0.05; done
    python3 -I "${theme}" --force --style "${style}" "${img}" > "${t}/out" 2> "${t}/err" || { cat "${t}/err"; fails=1; }
    wait "${wpid}"
    opens=$(tail -n 1 "${t}/w")
    sleep 0.5   # kitty's reload after SIGUSR1
    live
    python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); print("    matugen.json bg", m["bg_color"], "text", m["text_color"], "accent", m["border_color"], "accent2", m["cava_color"], "accent3", m["matrix_color"])' \
        "${C}/perihelionbar/matugen.json"
    show_kitty
    fastfetch_colors
    check test "$(fc color1)" = "$(lc color1)"                   # the fresh kitty reloaded the file
    check test "$(fc color6)" = "$(lc color6)"
    check test "$(lc "${FF_LOGO}")" = "$(fc "${FF_LOGO}")"     # fastfetch's logo color is the file's
    local k missing=''
    for k in ${BTOP_KEYS}; do grep -q "^theme\[${k}\]=\"#[0-9a-f]\{6\}\"$" "${C}/btop/themes/perihelion.theme" || missing="${missing} ${k}"; done
    check test -z "${missing}"                                   # every btop 1.4.8 key
    check grep -qx 'color_theme = "perihelion"' "${C}/btop/btop.conf"
    local applied
    applied=$(tail -n 1 "${LOG}" 2> /dev/null || true)
    echo "    theme.log: ${applied}"
    check grep -q "applied style=${style} wallpaper=${img}" <<< "${applied}"
    check grep -q 'perihelion-bar:[0-9]' <<< "${applied}"       # SIGUSR1 delivered to these PIDs
    check grep -q 'perihelion-shell:[0-9]' <<< "${applied}"
    check grep -q 'kitty:[0-9]' <<< "${applied}"
    if [ -n "${bpid}" ]; then
        check grep -q "btop:${bpid}" <<< "${applied}"           # SIGUSR2 delivered to our btop
        check kill -0 "${bpid}"                                  # ...which reloaded, not died
    fi
    echo "    matugen.json opened ${opens} times during the run (the run 1, bar 1, shell 1)"
    check test "${opens}" -ge 3
}

if ! command -v kitty > /dev/null || ! command -v kitten > /dev/null; then echo "needs kitty" >&2; exit 1; fi
before_user=$(user_hash)
start_kitty
if command -v btop > /dev/null; then
    # A btop in a pseudo-terminal, so a running btop is told (SIGUSR2).
    TERM=xterm-256color script -qfc "stty cols 120 rows 40; echo \$\$ > '${t}/btop.pid'; exec btop" /dev/null > /dev/null 2>&1 &
    for _ in $(seq 50); do [ -s "${t}/btop.pid" ] && break; sleep 0.1; done
    bpid=$(cat "${t}/btop.pid" 2> /dev/null || true)
    echo "btop for the check: ${bpid:-not started}"
fi
echo "second wallpaper: ${second}"
for img in "${wall}" "${second}"; do
    run_case material "${img}" "Material You"
    run_case catppuccin "${img}" "Palette (${palette_line#palette=})"
done

echo
echo "== Material -> palette -> Material: no leftovers"
python3 -I "${theme}" --force --style material "${wall}" > /dev/null 2>&1; gen_snapshot "${t}/m1"
python3 -I "${theme}" --force --style catppuccin "${wall}" > /dev/null 2>&1; gen_snapshot "${t}/p1"
python3 -I "${theme}" --force --style material "${wall}" > /dev/null 2>&1; gen_snapshot "${t}/m2"
python3 -I "${theme}" --force --style catppuccin "${wall}" > /dev/null 2>&1; gen_snapshot "${t}/p2"
check diff -r "${t}/m1" "${t}/m2"
check diff -r "${t}/p1" "${t}/p2"
echo "    files differing Material vs palette: $(diff -rq "${t}/m1" "${t}/p1" | wc -l) of $(find "${t}/m1" -type f | wc -l)"

echo
echo "== your own files untouched"
check test "$(user_hash)" = "${before_user}"

echo
echo "== back to your settings and wallpaper"
python3 -I "${theme}" --force > /dev/null 2>&1 || true
tail -n 1 "${LOG}"

(( fails )) && { echo "live matrix: FAILED"; exit 1; }
echo "live matrix: all passed"

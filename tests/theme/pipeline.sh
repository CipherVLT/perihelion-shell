#!/usr/bin/env bash
# perihelion-theme end to end in a throwaway home, with the real matugen
# when it is installed: the outputs btop, kitty and fastfetch read, a
# Material You -> palette -> Material You round trip that must leave
# byte-identical files and no extra ones, a palette following a new
# wallpaper, and the reload signals. Signals and gsettings calls land in a
# sandbox file (PERIHELION_THEME_SANDBOX), never on the desktop running it.
#   tests/theme/pipeline.sh
set -eu
repo=$(cd "$(dirname "$0")/../.." && pwd)
theme="${repo}/perihelion-theme"

t=$(mktemp -d)
[ -n "${t:-}" ] && [ -d "$t" ] || exit 1
trap 'rm -rf -- "${t:?}"' EXIT

export HOME="${t}/home" XDG_CONFIG_HOME="${t}/home/.config" XDG_CACHE_HOME="${t}/home/.cache"
export XDG_STATE_HOME="${t}/home/.local/state" PERIHELION_THEME_SHARE="${t}/share"
export PERIHELION_THEME_SANDBOX="${t}/sandbox.log"
unset MANGO_INSTANCE_SIGNATURE
C="${XDG_CONFIG_HOME}"
mkdir -p "${C}/kitty" "${C}/btop/themes" "${C}/perihelionbar" "${C}/fastfetch" "${t}/walls"
cp "${repo}/desktop/config/kitty/kitty.conf" "${C}/kitty/kitty.conf"
cp "${repo}/desktop/config/btop/btop.conf" "${C}/btop/btop.conf"
cp "${repo}/desktop/config/fastfetch/config.jsonc" "${C}/fastfetch/config.jsonc"

fails=0
check() { if "$@"; then echo "  ok    $*"; else echo "  FAIL  $*"; fails=1; fi; }
absent() { ! grep -q "$@"; }

# Two wallpapers: mostly dark, one with orange streaks, one with teal ones.
python3 -I - "${t}/walls" <<'PY'
import struct, sys, zlib, os
def png(path, px, w=96, h=64):
    raw = b"".join(b"\0" + b"".join(bytes(px(x, y)) for x in range(w)) for y in range(h))
    ch = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                           + ch(b"IDAT", zlib.compress(raw)) + ch(b"IEND", b""))
d = sys.argv[1]
png(os.path.join(d, "orange.png"), lambda x, y: (0xe8, 0x7a, 0x20) if y % 4 == 0 else (0x22, 0x1c, 0x18))
png(os.path.join(d, "teal.png"), lambda x, y: (0x20, 0xb8, 0xb0) if y % 4 == 0 else (0x16, 0x1e, 0x22))
PY

style() { # STYLE: write the theme settings file Perihelion Settings writes
    printf 'style=%s\npalette=catppuccin-auto\ntint=on\naccent=wallpaper\nscheme=scheme-content\nmode=dark\nglass=on\n' \
        "$1" > "${C}/perihelionbar/theme"
}
apply() { # IMAGE
    : > "${PERIHELION_THEME_SANDBOX}"
    python3 -I "${theme}" --force "$1" > "${t}/out" 2> "${t}/err" || { cat "${t}/err"; return 1; }
}
outputs() { # a fingerprint of every file the theme run wrote (not its cache/lock/log)
    (cd "${C}" && find . -type f ! -name '.*' -print0 | sort -z | xargs -0 sha256sum) > "${t}/fp"
    printf '%s files, %s' "$(wc -l < "${t}/fp")" "$(sha256sum < "${t}/fp" | cut -c1-16)"
}
key() { sed -n "s/^theme\[$1\]=\"\(#[0-9a-f]*\)\"$/\1/p" "${C}/btop/themes/perihelion.theme"; }
kitty() { sed -n "s/^$1[[:space:]]\{1,\}//p" "${C}/kitty/perihelion-colors.conf"; }
json() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "${C}/perihelionbar/matugen.json" "$1"; }

echo "== palette (Catppuccin auto) follows the wallpaper"
style catppuccin
apply "${t}/walls/orange.png"
orange_border=$(json border_color)
orange_acc=$(sed -n 's/.*accents \([a-z, ]*\).*/\1/p' "${t}/out")
apply "${t}/walls/teal.png"
teal_border=$(json border_color)
teal_acc=$(sed -n 's/.*accents \([a-z, ]*\).*/\1/p' "${t}/out")
echo "        orange -> ${orange_acc} (${orange_border}); teal -> ${teal_acc} (${teal_border})"
check test "${orange_border}" != "${teal_border}"
check grep -qE '^(peach|yellow|maroon|red)' <<< "${orange_acc}"
check grep -qE '^(teal|sky|green|sapphire)' <<< "${teal_acc}"
check grep -q 'Catppuccin' "${C}/kitty/perihelion-colors.conf"
check test "$(kitty cursor)" = "${teal_border}"             # the terminal follows the palette's accent
check test "$(key hi_fg)" = "${teal_border}"                # btop too

echo "== reload signals"
check grep -qx 'signal SIGUSR1 perihelion-bar' "${PERIHELION_THEME_SANDBOX}"
check grep -qx 'signal SIGUSR1 perihelion-shell' "${PERIHELION_THEME_SANDBOX}"
check grep -qx 'signal SIGUSR1 kitty' "${PERIHELION_THEME_SANDBOX}"
check grep -qx 'signal SIGUSR2 btop' "${PERIHELION_THEME_SANDBOX}"

echo "== btop, kitty, fastfetch outputs"
check test "$(grep -c '^theme\[[a-z_]*\]="#[0-9a-f]\{6\}"$' "${C}/btop/themes/perihelion.theme")" -eq 48
check grep -qx 'color_theme = "perihelion"' "${C}/btop/btop.conf"
check grep -qx 'globinclude perihelion-colors.conf' "${C}/kitty/kitty.conf"
check test "$(grep -c '^color[0-9]* *#[0-9a-f]\{6\}$' "${C}/kitty/perihelion-colors.conf")" -eq 16
check cmp -s "${repo}/desktop/config/fastfetch/config.jsonc" "${C}/fastfetch/config.jsonc"   # colors come through kitty
check grep -q '"keyColor": "31"' "${C}/fastfetch/config.jsonc"

if ! command -v matugen > /dev/null; then
    echo "== matugen is not installed: Material You checks skipped"
    (( fails )) && { echo "theme pipeline: FAILED"; exit 1; }
    echo "theme pipeline: all passed (palette only)"; exit 0
fi

echo "== Material You: matugen's colors in the bar, kitty and btop"
style material
apply "${t}/walls/teal.png"
primary=$(matugen image "${t}/walls/teal.png" -t scheme-content -m dark --dry-run --json hex --source-color-index 0 2> /dev/null |
    python3 -I -c 'import json,sys; c=json.load(sys.stdin)["colors"]["primary"]; c=c.get("dark",c); print((c.get("color") if isinstance(c,dict) else c).lower())')
echo "        matugen primary ${primary}"
check grep -q 'Material You' "${t}/out"
check test "$(json border_color)" = "${primary}"
check test "$(kitty cursor)" = "${primary}"
check test "$(key hi_fg)" = "${primary}"
check grep -q 'Material You' "${C}/kitty/perihelion-colors.conf"
m1=$(outputs)

echo "== Material You -> palette -> Material You leaves no trace"
style catppuccin
apply "${t}/walls/teal.png"
p1=$(outputs)
check test "$(kitty cursor)" != "${primary}"
check test "$(json border_color)" != "${primary}"
check absent card_bg_opacity "${C}/perihelionbar/matugen.json"
style material
apply "${t}/walls/teal.png"
m2=$(outputs)
style catppuccin
apply "${t}/walls/teal.png"
p2=$(outputs)
check test "${m1}" = "${m2}"
check test "${p1}" = "${p2}"
check test "${m1%% files*}" -eq "${p1%% files*}"   # the same set of files either way

(( fails )) && { echo "theme pipeline: FAILED"; exit 1; }
echo "theme pipeline: all passed"

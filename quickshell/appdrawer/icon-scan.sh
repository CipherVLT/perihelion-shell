#!/bin/sh
# Icon scan for the app drawer (Icons.qml runs it on start and on every open).
#
#   sh icon-scan.sh LAST_STAMP PIXMAPS_DIR THEME_ROOT...
#
# Prints, one per line:
#   @@theme NAME   the picked icon theme, then what it inherits (breadth
#                  first, at most 8, hicolor left out; Icons.qml ranks by it)
#   @@stamp HASH   a fingerprint of everything the result depends on
#   @@unchanged    when HASH equals LAST_STAMP; nothing else follows
#   /abs/path      otherwise: every candidate icon file
#
# The walk used to cover every theme under every root, plus flatpak's whole
# appstream catalogue. On a desktop with a dozen themes installed that was
# ~130,000 paths (~9 MB of text) parsed into a JS map on every Super+A. Now
# it is limited to:
#   - the picked theme, the themes it inherits, and hicolor, under each root
#     (flatpak exports included); inside them only */apps/* (depth <= 3,
#     which covers both 48x48/apps/x.svg and apps/48/x.svg layouts);
#   - loose files at the top of each root (~/.icons/Heroic.png) and the
#     pixmaps folder;
#   - names an installed desktop entry actually asks for (Icon=).
# And it does not walk at all when nothing it depends on has changed: the
# stamp covers the theme chain, the set of Icon= names, and the mtimes of
# every folder that can hold a candidate (a new file changes its folder's
# mtime). Folders are listed with -L so a variant theme linking into its
# base (Papirus-Dark, MacTahoe-dark) is followed, as before.
last=$1 pix=$2
shift 2

cfg="${XDG_CONFIG_HOME:-$HOME/.config}/gtk-3.0/settings.ini"
theme=$(sed -n "s/^[[:space:]]*gtk-icon-theme-name[[:space:]]*=[[:space:]]*//p" "$cfg" 2>/dev/null | head -n 1 | tr -d "\r")

# Theme chain, breadth first through Inherits=.
queue=$theme seen=, n=0 chain=
while [ -n "$queue" ] && [ "$n" -lt 8 ]; do
    t=${queue%%,*}
    if [ "$t" = "$queue" ]; then queue=; else queue=${queue#*,}; fi
    t=$(printf %s "$t" | tr -d " \t")
    case "$t" in "" | hicolor | */*) continue ;; esac
    case "$seen" in *",$t,"*) continue ;; esac
    seen="$seen$t," n=$((n + 1))
    chain="$chain$t
"
    inh=
    for r in "$@"; do
        if [ -f "$r/$t/index.theme" ] && [ -z "$inh" ]; then
            inh=$(sed -n "/^\[Icon Theme\]/,/^\[/s/^Inherits[[:space:]]*=[[:space:]]*//p" "$r/$t/index.theme" | head -n 1 | tr -d "\r")
        fi
    done
    [ -n "$inh" ] && queue="${queue:+$queue,}$inh"
done

# Theme folders to look in: the chain, then hicolor, under every root.
dirs=
for t in $chain hicolor; do
    for r in "$@"; do
        [ -d "$r/$t" ] && dirs="$dirs$r/$t
"
    done
done

# Icon= names of installed desktop entries (absolute paths need no lookup),
# from the same folders Quickshell's DesktopEntries reads: XDG_DATA_HOME and
# XDG_DATA_DIRS (flatpak's profile script puts its exports there).
apps="${XDG_DATA_HOME:-$HOME/.local/share}:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
names=$(
    IFS=:
    for d in $apps; do
        [ -d "$d/applications" ] && find -L "$d/applications" -name '*.desktop' -type f -exec \
            sed -n 's/^Icon[[:space:]]*=[[:space:]]*//p' {} + 2>/dev/null
    done | tr -d '\r' | grep -v '^/' | sort -u
)

# The fingerprint. Folders at depth <= 2 of a theme hold every file at
# depth <= 3; the roots and pixmaps hold the loose files.
stamp=$(
    {
        printf '%s\n' "$chain" "$names"
        printf %s "$dirs" | while IFS= read -r d; do
            find -L "$d" -maxdepth 2 -name '*@2x' -prune -o -type d -printf '%T@ %p\n' 2>/dev/null
        done
        for r in "$@" "$pix"; do
            [ -d "$r" ] && find -L "$r" -maxdepth 0 -printf '%T@ %p\n'
        done
        [ -d "$pix" ] && find -L "$pix" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n'
    } | cksum | tr ' ' '-'
)

printf %s "$chain" | sed 's/^/@@theme /'
echo "@@stamp $stamp"
if [ "$stamp" = "$last" ]; then
    echo "@@unchanged"
    exit 0
fi

pick() { # keep lines whose basename (no extension) is in $1
    NAMES=$1 awk '
        BEGIN { n = split(ENVIRON["NAMES"], a, "\n"); for (i = 1; i <= n; i++) if (a[i] != "") want[a[i]] = 1 }
        { b = $0; sub(/.*\//, "", b); sub(/\.[^.]*$/, "", b); if (b in want) print }'
}
found=$(
    {
        printf %s "$dirs" | while IFS= read -r d; do
            find -L "$d" -maxdepth 3 -name '*@2x' -prune -o -type f \
                \( -iname '*.png' -o -iname '*.svg' -o -iname '*.xpm' \) -print 2>/dev/null
        done
        for r in "$@"; do
            [ -d "$r" ] && find "$r" -mindepth 1 -maxdepth 1 -type f \
                \( -iname '*.png' -o -iname '*.svg' -o -iname '*.xpm' \) -print 2>/dev/null
        done
        [ -d "$pix" ] && find -L "$pix" -maxdepth 2 -type f \
            \( -iname '*.png' -o -iname '*.svg' -o -iname '*.xpm' \) -print 2>/dev/null
    } | pick "$names"
)
[ -n "$found" ] && printf '%s\n' "$found"

# A name none of the above has (kwalletmanager when GNOME's theme is picked)
# may still exist in another installed theme; look for just those names
# there, so the tile gets that art instead of a text glyph. Icons.qml ranks
# these below every chain/hicolor hit. Only runs when the stamp changed,
# and without -L: links inside other themes are not worth the walk.
missing=$(printf '%s\n' "$names" | FOUND=$found awk '
    BEGIN { n = split(ENVIRON["FOUND"], a, "\n")
            for (i = 1; i <= n; i++) { b = a[i]; sub(/.*\//, "", b); sub(/\.[^.]*$/, "", b); have[b] = 1 } }
    $0 != "" && !($0 in have)')
if [ -n "$missing" ]; then
    for r in "$@"; do
        for d in "$r"/*/; do
            d=${d%/}
            case "$dirs" in *"$d
"*) continue ;; esac
            [ -f "$d/index.theme" ] || continue
            find "$d" -maxdepth 3 -name '*@2x' -prune -o -type f \
                \( -iname '*.png' -o -iname '*.svg' -o -iname '*.xpm' \) -print 2>/dev/null
        done
    done | pick "$missing"
fi
exit 0

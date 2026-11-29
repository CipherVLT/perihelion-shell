#!/usr/bin/env bash
# The app drawer follows the picked icon theme, including variants that keep
# their icons behind links into a base theme (MacTahoe-dark, Papirus-Dark),
# and including a hicolor copy of the same app competing with it. The scan
# lists only names a desktop entry asks for, answers "unchanged" when nothing
# moved, and notices a new icon file or a new desktop entry. Runs the
# drawer's own scan script (icon-scan.sh) and ranking (read out of Icons.qml
# by tests/drawer-icons.js).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
h=$(mktemp -d)
trap 'rm -rf "${h}"' EXIT

mkdir -p "${h}/.config/gtk-3.0" "${h}/.icons" "${h}/.local/share/icons/hicolor/scalable/apps"
# Base theme, laid out like MacTahoe's installer does.
mkdir -p "${h}/.icons/Tahoe/apps/scalable"
printf '[Icon Theme]\nName=Tahoe\nInherits=hicolor\n' > "${h}/.icons/Tahoe/index.theme"
echo '<svg/>' > "${h}/.icons/Tahoe/apps/scalable/firefox.svg"
ln -s apps "${h}/.icons/Tahoe/apps@2x"
# The dark variant: own small icons, scalable ones linked from the base, and
# no Inherits of the base (as MacTahoe-dark ships).
mkdir -p "${h}/.icons/Tahoe-dark/apps/32"
printf '[Icon Theme]\nName=Tahoe-dark\nInherits=hicolor\n' > "${h}/.icons/Tahoe-dark/index.theme"
ln -s ../../Tahoe/apps/scalable "${h}/.icons/Tahoe-dark/apps/scalable"
# A light variant whose whole apps folder is a link.
mkdir -p "${h}/.icons/Tahoe-light"
printf '[Icon Theme]\nName=Tahoe-light\nInherits=hicolor\n' > "${h}/.icons/Tahoe-light/index.theme"
ln -s ../Tahoe/apps "${h}/.icons/Tahoe-light/apps"
# The app's own icon, which a themed one must beat.
echo '<svg/>' > "${h}/.local/share/icons/hicolor/scalable/apps/firefox.svg"
# Desktop entries: only these names are looked up.
mkdir -p "${h}/.local/share/applications" "${h}/share/applications" "${h}/pixmaps"
printf '[Desktop Entry]\nName=Firefox\nIcon=firefox\n' > "${h}/.local/share/applications/firefox.desktop"
printf '[Desktop Entry]\nName=Term\nIcon=utilities-terminal\n' > "${h}/share/applications/term.desktop"
printf '[Desktop Entry]\nName=Wallet\nIcon=wallet\n' > "${h}/share/applications/wallet.desktop"
printf '[Desktop Entry]\nName=Old\nIcon=oldapp\n' > "${h}/share/applications/old.desktop"
# Art outside an apps/ folder (Adwaita keeps app-like icons in legacy/).
mkdir -p "${h}/.icons/Tahoe/legacy/48"
echo '<svg/>' > "${h}/.icons/Tahoe/legacy/48/utilities-terminal.svg"
# Art no entry asks for: must not be listed.
echo '<svg/>' > "${h}/.icons/Tahoe/apps/scalable/unrelated.svg"
# A name only another installed theme has (kwalletmanager under Adwaita).
mkdir -p "${h}/.icons/Other/48x48/apps"
printf '[Icon Theme]\nName=Other\n' > "${h}/.icons/Other/index.theme"
echo '<svg/>' > "${h}/.icons/Other/48x48/apps/wallet.svg"
# A pixmaps-only app.
echo x > "${h}/pixmaps/oldapp.xpm"

fail=0
check() { # LABEL GOT WANT
    if [[ $2 == "$3" ]]; then echo "ok    $1"; else echo "FAIL  $1: got '$2', want '$3'"; fail=1; fi
}
for theme in Tahoe Tahoe-dark Tahoe-light; do
    printf '[Settings]\ngtk-icon-theme-name=%s\n' "${theme}" > "${h}/.config/gtk-3.0/settings.ini"
    got=$(node "${here}/drawer-icons.js" "${h}" firefox | awk '$1 == "firefox" {print $2}')
    want="${h}/.icons/${theme}/apps/scalable/firefox.svg"
    if [[ ${got} == "${want}" ]]; then
        echo "ok    ${theme}: ${got#"${h}"/}"
    else
        echo "FAIL  ${theme}: drawer picked ${got#"${h}"/}, want ${want#"${h}"/}"
        fail=1
    fi
done
printf '[Settings]\ngtk-icon-theme-name=Tahoe\n' > "${h}/.config/gtk-3.0/settings.ini"
js() { node "${here}/drawer-icons.js" "${h}" "$@"; }
out=$(js firefox utilities-terminal wallet oldapp unrelated)
pick() { awk -v n="$1" '$1 == n {print $2}' <<<"${out}"; }
check "legacy/ folder of the picked theme" "$(pick utilities-terminal)" "${h}/.icons/Tahoe/legacy/48/utilities-terminal.svg"
check "other theme fills a gap" "$(pick wallet)" "${h}/.icons/Other/48x48/apps/wallet.svg"
check "pixmaps" "$(pick oldapp)" "${h}/pixmaps/oldapp.xpm"
check "names no entry asks for are not listed" "$(pick unrelated)" "(none)"
check "only wanted names are listed" "$(awk '$1 == "names" {print $2}' <<<"${out}")" "firefox,oldapp,utilities-terminal,wallet"

stamp=$(awk '$1 == "stamp" {print $2}' <<<"${out}")
again=$(js --stamp "${stamp}" firefox)
check "same stamp: unchanged, no paths" "$(grep -c '^unchanged$' <<<"${again}") $(awk '$1 == "paths" {print $2}' <<<"${again}")" "1 0"

mkdir -p "${h}/.icons/Tahoe/apps/64"
echo '<svg/>' > "${h}/.icons/Tahoe/apps/64/newapp.svg"
printf '[Desktop Entry]\nName=New\nIcon=newapp\n' > "${h}/.local/share/applications/new.desktop"
new=$(js --stamp "${stamp}" newapp)
check "new icon + entry: rescanned" "$(grep -c '^unchanged$' <<<"${new}") $(awk '$1 == "newapp" {print $2}' <<<"${new}")" "0 ${h}/.icons/Tahoe/apps/64/newapp.svg"

stamp=$(awk '$1 == "stamp" {print $2}' <<<"${new}")
sleep 0.01
echo '<svg/>' > "${h}/.local/share/icons/hicolor/scalable/apps/newapp-extra.svg"
printf '[Desktop Entry]\nName=X\nIcon=newapp-extra\n' > "${h}/share/applications/x.desktop"
check "a new desktop entry changes the stamp" "$(js --stamp "${stamp}" | grep -c '^unchanged$')" 0
exit "${fail}"

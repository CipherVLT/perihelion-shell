#!/usr/bin/env bash
# A Flatpak installed while the app drawer's daemon is running must show up
# in the drawer without logging out. `appdrawer` starts the daemon with
# Flatpak's export folders in its environment (existing or not), and
# `appdrawer check-apps` (what the drawer calls on every open) restarts the
# daemon and opens the drawer again when the installed apps changed since the
# daemon started. A stand-in quickshell records what it is asked to do;
# nothing real is started.
# shellcheck disable=SC2329,SC2034  # helpers run through check()
set -uo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "${t}"' EXIT
fails=0
check() { if "$@"; then echo "  ok    $*"; else echo "  FAIL  $*"; fails=1; fi; }

bin=${t}/bin home=${t}/home
mkdir -p "${bin}" "${home}" "${t}/share/applications" "${t}/sys-flatpak"
echo '[Desktop Entry]' > "${t}/share/applications/base.desktop"
# The stand-in: kill takes the daemon down, ipc works only while one is up,
# anything else is "the daemon starting" (it records its environment).
cat > "${bin}/quickshell" <<EOS
#!/bin/sh
case "\$1" in
    -V) echo "Qt: 6.12.1 (built against 6.12.1)"; exit 0 ;;
    kill) echo "kill \$*" >> "${t}/calls"; rm -f "${t}/up"; exit 0 ;;
    ipc) echo "ipc \$*" >> "${t}/calls"; [ -f "${t}/up" ] && exit 0; exit 255 ;;
    *) echo "start \$* XDG_DATA_DIRS=\${XDG_DATA_DIRS}" >> "${t}/calls"; touch "${t}/up"; exit 0 ;;
esac
EOS
chmod 755 "${bin}/quickshell"

run() { # appdrawer ARGS with the stand-in, a private HOME and Flatpak system folder
    HOME=${home} XDG_DATA_HOME= XDG_STATE_HOME= XDG_CONFIG_HOME=${home}/.config PATH="${bin}:${PATH}" \
        XDG_DATA_DIRS="${t}/share" PERIHELION_FLATPAK_SYSTEM_EXPORTS="${t}/sys-flatpak" \
        PERIHELIONBAR_LOG_DIR="${t}/logs" sh "${repo}/appdrawer" "$@"
}
count() { grep -c -- "$1" "${t}/calls" 2>/dev/null || true; }
wait_for() { local i; for i in $(seq 1 50); do [ "$(count "$1")" -ge "$2" ] && return 0; sleep 0.1; done; return 1; }
user_exports=${home}/.local/share/flatpak/exports/share

echo "## start: Flatpak's folders are in the daemon's environment, and exist"
run start
check wait_for '^start' 1
start_line=$(grep '^start' "${t}/calls" | head -n 1)
check grep -qF "XDG_DATA_DIRS=${user_exports}:${t}/sys-flatpak:${t}/share" <<<"${start_line}"
check test -d "${user_exports}/applications"
check test -s "${home}/.local/state/perihelionbar/appdrawer-apps.stamp"

echo "## nothing installed since: check-apps does nothing"
before=$(wc -l < "${t}/calls")
run check-apps
check test "$(wc -l < "${t}/calls")" = "${before}"

echo "## a Flatpak is installed (an exported desktop file appears): the daemon restarts and the drawer opens"
ln -s /nonexistent/org.example.App.desktop "${user_exports}/applications/org.example.App.desktop"
old_stamp=$(cat "${home}/.local/state/perihelionbar/appdrawer-apps.stamp")
run check-apps
check test "$(count '^kill')" -ge 1
check test "$(count '^start')" = 2          # one new daemon, not two
check grep -q '^ipc .* call drawer open' "${t}/calls"
check test "$(cat "${home}/.local/state/perihelionbar/appdrawer-apps.stamp")" != "${old_stamp}"

echo "## the same state again: no further restart"
before=$(wc -l < "${t}/calls")
run check-apps
check test "$(wc -l < "${t}/calls")" = "${before}"

echo "## a system-wide Flatpak (its export folder is created, then filled)"
mkdir -p "${t}/sys-flatpak/applications"
touch "${t}/sys-flatpak/applications/org.example.Sys.desktop"
run check-apps
check test "$(count '^start')" = 3

echo "## an uninstall counts too"
rm -f "${user_exports}/applications/org.example.App.desktop"
run check-apps
check test "$(count '^start')" = 4

echo "## a daemon this script did not start (no stamp) is left alone"
rm -f "${home}/.local/state/perihelionbar/appdrawer-apps.stamp"
before=$(wc -l < "${t}/calls")
run check-apps
check test "$(wc -l < "${t}/calls")" = "${before}"

echo "## the usual keypress is unchanged: toggle reaches a running daemon in one call"
touch "${t}/up"
before_starts=$(count '^start')
run toggle
check grep -q '^ipc .* call drawer toggle' "${t}/calls"
check test "$(count '^start')" = "${before_starts}"

echo "## Flatpak's folders already in XDG_DATA_DIRS are not added twice"
rm -f "${t}/up" "${t}/calls"
HOME=${home} XDG_DATA_HOME= XDG_STATE_HOME= PATH="${bin}:${PATH}" PERIHELIONBAR_LOG_DIR="${t}/logs" \
    PERIHELION_FLATPAK_SYSTEM_EXPORTS="${t}/sys-flatpak" \
    XDG_DATA_DIRS="${user_exports}:${t}/sys-flatpak:${t}/share" sh "${repo}/appdrawer" start
check wait_for '^start' 1
check grep -qF "XDG_DATA_DIRS=${user_exports}:${t}/sys-flatpak:${t}/share" "${t}/calls"

echo "## the drawer asks for this check on every open"
check grep -q 'Quickshell.execDetached(\["appdrawer", "check-apps"\])' "${repo}/quickshell/appdrawer/Drawer.qml"

exit "${fails}"

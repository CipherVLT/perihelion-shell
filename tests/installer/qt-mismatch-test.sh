#!/usr/bin/env bash
# Quickshell built against another Qt than the one installed (Qt updated
# before the distro rebuilt Quickshell): it crashes at start "likely due to
# a Qt version mismatch". The installer's last checks must say so in plain
# words (warn only, per distro family), and the app drawer must not leave a
# crash dialog on the desktop: crash handler off, the crash logged to the
# session trace log. A stand-in quickshell; nothing real is started.
# shellcheck disable=SC2329,SC2034,SC2030,SC2031  # helpers run through check(); variables read by the sourced scripts; subshells scope PATH/HOME on purpose
set -uo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
t=$(mktemp -d)
trap 'rm -rf "${t}"' EXIT
fails=0
check() { if "$@"; then echo "  ok    $*"; else echo "  FAIL  $*"; fails=1; fi; }

bin=${t}/bin
mkdir -p "${bin}"
# quickshell -V -v prints what the real one does; ${t}/qt holds the line
# after "Qt: ". Started as a daemon it records its environment and
# arguments, then exits as ${t}/rc says (139 = SIGSEGV, as in the crash).
cat > "${bin}/quickshell" <<EOF
#!/bin/sh
if [ "\$1" = -V ]; then
    echo "===== Version Information ====="
    echo "Quickshell: 0.3.2 (revision , distributed by Arch Linux)"
    echo "Qt: \$(cat "${t}/qt")"
    echo
    echo "===== Build Information ====="
    exit 0
fi
case "\$1" in ipc|kill) exit 255 ;; esac
echo "args=\$* crash_handler_off=\${QS_DISABLE_CRASH_HANDLER:-}" >> "${t}/runs"
exit \$(cat "${t}/rc" 2>/dev/null || echo 0)
EOF
chmod 755 "${bin}/quickshell"
# pacman -Q quickshell prints ${t}/pacq; no file = not a pacman package
# (quickshell-git, or another distro).
cat > "${bin}/pacman" <<EOF
#!/bin/sh
[ "\$1" = -Q ] && [ -s "${t}/pacq" ] && exec cat "${t}/pacq"
exit 1
EOF
chmod 755 "${bin}/pacman"

# installer FAMILY: run the installer's Qt check with the stand-in.
installer() {
    (
        export PATH="${bin}:${PATH}" HOME="${t}/home"
        mkdir -p "${HOME}"
        source "${repo}/install.sh"
        STATE_DIR=${t}/state LOG_FILE=${t}/state/install.log
        mkdir -p "${STATE_DIR}"
        WARNINGS=() DISTRO_FAMILY=$1
        # shellcheck disable=SC1090
        source "${repo}/scripts/packages-$1.sh"
        source "${repo}/scripts/autostart.sh"
        check_quickshell_qt
        printf 'WARNINGS=%s\n' "${#WARNINGS[@]}"
    ) > "${t}/out" 2>&1
}
out_has() { grep -qF -- "$1" "${t}/out"; }

# next_pkgrel IN: what the installer would put in the PKGBUILD.
next_pkgrel_of() {
    (
        export PATH="${bin}:${PATH}" HOME="${t}/home"
        source "${repo}/install.sh"
        source "${repo}/scripts/autostart.sh"
        next_pkgrel "$1"
    )
}
# A pkgrel makepkg accepts (its own check, makepkg's lint_pkgrel).
makepkg_ok() { [[ $1 =~ ^[0-9]+(\.[0-9]+)?$ ]]; }
# NEW sorts above OLD as pacman compares pkgrels: vercmp where there is one
# (Arch), else integer[.integer] compared part by part (the CI runner).
rel_newer() {
    if command -v vercmp >/dev/null; then
        [ "$(vercmp "0.3.2-$1" "0.3.2-$2")" = 1 ]
    else
        local a=${1%%.*} b=${2%%.*} x=0 y=0
        [[ $1 == *.* ]] && x=${1#*.}
        [[ $2 == *.* ]] && y=${2#*.}
        (( a > b || (a == b && x > y) ))
    fi
}

echo "## next pkgrel: valid for makepkg, above the installed one"
command -v vercmp >/dev/null && echo "  (compared with vercmp)" || echo "  (no vercmp here: compared part by part)"
for pair in 1:1.1 1.1:1.2 1.2:1.3 1.9:1.10 2:2.1 2.10:2.11 10.1:10.2; do
    in=${pair%%:*} want=${pair#*:}
    got=$(next_pkgrel_of "${in}")
    check test "${got}" = "${want}"
    check makepkg_ok "${got}"
    check rel_newer "${got}" "${in}"
done
echo "## next pkgrel: no answer for a pkgrel makepkg would not have built"
no_pkgrel_for() { [ -z "$(next_pkgrel_of "$1" 2>/dev/null)" ]; }
for in in 1.1.1 1.1.0.1 1. .1 a 1.a ""; do
    check no_pkgrel_for "${in}"
done

echo "## Arch, Qt patch release only, quickshell from pacman: the exact rebuild"
echo "6.12.1 (built against 6.12.0)" > "${t}/qt"
echo "quickshell 0.3.2-1.1" > "${t}/pacq"
installer arch
check out_has "Quickshell was built for Qt 6.12.0, your system has Qt 6.12.1; the app drawer may crash. Only Qt's patch release changed (6.12.0 -> 6.12.1), so rebuilding the same Quickshell fixes it: git clone https://gitlab.archlinux.org/archlinux/packaging/packages/quickshell.git && cd quickshell && git checkout 0.3.2-1 && sed -i 's/^pkgrel=.*/pkgrel=1.2/' PKGBUILD && makepkg -si, then appdrawer restart"
check out_has "WARNINGS=1"
rel=$(sed -n "s/.*pkgrel=\([^/]*\)\/' PKGBUILD.*/\1/p" "${t}/out")
check makepkg_ok "${rel}"
check rel_newer "${rel}" 1.1
echo "quickshell 0.3.2-1" > "${t}/pacq"
installer arch
check out_has "git checkout 0.3.2-1 && sed -i 's/^pkgrel=.*/pkgrel=1.1/' PKGBUILD"
echo "quickshell 0.3.2-1.2" > "${t}/pacq"   # a local rebuild, Qt updated again
installer arch
check out_has "git checkout 0.3.2-1 && sed -i 's/^pkgrel=.*/pkgrel=1.3/' PKGBUILD"

old_fix='Run sudo pacman -Syu; if it persists, wait for the repo rebuild or rebuild quickshell against your Qt (docs/install/arch.md, "Quickshell built for another Qt"). QS_DISABLE_CRASH_HANDLER=1 only hides the crash dialog; it does not fix the crash.'
echo "## Arch, not a pacman package (quickshell-git): the general advice"
rm -f "${t}/pacq"
installer arch
check out_has "Quickshell was built for Qt 6.12.0, your system has Qt 6.12.1; the app drawer may crash. ${old_fix}"
check out_has "WARNINGS=1"
echo "## Arch, an installed pkgrel makepkg would reject: the general advice, no pkgrel"
echo "quickshell 0.3.2-1.1.1" > "${t}/pacq"
installer arch
check out_has "${old_fix}"
check test "$(grep -c 'pkgrel=' "${t}/out")" = 0
echo "## Arch, Qt minor release changed: the general advice (may need a newer Quickshell)"
echo "quickshell 0.3.2-1.1" > "${t}/pacq"
echo "6.13.0 (built against 6.12.1)" > "${t}/qt"
installer arch
check out_has "Quickshell was built for Qt 6.12.1, your system has Qt 6.13.0; the app drawer may crash. ${old_fix}"
echo "6.12.1 (built against 6.12.0)" > "${t}/qt"

echo "## Fedora and PikaOS: the same warning, their own package manager"
installer fedora
check out_has "Quickshell was built for Qt 6.12.0, your system has Qt 6.12.1; the app drawer may crash. Run sudo dnf upgrade --refresh"
installer pikaos
check out_has "your system has Qt 6.12.1; the app drawer may crash. Run sudo apt update && sudo apt full-upgrade"

echo "## matching Qt: no warning (Quickshell 0.3.2 prints \"built against\" even then)"
for qt in "6.12.1 (built against 6.12.1)" "6.12.1"; do
    echo "${qt}" > "${t}/qt"
    installer arch
    check out_has "WARNINGS=0"
    check test "$(grep -c 'Quickshell was built' "${t}/out")" = 0
done

echo "## no quickshell installed: no warning, no error"
mv "${bin}/quickshell" "${bin}/qs.off"
(
    export PATH="${bin}:/usr/bin:/bin" HOME="${t}/home"
    source "${repo}/install.sh"
    WARNINGS=() DISTRO_FAMILY=arch
    source "${repo}/scripts/packages-arch.sh"
    source "${repo}/scripts/autostart.sh"
    # Only a real quickshell outside the stand-in folder could answer.
    check_command() { [[ $1 != quickshell ]] && command -v "$1" >/dev/null; }
    check_quickshell_qt
    printf 'WARNINGS=%s\n' "${#WARNINGS[@]}"
) > "${t}/out" 2>&1
check out_has "WARNINGS=0"
mv "${bin}/qs.off" "${bin}/quickshell"

# drawer CMD: run the appdrawer script with the stand-in, then wait for its
# background watcher to log (or not).
logs=${t}/logs
log=${logs}/perihelion-session-start/trace.log
drawer() {
    rm -f "${t}/runs" "${log}"
    env HOME="${t}/home" PATH="${bin}:/usr/bin:/bin" PERIHELIONBAR_LOG_DIR="${logs}" XDG_DATA_HOME="${t}/data" \
        sh "${repo}/appdrawer" "$1" > /dev/null 2>&1
    local i=0
    while [ "${i}" -lt 50 ] && [ ! -s "${t}/runs" ]; do sleep 0.1; i=$((i + 1)); done
    sleep 0.5
}

echo "## app drawer crash (Qt mismatch): no crash dialog, logged with the versions"
echo "6.12.1 (built against 6.12.0)" > "${t}/qt"
echo 139 > "${t}/rc"
drawer start
check grep -q 'crash_handler_off=1' "${t}/runs"
check test "$(grep -c -- ' -d' "${t}/runs")" = 0
check grep -q 'appdrawer: quickshell crashed (signal 11); Qt 6.12.1 (built against 6.12.0): a Qt version mismatch' "${log}"

echo "## any other crash: logged, with where to find the details"
echo "6.12.1" > "${t}/qt"
echo 134 > "${t}/rc"
drawer start
check grep -q 'appdrawer: quickshell crashed (signal 6) (Qt 6.12.1); details: quickshell log -c appdrawer' "${log}"

echo "## any other exit with matching Qt: not called a mismatch; 255 is a status, not a signal"
echo "6.12.1 (built against 6.12.1)" > "${t}/qt"
echo 255 > "${t}/rc"
drawer start
check grep -q 'appdrawer: quickshell exited with status 255 (Qt 6.12.1); details: quickshell log -c appdrawer' "${log}"
check test "$(grep -c 'mismatch' "${log}")" = 0
echo 139 > "${t}/rc"
drawer start
check grep -q 'appdrawer: quickshell crashed (signal 11) (Qt 6.12.1); details: quickshell log -c appdrawer' "${log}"

echo "## stopped normally (quickshell kill, logout): nothing logged"
for rc in 0 143; do
    echo "${rc}" > "${t}/rc"
    drawer restart
    check grep -q 'crash_handler_off=1' "${t}/runs"
    check test ! -s "${log}"
done

exit "${fails}"

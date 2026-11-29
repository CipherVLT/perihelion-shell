#!/usr/bin/env bash
# desktop/bin/perihelion-screenshot against a fake slurp / grim / wl-copy:
# Esc saves nothing and leaves no slurp; a second press while a selection is
# open starts no second slurp; the selection times out; killing the script
# ends its slurp; a wl-copy left serving the clipboard does not keep the
# lock (the next screenshot still works).
set -uo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
shot=${repo}/desktop/bin/perihelion-screenshot
t=$(mktemp -d)
# shellcheck disable=SC2329  # runs from the EXIT trap
cleanup() {
    [[ -f ${t}/slurp.pids ]] && while read -r p; do kill "${p}" 2>/dev/null; done < "${t}/slurp.pids"
    pkill -f "${t}/clipd" 2>/dev/null
    rm -rf "${t}"
}
trap cleanup EXIT
fails=0
check() { if "$@"; then echo "  ok    $*"; else echo "  FAIL  $*"; fails=1; fi; }

mkdir -p "${t}/bin" "${t}/pics" "${t}/run"
export PATH="${t}/bin:${PATH}" XDG_RUNTIME_DIR="${t}/run" HOME="${t}/home" T="${t}"
# slurp: records its pid, then does what ${t}/slurp.mode says.
cat > "${t}/bin/slurp" <<'EOF'
#!/usr/bin/env bash
echo $$ >> "${T}/slurp.pids"
case $(cat "${T}/slurp.mode") in
    esc) exit 1 ;;
    ok) echo "10,20 300x200" ;;
    hang) exec sleep 30 ;;
esac
EOF
cat > "${t}/bin/grim" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "${T}/grim.args"
printf 'PNG' > "${@: -1}"
EOF
# wl-copy: like the real one, leaves a process behind serving the clipboard
# (with whatever fds it was given).
cat > "${t}/bin/wl-copy" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
printf '#!/bin/sh\nsleep 30\n' > "${T}/clipd"; chmod 755 "${T}/clipd"
setsid "${T}/clipd" > /dev/null 2>&1 < /dev/null &
echo copied >> "${T}/copies"
EOF
printf '#!/bin/sh\necho "%s"\n' "${t}/pics" > "${t}/bin/xdg-user-dir"
chmod 755 "${t}/bin/"*

live_slurps() { local n=0 p; [[ -f ${t}/slurp.pids ]] && while read -r p; do kill -0 "${p}" 2>/dev/null && n=$((n + 1)); done < "${t}/slurp.pids"; echo "${n}"; }
shots() { find "${t}/pics/Screenshots" -name '*.png' 2>/dev/null | wc -l; }

echo "## Esc: nothing saved, no slurp left"
echo esc > "${t}/slurp.mode"
"${shot}" region; rc=$?
check test "${rc}" = 0
check test "$(shots)" = 0
check test "$(live_slurps)" = 0

echo "## a box: saved with its geometry and copied"
echo ok > "${t}/slurp.mode"
"${shot}" region > /dev/null
check test "$(shots)" = 1
check grep -q -- "-g 10,20 300x200" "${t}/grim.args"
check test "$(wc -l < "${t}/copies")" = 1

echo "## the lock is free although wl-copy's helper still runs"
check pgrep -f "${t}/clipd"
sleep 1.1   # a new file name (one per second)
"${shot}" region > /dev/null
check test "$(shots)" = 2

echo "## second press while selecting: no second slurp"
: > "${t}/slurp.pids"
echo hang > "${t}/slurp.mode"
"${shot}" region & first=$!
sleep 0.5
start=${SECONDS}
"${shot}" region; rc=$?
check test "${rc}" = 0
check test $((SECONDS - start)) -le 1
check test "$(wc -l < "${t}/slurp.pids")" = 1
check test "$(live_slurps)" = 1

echo "## killing the script ends its slurp"
kill -TERM "${first}"; wait "${first}" 2>/dev/null
sleep 0.3
check test "$(live_slurps)" = 0

echo "## the selection times out"
: > "${t}/slurp.pids"
start=${SECONDS}
PERIHELION_SCREENSHOT_TIMEOUT=1 "${shot}" region; rc=$?
check test "${rc}" = 0
check test $((SECONDS - start)) -le 3
sleep 0.3
check test "$(live_slurps)" = 0
check test "$(shots)" = 2

echo "## full screen still works"
sleep 1.1
"${shot}" full > /dev/null
check test "$(shots)" = 3

exit "${fails}"

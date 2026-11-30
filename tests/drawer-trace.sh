#!/bin/sh
# App drawer timing on the real desktop: how long an open takes to show its
# first screen of icons, and how long tiles that scroll into view wait for
# theirs. Runs the drawer from this checkout (quickshell -p
# quickshell/appdrawer) with PERIHELION_DRAWER_TRACE=1 and reads the TRACE
# lines Trace.qml writes to the Quickshell log. Nothing is installed; the
# installed drawer is stopped and comes back on the next Super+A (its cold
# path).
#
#   tests/drawer-trace.sh cold      stop any drawer, start this one, open,
#                                   scroll top to bottom, close (the traced
#                                   drawer stays running for warm / rss)
#   tests/drawer-trace.sh warm      open the running traced drawer again,
#                                   scroll top to bottom, close
#   tests/drawer-trace.sh rss [N]   N open / scroll / close rounds (default 20),
#                                   the daemon's RSS and PSS after each
#   tests/drawer-trace.sh manual    you drive it: press Enter, the drawer
#                                   opens (cold if no traced drawer is up,
#                                   else warm), scroll by hand, close it with
#                                   Esc; the script reports on that close
#   tests/drawer-trace.sh stop      stop the traced drawer
#
# Each run prints a summary and keeps every TRACE line in
# ~/.local/state/perihelionbar/drawer-trace-<mode>-<time>.log. Times are
# "+ms" from the script's request (for cold: before the process started).
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
QML="$here/quickshell/appdrawer"
INSTALLED="${XDG_DATA_HOME:-$HOME/.local/share}/perihelionbar/appdrawer"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/perihelionbar"
QS=quickshell

ipc() { "$QS" ipc -p "$QML" call drawer "$1" >/dev/null 2>&1; }
ms() { date +%s%3N; }
# Every TRACE line the traced daemon has logged so far, colour codes off.
traces() {
    "$QS" log -p "$QML" 2>/dev/null | sed -e 's/\x1b\[[0-9;]*m//g' -n -e 's/.*TRACE /TRACE /p'
}
# Lines after the first $1 (the mark taken before a request).
since() { traces | tail -n "+$(($1 + 1))"; }
# Wait until a line after mark $1 contains $2, for at most $3 tenths of a s.
wait_for() {
    n=0
    while [ "$n" -lt "$3" ]; do
        if since "$1" | grep -q -- "$2"; then return 0; fi
        sleep 0.1
        n=$((n + 1))
    done
    echo "  (no \"$2\" after $(($3 / 10)) s)" >&2
    return 1
}
daemon_pid() {
    "$QS" list -p "$QML" 2>/dev/null | sed -n 's/^ *Process ID: *//p' | head -n 1
}

# Start the traced daemon in its own session (setsid), so it outlives this
# script and whatever runs it: a terminal or tool that tears down the
# script's process group on exit would otherwise take the drawer with it,
# and warm / rss / manual would find nothing to attach to. Idle quit is off
# (PERIHELION_DRAWER_IDLE_SEC=0); `stop` ends it.
start_daemon() {
    PERIHELION_DRAWER_TRACE=1 PERIHELION_DRAWER_IDLE_SEC=0 QS_DISABLE_CRASH_HANDLER=1 \
        setsid -f "$QS" -p "$QML" >/dev/null 2>&1 </dev/null
}
stop_all() {
    "$QS" kill -p "$INSTALLED" >/dev/null 2>&1 || true
    "$QS" kill -c appdrawer >/dev/null 2>&1 || true
    "$QS" kill -p "$QML" >/dev/null 2>&1 || true
    sleep 1
}
# Start the daemon and open it as soon as its IPC answers.
cold_open() {
    start_daemon
    n=0
    until ipc open; do
        n=$((n + 1))
        [ "$n" -lt 120 ] || { echo "drawer did not come up within 6 s" >&2; exit 1; }
        sleep 0.05
    done
    echo "cold: IPC open accepted +$(($(ms) - req)) ms after the request"
}

# One open, a scroll from top to bottom, a close. $1 = mark, $2 = request ms.
round() {
    wait_for "$1" "first-screen drawn" 100 || true
    sleep 0.8
    ipc traceScroll
    wait_for "$1" "traceScroll done" 400 || true
    sleep 0.7 # the scroll summary is logged 400 ms after the last move
    ipc close
    sleep 0.3
}

# Summary of the lines after mark $1, times from request $2; full log to $3.
report() {
    mkdir -p "$STATE"
    since "$1" | awk -v r="$2" '{ $2 = "+" ($2 - r); print }' > "$3"
    echo "--- key lines (+ms from request, then +ms from the drawer's open request)"
    grep -E 'boot|open request|grid (width|height)|icons scan|catalogue|frame first|first-screen|traceScroll|scroll (start|end)|close' "$3" | cut -c1-220
    late=$(grep -c 'tile late' "$3" || true)
    echo "--- tiles that were on screen without their icon: $late"
    grep 'tile late' "$3" | sort -t= -k3 -n -r 2>/dev/null | head -n 5 | cut -c1-160
    created=$(grep -c 'tile created' "$3" || true)
    echo "--- tiles built: $created  icon loads finished: $(grep -c 'icon status' "$3" || true)"
    echo "--- full log: $3"
}

mode=${1:-}
stamp=$(date +%Y%m%d-%H%M%S)
case $mode in
    cold)
        stop_all
        req=$(ms)
        cold_open
        round 0 "$req"
        report 0 "$req" "$STATE/drawer-trace-cold-$stamp.log"
        echo "traced drawer left running: '$0 warm', '$0 rss' or '$0 manual' next, '$0 stop' when done"
        ;;
    warm)
        [ -n "$(daemon_pid)" ] || { echo "no traced drawer running: run '$0 cold' first" >&2; exit 1; }
        mark=$(traces | wc -l)
        req=$(ms)
        ipc open
        echo "warm: IPC open returned +$(($(ms) - req)) ms after the request"
        round "$mark" "$req"
        report "$mark" "$req" "$STATE/drawer-trace-warm-$stamp.log"
        ;;
    rss)
        rounds=${2:-20}
        pid=$(daemon_pid)
        [ -n "$pid" ] || { echo "no traced drawer running: run '$0 cold' first" >&2; exit 1; }
        out="$STATE/drawer-trace-rss-$stamp.log"
        mkdir -p "$STATE"
        printf 'round rss_kib pss_kib\n' | tee "$out"
        i=1
        while [ "$i" -le "$rounds" ]; do
            mark=$(traces | wc -l)
            ipc open
            round "$mark" 0 2>/dev/null
            rss=$(awk '/^VmRSS:/{print $2}' "/proc/$pid/status")
            pss=$(awk '/^Pss:/{print $2}' "/proc/$pid/smaps_rollup")
            printf '%s %s %s\n' "$i" "$rss" "$pss" | tee -a "$out"
            i=$((i + 1))
        done
        awk 'NR > 1 { if (NR == 2) f = $2; l = $2; if ($2 > m) m = $2 }
             END { printf "rss first %.1f MiB, last %.1f MiB, max %.1f MiB\n", f/1024, l/1024, m/1024 }' "$out"
        echo "--- full log: $out"
        ;;
    manual)
        if [ -n "$(daemon_pid)" ]; then
            kind=warm
        else
            kind=cold
            stop_all
        fi
        echo "$kind run. When you press Enter the drawer opens; scroll it by hand"
        echo "the way you normally would, then close it with Esc (not Super+A:"
        echo "that starts the installed drawer). The report follows the close."
        read -r _
        if [ "$kind" = cold ]; then
            mark=0
            req=$(ms)
            cold_open
        else
            mark=$(traces | wc -l)
            req=$(ms)
            ipc open
        fi
        # Up to 5 minutes for the close; the last scroll summary is logged
        # 400 ms after the last move, before any close you make after it.
        wait_for "$mark" " close$" 3000 || true
        sleep 0.2
        report "$mark" "$req" "$STATE/drawer-trace-manual-$kind-$stamp.log"
        echo "traced drawer left running: '$0 manual' again for a warm run, '$0 stop' when done"
        ;;
    stop)
        "$QS" kill -p "$QML" >/dev/null 2>&1 || true
        echo "stopped; the installed drawer starts again on the next Super+A"
        ;;
    *)
        sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
        exit 2
        ;;
esac

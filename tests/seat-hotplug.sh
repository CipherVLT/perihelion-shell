#!/usr/bin/env bash
# A wl_pointer / wl_keyboard dies when the compositor drops that seat
# capability (Mango does when the last mouse or keyboard goes: unplugged, a
# USB reset) and a returning device needs a new one. So every getPointer()
# and getKeyboard() must sit in the code that follows the seat's
# capabilities (a function named sync* or seatListener), never in a
# one-shot setup like main(). Regression: the dock stopped taking clicks
# after the mouse was moved to another USB port.
set -euo pipefail
cd "$(dirname "$0")/.."
fail=0
while IFS= read -r f; do
    awk -v f="$f" '
        /^(pub )?fn [A-Za-z0-9_]+\(/ { name = $0; sub(/^(pub )?fn /, "", name); sub(/\(.*/, "", name) }
        /\.get(Pointer|Keyboard)\(\)/ && !/^[[:space:]]*\/\// {
            if (name !~ /^sync/ && name != "seatListener") {
                printf "FAIL  %s:%d: %s() takes a seat device outside the capability sync\n", f, NR, name
                bad = 1
            } else printf "ok    %s:%d: %s()\n", f, NR, name
        }
        END { exit bad }
    ' "$f" || fail=1
done < <(grep -rlE '\.get(Pointer|Keyboard)\(\)' --include='*.zig' perihelionbar perihelionbar-shell | grep -v zig-cache | sort)
# Each of those files must also release the object when the capability goes.
for f in $(grep -rlE '\.get(Pointer|Keyboard)\(\)' --include='*.zig' perihelionbar perihelionbar-shell | grep -v zig-cache); do
    grep -q '\.release()' "$f" || { echo "FAIL  $f never releases a seat device"; fail=1; }
done
(( fail == 0 )) && echo "seat hotplug: every pointer/keyboard follows the seat's capabilities"
exit "$fail"

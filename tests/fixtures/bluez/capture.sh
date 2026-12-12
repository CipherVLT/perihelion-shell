#!/usr/bin/env bash
# Re-captures the Bluetooth page's parser fixtures from the machine it runs
# on: bluetoothctl show, devices (all, Paired, Connected), info for every
# known device, and two seconds of the event monitor the page runs
# (`bluetoothctl --agent off`, which registers no agent). Read-only towards
# BlueZ: nothing is scanned, paired, trusted, connected or removed.
#
# Every Bluetooth address becomes a made-up one (00:11:22:33:44:00 for the
# adapter, then :01, :02, ... in the order met, the same address always
# the same), and the host's name becomes "host".
#   tests/fixtures/bluez/capture.sh [OUTDIR]   (default: this directory)
# The files named *-synthetic.* are written by hand and are not touched.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here}
[ -d "$out" ] || { echo "no such directory: $out"; exit 1; }
for t in bluetoothctl python3 timeout; do
    command -v "$t" > /dev/null || { echo "needs $t"; exit 1; }
done

t=$(mktemp -d)
[ -n "${t:-}" ] && [ -d "$t" ] || exit 1
trap 'rm -rf -- "${t:?}"' EXIT

bluetoothctl show > "$t/show.txt" 2>&1 || true
bluetoothctl devices > "$t/devices.txt" 2>&1 || true
bluetoothctl devices Paired > "$t/devices-paired.txt" 2>&1 || true
bluetoothctl devices Connected > "$t/devices-connected.txt" 2>&1 || true
i=0
while read -r _ addr _; do
    case "$addr" in ??:??:??:??:??:??) ;; *) continue ;; esac
    i=$((i + 1))
    bluetoothctl info "$addr" > "$t/info-$i.txt" 2>&1 || true
done < "$t/devices.txt"
# The monitor's own output, terminal codes and all (stdin held open, empty).
(sleep 2) | timeout 3 bluetoothctl --agent off > "$t/monitor.txt" 2>&1 || true

python3 -I - "$t" "$out" "$(uname -n)" << 'EOF'
import os, re, sys
src, dst, host = sys.argv[1:4]
MAC = re.compile(r'(?i)\b([0-9a-f]{2})([:_-])([0-9a-f]{2})\2([0-9a-f]{2})\2([0-9a-f]{2})\2([0-9a-f]{2})\2([0-9a-f]{2})\b')
seen = {}
show = open(os.path.join(src, 'show.txt'), encoding='utf-8', errors='replace').read()
m = MAC.search(show)
if m:  # the adapter first, so it is always :00
    seen[''.join(m.groups()[i] for i in (0, 2, 3, 4, 5, 6)).upper()] = 0
def fake(m):
    key = ''.join(m.groups()[i] for i in (0, 2, 3, 4, 5, 6)).upper()
    n = seen.setdefault(key, len(seen))
    return '00{0}11{0}22{0}33{0}44{0}{1:02X}'.format(m.group(2), n)
for name in sorted(os.listdir(src)):
    text = open(os.path.join(src, name), encoding='utf-8', errors='replace', newline='').read()
    text = MAC.sub(fake, text)
    text = re.sub(r'\b%s\b' % re.escape(host), 'host', text)
    with open(os.path.join(dst, name), 'w', encoding='utf-8', newline='') as f:
        f.write(text)
    print('wrote', os.path.join(dst, name))
EOF

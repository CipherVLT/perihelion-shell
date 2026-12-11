#!/usr/bin/env bash
# Re-captures the Sound page's parser fixtures from the PipeWire session of
# the machine it runs on, with serial numbers and machine identifiers taken
# out (object/device serials, bus paths, PCI and USB addresses, Bluetooth
# addresses, process ids, machine and session ids, the user's and host's
# names). Read-only towards PipeWire: it only lists. wpctl.txt is kept for
# comparing by eye; no parser reads it.
#   tests/fixtures/audio/capture.sh [OUTDIR]   (default: this directory)
# The files named *-synthetic.* are written by hand and are not touched.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=${1:-$here}
[ -d "$out" ] || { echo "no such directory: $out"; exit 1; }
for t in pactl pw-metadata pw-top wpctl python3; do
    command -v "$t" > /dev/null || { echo "needs $t"; exit 1; }
done

t=$(mktemp -d)
[ -n "${t:-}" ] && [ -d "$t" ] || exit 1
trap 'rm -rf -- "${t:?}"' EXIT

for what in sinks sources sink-inputs source-outputs cards; do
    pactl -f json list "$what" > "$t/$what.json"
done
pactl -f json info > "$t/info.json"
pw-metadata -n settings > "$t/settings.txt"
timeout 10 pw-top -b -n 2 > "$t/pw-top.txt"
wpctl status > "$t/wpctl.txt"

python3 -I - "$t" "$out" "$(id -un)" "$(uname -n)" "$HOME" << 'EOF'
import json, os, re, sys
src, dst, user, host, home = sys.argv[1:6]
DROP = re.compile(r'(serial|bus[-_.]path|bus[-_.]id|sysfs|machine[-_.]id|session[-_.]id|process\.id|process\.host|process\.user|cookie|long[-_]?card[-_]?name|longname|components|plugged)', re.I)
pci_map, usb_map = {}, {}
def scrub(s):
    if not isinstance(s, str):
        return s
    s = s.replace(home, '/home/user')
    s = re.sub(r'\b%s\b' % re.escape(user), 'user', s)
    s = re.sub(r'\b%s\b' % re.escape(host), 'host', s)
    s = re.sub(r'\b(pid|cookie):\d+', r'\1:0', s)
    s = re.sub(r'([0-9A-Fa-f]{2}[:_]){5}[0-9A-Fa-f]{2}', '00:11:22:33:44:55', s)
    def pci(m):
        return pci_map.setdefault(m.group(0), 'pci-0000_%02x_00.%d' % (len(pci_map) + 1, 0))
    s = re.sub(r'pci-[0-9a-f]{4}_[0-9a-f]{2}_[0-9a-f]{2}\.[0-9a-f]', pci, s)
    s = re.sub(r'usb-[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-9a-f]-[0-9.]+', 'usb-0000:00:00.0-1', s)
    return s
def walk(v):
    if isinstance(v, dict):
        return {k: walk(x) for k, x in v.items() if not DROP.search(k)}
    if isinstance(v, list):
        return [walk(x) for x in v]
    return scrub(v)
for name in sorted(os.listdir(src)):
    with open(os.path.join(src, name), encoding='utf-8', errors='replace') as f:
        text = f.read()
    if name.endswith('.json'):
        text = json.dumps(walk(json.loads(text)), indent=1, ensure_ascii=False) + '\n'
    else:
        text = '\n'.join(scrub(l) for l in text.splitlines()) + '\n'
    with open(os.path.join(dst, name), 'w', encoding='utf-8') as f:
        f.write(text)
    print('wrote', os.path.join(dst, name))
EOF

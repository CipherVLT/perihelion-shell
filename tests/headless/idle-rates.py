#!/usr/bin/env python3
"""headless: how often the bar, the dock or the shell wakes up and redraws at idle.

Everything runs in a temp folder: a headless Mango (pixman, no DRM), a private
D-Bus, stand-in command-line tools (pactl, nmcli, playerctl, makoctl, curl)
that only log their calls, and a stand-in for Mango's IPC socket, so title
changes, tag changes and focus changes happen exactly when the test says so.

  tests/headless/idle-rates.py BINARY SCENARIO [--seconds N] [--max-wakeups X]
                               [--max-commits X] [--max-commands X]

Scenarios (the bar unless noted):
  quiet    nothing happens
  tray     one tray app that gives an icon name (an SVG), as Steam does
  titles   the focused window's title changes twice a second
  player   a media player exists, paused
  playing  a media player plays (the progress line moves)
  audio    an audio client connects once a second; the volume never changes
  changes  checks, not rates: a new song, a tag change (bar) or a focus change
           (dock-changes) is drawn promptly, also in the middle of title churn
  Prefix with dock- for the dock, e.g. dock-titles.
  ssid     the network module shows the Wi-Fi name (nmcli is needed then)
  covered  a fullscreen window covers the bar
  off      the screen is switched off
  locked   the session is locked (needs LOCK_BIN=perihelion-lockscreen)
           covered and off then also check that the bar is right again at once
  shell    perihelion-shell (BINARY) with the clock, weather (overcast),
           fastfetch, network and processes cards
  Prefix with shell- for: rain (the weather card animates), covered, off, locked,
  e.g. shell-rain-covered.
  lock     perihelion-lockscreen (BINARY), nothing typed
  budget   the regression check CI runs: BINARY is the bar, --shell the shell.
           Measures quiet, titles and shell against the limits in BUDGET; a
           scenario over its limit is measured once more before it fails

Prints wakeups/s per thread (voluntary context switches), surface commits/s,
commands started, read calls/s, CPU and PSS. With --max-* it fails above them.
Needs: mango, dbus-daemon, python3-gobject. No sudo; signals only its own children.
SWAY=/path/to/sway runs on a headless sway instead: Mango's renderer needs a GPU,
which CI machines don't have. Mango's IPC is the stand-in either way.
"""
import argparse
import collections
import glob
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time

CARDS = {"clock": (900, 8), "weather": (900, 160), "fastfetch": (3, 0),
         "network": (600, 400), "processes": (900, 400)}
CARDS_OFF = ("media", "system", "calendar", "note1", "icons", "user")


def forecast(code):
    """An Open-Meteo answer with weather code `code` (3 overcast, 63 rain)."""
    day = [time.strftime("%Y-%m-%d", time.localtime(time.time() + 86400 * i)) for i in range(3)]
    return json.dumps({
        "latitude": 41.88, "longitude": -87.63, "timezone": "America/Chicago",
        "current": {"time": f"{day[0]}T12:00", "interval": 900, "temperature_2m": 4.6, "relative_humidity_2m": 71,
                    "apparent_temperature": 0.4, "is_day": 1, "precipitation": 0.0, "weather_code": code,
                    "surface_pressure": 1002.3, "wind_speed_10m": 18.7},
        "daily": {"time": day, "sunrise": [f"{d}T06:42" for d in day], "sunset": [f"{d}T16:28" for d in day],
                  "temperature_2m_max": [6.1, 9.4, 3.0], "temperature_2m_min": [1.2, 3.3, -2.0],
                  "weather_code": [code, 61, 71], "precipitation_probability_max": [10, 80, 5],
                  "uv_index_max": [1.35, 0.9, 1.1]}})


TOOLS = ("pactl", "nmcli", "playerctl", "makoctl", "curl", "wpctl", "nvidia-smi", "checkupdates")
ICON = ('<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32">'
        '<circle cx="16" cy="16" r="14" fill="#fff"/></svg>')


class FakeMango:
    """Mango's IPC socket: one-shot `get`, streamed `watch all-tags`."""

    def __init__(self, path):
        self.calls = collections.Counter()
        self.lock = threading.Lock()
        self.watchers = []
        self.tag = 1
        self.focus = 1
        self.title = 0
        self.srv = socket.socket(socket.AF_UNIX)
        self.srv.bind(path)
        self.srv.listen(16)
        threading.Thread(target=self._serve, daemon=True).start()

    def tags(self):
        return json.dumps({"all_tags": [{"monitor": "HEADLESS-1", "tags": [
            {"index": i, "is_active": i == self.tag, "is_urgent": False, "layout": "T",
             "client_count": 2 if i == 1 else 0} for i in range(1, 10)]}]}, separators=(",", ":"))

    def clients(self):
        return json.dumps({"clients": [
            {"id": i, "title": f"window {i} title {self.title}", "appid": app, "monitor": "HEADLESS-1",
             "tags": [1], "is_focused": i == self.focus} for i, app in ((1, "kitty"), (2, "firefox"))]},
            separators=(",", ":"))

    def announce(self):
        """Like Mango's printstatus(): the focused window first, then the tags."""
        focused = json.dumps({"id": self.focus, "title": f"window {self.focus} title {self.title}"})
        with self.lock:
            for what, line in (("watch focusing-client", focused), ("watch all-tags", self.tags())):
                for w in [x for x in self.watchers if x[0] == what]:
                    try:
                        w[1].sendall((line + "\n").encode())
                    except OSError:
                        self.watchers.remove(w)

    def _serve(self):
        while True:
            conn, _ = self.srv.accept()
            threading.Thread(target=self._client, args=(conn,), daemon=True).start()

    def _client(self, conn):
        buf = b""
        while b"\n" not in buf:
            chunk = conn.recv(4096)
            if not chunk:
                return
            buf += chunk
        cmd = buf.split(b"\n")[0].decode()
        self.calls[cmd] += 1
        if cmd.startswith("watch"):
            with self.lock:
                self.watchers.append((cmd, conn))
            return
        conn.sendall((self.clients() if cmd == "get all-clients" else self.tags()).encode() + b"\n")
        conn.close()


def fake_apps(kind):
    """Runs as its own process on the private bus: a tray app or a player."""
    import gi
    if kind == "cover":
        gi.require_version("Gtk", "4.0")
        from gi.repository import Gtk
        app = Gtk.Application(application_id="org.idletest.cover")

        def activate(a):
            w = Gtk.ApplicationWindow(application=a)
            w.fullscreen()
            w.present()
            print("registered", flush=True)
        app.connect("activate", activate)
        app.run([])
        return
    from gi.repository import Gio, GLib
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    if kind == "tray":
        xml = ('<node><interface name="org.kde.StatusNotifierItem">'
               '<property name="IconName" type="s" access="read"/>'
               '<signal name="NewIcon"/></interface></node>')
        state = {"icon": "idle-test"}
        info = Gio.DBusNodeInfo.new_for_xml(xml).interfaces[0]

        def icon_name(*_):
            print("asked for", state["icon"], flush=True)
            return GLib.Variant("s", state["icon"])
        bus.register_object("/StatusNotifierItem", info, None, icon_name, None)

        def register():
            try:
                bus.call_sync("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher",
                              "org.kde.StatusNotifierWatcher", "RegisterStatusNotifierItem",
                              GLib.Variant("(s)", ("/StatusNotifierItem",)), None, 0, 2000, None)
                print("registered", flush=True)
                return False
            except GLib.Error:
                return True
        GLib.timeout_add(200, register)

        def new_icon(*_):
            state["icon"] = "idle-test-2"
            bus.emit_signal(None, "/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon", None)
            return True
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR1, new_icon)
    else:
        iface = "org.mpris.MediaPlayer2.Player"
        xml = (f'<node><interface name="{iface}"><property name="PlaybackStatus" type="s" access="read"/>'
               '<property name="Metadata" type="a{sv}" access="read"/>'
               '<property name="Position" type="x" access="read"/>'
               + "".join(f'<property name="{c}" type="b" access="read"/>' for c in
                         ("CanControl", "CanPlay", "CanPause", "CanSeek", "CanGoNext", "CanGoPrevious"))
               + '</interface><interface name="org.mpris.MediaPlayer2">'
               '<property name="Identity" type="s" access="read"/></interface></node>')
        state = {"status": "Playing" if kind == "playing" else "Paused", "title": "First song", "t0": time.time()}

        def prop(_c, _s, _p, _i, name):
            if name.startswith("Can"):
                return GLib.Variant("b", True)
            if name == "Identity":
                return GLib.Variant("s", "Idle test")
            if name == "PlaybackStatus":
                return GLib.Variant("s", state["status"])
            if name == "Position":
                return GLib.Variant("x", int((time.time() - state["t0"]) * 1e6) if state["status"] == "Playing" else 5000000)
            return meta()

        def meta():
            return GLib.Variant("a{sv}", {"mpris:length": GLib.Variant("x", 200000000),
                                          "xesam:title": GLib.Variant("s", state["title"]),
                                          "xesam:artist": GLib.Variant("as", ["Somebody"])})
        for i in Gio.DBusNodeInfo.new_for_xml(xml).interfaces:
            bus.register_object("/org/mpris/MediaPlayer2", i, None, prop, None)
        Gio.bus_own_name_on_connection(bus, "org.mpris.MediaPlayer2.idletest", 0, None, None)
        print("registered", flush=True)

        def change(*_):
            state.update(title="Second song", status="Playing")
            bus.emit_signal(None, "/org/mpris/MediaPlayer2", "org.freedesktop.DBus.Properties", "PropertiesChanged",
                            GLib.Variant("(sa{sv}as)", (iface, {"PlaybackStatus": GLib.Variant("s", "Playing"),
                                                                "Metadata": meta()}, [])))
            return True
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR1, change)
    GLib.MainLoop().run()

# Wakeups/s. An announcement costs one wakeup to read, and the titles scenario
# sends two a second, so titles can't go below quiet + 2.
BUDGET = {"quiet": 2.0, "titles over quiet": 2.5, "shell": 3.0}


class Bench:
    def __init__(self, binary, dock=False, shell=False, ssid=False, code=3):
        self.t = tempfile.mkdtemp(prefix="idle-rates.")
        self.kids = []
        t = self.t
        for d in ("run", "bin", "home/.config/mango", "home/.config/perihelionbar",
                  "home/.local/share/icons/hicolor/scalable/apps"):
            os.makedirs(f"{t}/{d}")
        os.chmod(f"{t}/run", 0o700)
        for n in ("idle-test", "idle-test-2"):
            with open(f"{t}/home/.local/share/icons/hicolor/scalable/apps/{n}.svg", "w") as f:
                f.write(ICON)
        open(f"{t}/calls", "w").close()
        open(f"{t}/audio", "w").close()
        for tool in TOOLS:
            body = f'echo "{tool} $*" >> "{t}/calls"\n'
            if tool == "pactl":
                body += (f'case "$1" in subscribe) exec tail -n0 -f "{t}/audio" ;; '
                         f'get-sink-volume) echo "Volume: front-left: 1 / $(cat "{t}/vol")% / 0 dB" ;; '
                         'get-sink-mute) echo "Mute: no" ;; get-default-sink) echo sink0 ;; esac\n')
            elif tool == "playerctl":
                body += f'exec {shutil.which("playerctl") or "false"} "$@"\n'
            elif tool == "curl" and shell:
                body += f'case "$*" in *api.open-meteo*) exec cat "{t}/forecast" ;; esac\nexit 1\n'
            elif tool in ("curl", "makoctl", "nvidia-smi"):
                body += "exit 1\n"
            with open(f"{t}/bin/{tool}", "w") as f:
                f.write("#!/bin/sh\n" + body)
            os.chmod(f"{t}/bin/{tool}", 0o755)
        self.volume(40)
        mods = lambda *k: [{"kind": x, "enabled": True} for x in k]
        cfg = {"appearance": {"position": "top", "bar_height": 32, "animations_enabled": True},
               "modules": {"left": mods("distro", "workspaces", "mpris"), "center": [],
                           "right": mods("power", "battery", "volume", "notifications", "control_center",
                                         "network", "tray", "layout", "clock")},
               "launchers": [], "dock": {"enabled": dock}}
        font = os.environ.get("FONT")
        if font:
            cfg["appearance"]["font_path"] = font
        if ssid:
            next(m for m in cfg["modules"]["right"] if m["kind"] == "network")["mode"] = "ssid"
        with open(f"{t}/home/.config/perihelionbar/config.json", "w") as f:
            json.dump(cfg, f)
        if shell:
            with open(f"{t}/forecast", "w") as f:
                f.write(forecast(code))
            with open(f"{t}/home/.config/perihelionbar/shell.json", "w") as f:
                json.dump({"weather_latitude": 41.88, "weather_longitude": -87.63, "clock_seconds": False,
                           **({"font_path": font} if font else {}),
                           "widgets": [{"id": k, "x": x, "y": y} for k, (x, y) in CARDS.items()]}, f)
            with open(f"{t}/home/.config/perihelionbar/widgets-disabled", "w") as f:
                f.write("\n".join(CARDS_OFF) + "\n")
        open(f"{t}/home/.config/mango/config.conf", "w").close()
        self.env = {"HOME": f"{t}/home", "XDG_RUNTIME_DIR": f"{t}/run", "PATH": f"{t}/bin:{os.environ['PATH']}",
                    "DBUS_SESSION_BUS_ADDRESS": f"unix:path={t}/run/bus", "LANG": "C.UTF-8"}
        self.start(["dbus-daemon", "--session", "--nofork", f"--address=unix:path={t}/run/bus"], "dbus")
        self.wait(f"{t}/run/bus")
        sway = os.environ.get("SWAY")
        self.start([sway, "-c", "/dev/null"] if sway else ["mango", "-c", f"{t}/home/.config/mango/config.conf"],
                   "compositor", WLR_BACKENDS="headless", WLR_RENDERER="pixman", WLR_LIBINPUT_NO_DEVICES="1")
        self.display = os.path.basename(self.wait(f"{t}/run/wayland-[0-9]"))
        self.mango = FakeMango(f"{t}/run/fake-mango")
        extra = {"PERIHELIONBAR_DOCK": "1"} if dock else {}
        if os.environ.get("NO_IPC") is None:
            extra["MANGO_INSTANCE_SIGNATURE"] = f"{t}/run/fake-mango"
        self.proc = self.start([binary], "subject", WAYLAND_DISPLAY=self.display, WAYLAND_DEBUG="client", **extra)
        self.pid = self.proc.pid

    def volume(self, v):
        with open(f"{self.t}/vol", "w") as f:
            f.write(str(v))

    def audio_event(self, text):
        with open(f"{self.t}/audio", "a") as f:
            f.write(text + "\n")

    def wait(self, path):
        for _ in range(100):
            found = glob.glob(path)
            if found:
                return found[0]
            time.sleep(0.1)
        log = self.log("compositor") if os.path.exists(f"{self.t}/compositor.log") else ""
        raise SystemExit(f"{path} did not appear:\n{log[-2000:]}")

    def start(self, argv, name, **env):
        out = open(f"{self.t}/{name}.log", "w")
        p = subprocess.Popen(argv, env={**self.env, **env}, stdout=out, stderr=out, stdin=subprocess.DEVNULL)
        self.kids.append(p)
        return p

    def tool(self, *argv):
        subprocess.run(argv, env={**self.env, "WAYLAND_DISPLAY": self.display}, check=True)

    def app(self, kind):
        p = self.start([sys.executable, os.path.abspath(__file__), "--fake-app", kind], "app",
                       WAYLAND_DISPLAY=self.display, GSK_RENDERER="cairo", GDK_BACKEND="wayland")
        for _ in range(100):
            if "registered" in self.log("app"):
                return p
            time.sleep(0.1)
        raise SystemExit("the stand-in app did not register:\n" + self.log("app") + self.log("subject")[-1500:])

    def log(self, name):
        with open(f"{self.t}/{name}.log", errors="replace") as f:
            return f.read()

    def commits(self):
        return len(re.findall(r"wl_surface[@#]\d+\.commit\(", self.log("subject")))

    def calls(self):
        with open(f"{self.t}/calls") as f:
            return f.read().splitlines()

    def close(self):
        for p in reversed(self.kids):
            if p.poll() is None:
                p.terminate()
        for p in reversed(self.kids):
            try:
                p.wait(3)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
        shutil.rmtree(self.t)


def threads(pid):
    out = {}
    for d in glob.glob(f"/proc/{pid}/task/*"):
        try:
            with open(d + "/status") as f:
                s = f.read()
        except OSError:
            continue
        out[d.rsplit("/", 1)[1]] = (re.search(r"Name:\s+(.*)", s)[1],
                                    int(re.search(r"^voluntary_ctxt_switches:\s+(\d+)", s, re.M)[1]))
    return out


def field(path, pattern):
    with open(path) as f:
        return int(re.search(pattern, f.read(), re.M)[1])


def ticks(pid):
    with open(f"/proc/{pid}/stat") as f:
        s = f.read().rsplit(")", 1)[1].split()
    return int(s[11]) + int(s[12])


def children(pid):
    """Children of every thread: image decoders are not started by the main one."""
    out = {}
    for path in glob.glob(f"/proc/{pid}/task/*/children"):
        try:
            with open(path) as f:
                kids = f.read().split()
            for k in kids:
                with open(f"/proc/{k}/comm") as f:
                    out[k] = f.read().strip()
        except OSError:
            pass
    return out


def measure(b, seconds, every=None, action=None):
    seen = dict(children(b.pid))
    started = collections.Counter()
    t0, io0, c0, k0 = threads(b.pid), field(f"/proc/{b.pid}/io", r"^syscr: (\d+)"), b.commits(), ticks(b.pid)
    calls0, ipc0 = len(b.calls()), collections.Counter(b.mango.calls)
    start = time.monotonic()
    n = 0
    while time.monotonic() - start < seconds:
        if action and time.monotonic() - start >= n * every:
            action(n)
            n += 1
        for k, name in children(b.pid).items():
            if k not in seen:
                seen[k] = name
                started[name] += 1
        time.sleep(0.02)
        if b.proc.poll() is not None:
            raise SystemExit("the process exited:\n" + b.log("subject")[-3000:])
    el = time.monotonic() - start
    t1 = threads(b.pid)
    by_name = collections.Counter()
    for tid, (name, v) in t1.items():
        by_name[name] += v - t0.get(tid, (name, 0))[1]
    return {"threads": {k: v / el for k, v in by_name.items()}, "wakeups": sum(by_name.values()) / el,
            "commits": (b.commits() - c0) / el, "commands": sum(started.values()) / el, "started": started,
            "reads": (field(f"/proc/{b.pid}/io", r"^syscr: (\d+)") - io0) / el,
            "cpu": (ticks(b.pid) - k0) / os.sysconf("SC_CLK_TCK") / el * 100,
            "pss": field(f"/proc/{b.pid}/smaps_rollup", r"^Pss:\s+(\d+)") / 1024,
            "tools": collections.Counter(" ".join(c.split()[:2]) for c in b.calls()[calls0:]),
            "ipc": b.mango.calls - ipc0}


def show(name, r):
    print(f"{name}: {r['wakeups']:.2f} wakeups/s, {r['commits']:.2f} commits/s, {r['commands']:.2f} commands/s, "
          f"{r['reads']:.0f} reads/s, cpu {r['cpu']:.2f}%, PSS {r['pss']:.1f} MB")
    print("  threads  " + ", ".join(f"{k} {v:.2f}" for k, v in sorted(r["threads"].items(), key=lambda x: -x[1]) if v))
    for k in ("started", "tools", "ipc"):
        if r[k]:
            print(f"  {k:8} " + ", ".join(f"{a} x{n}" for a, n in r[k].most_common()))


def reacts(b, what, act, within, churn=False):
    """Whether `act` is followed by a new frame within `within` seconds."""
    if churn:
        for _ in range(6):
            b.mango.title += 1
            b.mango.announce()
            time.sleep(0.1)
    else:
        time.sleep(2.5)
    before = b.commits()
    t0 = time.monotonic()
    act()
    while time.monotonic() - t0 < within:
        if b.commits() > before:
            print(f"ok    {what}: drawn after {(time.monotonic() - t0) * 1000:.0f} ms")
            return []
        time.sleep(0.01)
    return [f"{what}: nothing drawn within {within} s"]


def check_changes(b, dock):
    def tag(n):
        b.mango.tag = n
        b.mango.announce()

    def focus(n):
        b.mango.focus = n
        b.mango.announce()
    if dock:
        return (reacts(b, "focus change", lambda: focus(2), 0.5)
                + reacts(b, "focus change during title churn", lambda: focus(1), 0.5, churn=True))
    player = b.app("player")
    tray = b.app("tray")
    time.sleep(2)
    # Asked for, not drawn: a tray outside the drawer is only visible while
    # the drawer is open.
    tray.send_signal(signal.SIGUSR1)
    time.sleep(0.5)
    asked = b.log("app").count("asked for idle-test-2")
    icons = [] if asked == 1 else [f"tray app's new icon: asked for {asked} times instead of once"]
    b.volume(55)
    louder = reacts(b, "volume change", lambda: b.audio_event("Event 'change' on sink #35"), 0.5)
    return (icons + louder + reacts(b, "tray app closed", tray.terminate, 0.5) + reacts(b, "new song", lambda: player.send_signal(signal.SIGUSR1), 0.5)
            + reacts(b, "tag change", lambda: tag(2), 0.5)
            + reacts(b, "tag change during title churn", lambda: tag(3), 0.5, churn=True))


def churn(b):
    b.mango.title += 1
    b.mango.announce()


def budget(a):
    """True if every rate is within BUDGET."""
    def rate(binary, sc):
        b = Bench(os.path.abspath(binary), shell=sc == "shell")
        try:
            time.sleep(2 + a.settle)
            r = measure(b, a.seconds, 0.5, (lambda _: churn(b)) if sc == "titles" else None)
            if not b.commits():
                raise SystemExit(f"{sc}: nothing was ever drawn:\n" + b.log("subject")[-3000:])
        finally:
            b.close()
        show(sc, r)
        return r

    def check(binary, sc, top):
        for attempt in (1, 2):
            r = rate(binary, sc)
            over = [f"{r['wakeups']:.2f} wakeups/s, limit {top:.2f}"] if r["wakeups"] > top else []
            if r["commands"]:
                over.append(f"started {dict(r['started'])}, limit none")
            print(f"{'FAIL' if over else 'ok'}  {sc}: " + ("; ".join(over) or f"at most {top:.2f} wakeups/s, no commands"),
                  flush=True)
            if not over:
                return r
        return None

    quiet = check(a.binary, "quiet", BUDGET["quiet"])
    titles = quiet and check(a.binary, "titles", quiet["wakeups"] + BUDGET["titles over quiet"])
    shell = check(a.shell, "shell", BUDGET["shell"])
    return bool(titles and shell)


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--fake-app":
        return fake_apps(sys.argv[2])
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("binary")
    ap.add_argument("scenario")
    ap.add_argument("--seconds", type=float, default=20)
    ap.add_argument("--settle", type=float, default=6)
    ap.add_argument("--screenshot", help="PNG of the headless screen at the end (needs grim)")
    ap.add_argument("--after", help="PNG after covered/off ended (tag 4 must be active)")
    for k in ("wakeups", "commits", "commands"):
        ap.add_argument(f"--max-{k}", type=float)
    ap.add_argument("--shell", help="perihelion-shell, for budget")
    a = ap.parse_args()
    if a.scenario == "budget":
        if not a.shell:
            ap.error("budget needs --shell")
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
        sys.exit(not budget(a))
    dock = a.scenario.startswith("dock-")
    sc = a.scenario.removeprefix("dock-")
    shell = sc.split("-")[0] == "shell"
    rain = shell and "rain" in sc
    if shell:
        sc = sc.split("-")[-1]
    b = Bench(os.path.abspath(a.binary), dock, shell, sc == "ssid", 63 if rain else 3)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    bad = []
    try:
        time.sleep(2)
        if sc == "changes":
            time.sleep(a.settle)
            bad = check_changes(b, dock)
            sys.exit(bool(bad))
        every = action = None
        if sc in ("tray", "player", "playing"):
            b.app(sc)
        elif sc == "titles":
            def action(_):
                churn(b)
            every = 0.5
        elif sc == "audio":
            def action(n):
                b.audio_event(f"Event 'new' on client #{n}\nEvent 'remove' on client #{n}")
            every = 1
        show_again = None
        if sc == "covered":
            cover = b.app("cover")
            show_again = cover.terminate
        elif sc == "off":
            b.tool("wlr-randr", "--output", "HEADLESS-1", "--off")
            show_again = lambda: b.tool("wlr-randr", "--output", "HEADLESS-1", "--on")
        elif sc == "locked":
            b.start([os.path.abspath(os.environ["LOCK_BIN"])], "lock", WAYLAND_DISPLAY=b.display)
        time.sleep(a.settle)
        r = measure(b, a.seconds, every, action)
        if a.screenshot and sc != "off":
            b.tool("grim", a.screenshot)
        if show_again:
            b.mango.tag = 4  # changed while hidden: must show when it's back
            b.mango.announce()
            time.sleep(1)
            c0 = b.commits()
            show_again()
            time.sleep(1.5)
            print(f"  shown again: {b.commits() - c0} commits in 1.5 s")
            if a.after:
                b.tool("grim", a.after)
        show(a.scenario, r)
        for k in ("wakeups", "commits", "commands"):
            top = getattr(a, f"max_{k}")
            if top is not None and r[k] > top:
                bad.append(f"{k}/s {r[k]:.2f} is above {top}")
    finally:
        b.close()
        for x in bad:
            print("FAIL", x)
    sys.exit(bool(bad))


if __name__ == "__main__":
    main()

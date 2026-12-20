"""Tests for perihelion-theme. Run: python3 -I theme/test-perihelion-theme.py

Builds small PNGs (no image libraries needed to make them), runs the script
in a throwaway home folder and checks what it picks and what it writes."""

import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
import importlib.util
from importlib.machinery import SourceFileLoader

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(ROOT, "perihelion-theme")
_loader = SourceFileLoader("perihelion_theme", SCRIPT)
pt = importlib.util.module_from_spec(importlib.util.spec_from_loader("perihelion_theme", _loader))
_loader.exec_module(pt)
failures = 0


def check(cond, what):
    global failures
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        failures += 1


def png(path, pixel_fn, w=64, h=64):
    raw = b"".join(b"\x00" + b"".join(bytes(pixel_fn(x, y)) for x in range(w)) for y in range(h))

    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def run(home, *args):
    # The sandbox file takes the reload signals and gsettings/mmsg calls, so
    # a test run never recolors the desktop it runs on.
    env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=os.path.join(home, ".config"),
               XDG_CACHE_HOME=os.path.join(home, ".cache"),
               XDG_STATE_HOME=os.path.join(home, ".local", "state"),
               PERIHELION_THEME_SANDBOX=os.path.join(home, "sandbox.log"),
               PERIHELION_THEME_SHARE=os.path.join(home, "share"))
    env.pop("MANGO_INSTANCE_SIGNATURE", None)
    return subprocess.run([sys.executable, "-I", SCRIPT, *args], env=env,
                          capture_output=True, text=True, check=False)


def dry(home, *args):
    r = run(home, "--dry-run", *args)
    if r.returncode != 0:
        print(r.stderr)
    return json.loads(r.stdout)


# 1. The palette matches the four presets shipped in theme/presets.
for flavor in pt.FLAVORS:
    with open(os.path.join(ROOT, "theme", "presets", flavor + ".json"), encoding="utf-8") as f:
        preset = json.load(f)
    vals = set(pt.PALETTES[flavor].values())
    check(all(v.lstrip("#").lower() in vals for v in preset.values()),
          f"{flavor}: every preset color is a Catppuccin {flavor} color")
    check(len(pt.PALETTES[flavor]) == 26, f"{flavor}: all 26 colors")

tmp = tempfile.mkdtemp()
try:
    home = os.path.join(tmp, "home")
    os.makedirs(home)
    img = lambda n: os.path.join(tmp, n)  # noqa: E731

    # 2. Picking.
    png(img("dark-red.png"), lambda x, y: (200, 30, 40) if x < 20 else (18, 18, 24))
    d = dry(home, img("dark-red.png"))
    check(d["flavor"] == "mocha", f"dark picture -> mocha ({d['flavor']})")
    check(d["accents"][0] in ("red", "maroon", "flamingo"), f"red streak -> red accent ({d['accents'][0]})")
    check(len(set(d["accents"])) == 3, "three different accents")

    png(img("light.png"), lambda x, y: (235, 238, 245) if y > 10 else (40, 110, 230))
    d = dry(home, img("light.png"))
    check(d["flavor"] == "latte", f"light picture -> latte ({d['flavor']})")
    check(d["accents"][0] in ("blue", "sapphire", "sky", "lavender"), f"blue band -> blue accent ({d['accents'][0]})")

    png(img("grey.png"), lambda x, y: ((x * 3) % 200,) * 3)
    d = dry(home, img("grey.png"))
    check(d["accents"] == ["blue", "pink", "yellow"], f"grey picture -> Perihelion's accents ({d['accents']})")

    png(img("green-purple.png"), lambda x, y: (60, 170, 70) if x < 32 else (140, 70, 200))
    d = dry(home, img("green-purple.png"), "--flavor", "macchiato")
    check(d["flavor"] == "macchiato", "--flavor is honored")
    check({"green"} <= set(d["accents"]) and ({"mauve", "lavender"} & set(d["accents"])),
          f"green and purple both picked ({d['accents']})")
    d = dry(home, img("green-purple.png"), "--accent", "flavor")
    check(d["accents"] == ["blue", "pink", "yellow"], "--accent flavor -> blue, pink, yellow")
    d = dry(home, "--color", "#24273a")
    check(d["flavor"] in ("mocha", "macchiato"), f"plain dark color -> dark flavor ({d['flavor']})")

    # 3. Writing, in a home laid out like a fresh Perihelion install.
    cfg = os.path.join(home, ".config")
    share = os.path.join(home, "share")
    os.makedirs(os.path.join(share, "fuzzel"))
    shipped_fuzzel = "[main]\nfont=Noto Sans:size=12\n\n[colors]\nbackground=24273add\ntext=cad3f5ff\n\n[border]\nwidth=2\n"
    for rel, text in (("fuzzel/fuzzel.ini", shipped_fuzzel),):
        with open(os.path.join(share, rel), "w", encoding="utf-8") as f:
            f.write(text)
        os.makedirs(os.path.dirname(os.path.join(cfg, rel)), exist_ok=True)
        with open(os.path.join(cfg, rel), "w", encoding="utf-8") as f:
            f.write(text)
    os.makedirs(os.path.join(cfg, "mango"))
    os.makedirs(os.path.join(cfg, "kitty"))
    with open(os.path.join(cfg, "mango", "config.conf"), "w", encoding="utf-8") as f:
        f.write("focus_color=0x8aadf4ff\n")
    os.makedirs(os.path.join(cfg, "perihelionbar"))
    with open(os.path.join(cfg, "perihelionbar", "theme"), "w", encoding="utf-8") as f:
        f.write("flavor=macchiato\naccent=wallpaper\ntint=off\n")

    r = run(home, img("green-purple.png"))
    check(r.returncode == 0, "full run succeeds" + ("" if r.returncode == 0 else ": " + r.stderr))
    with open(os.path.join(cfg, "perihelionbar", "matugen.json"), encoding="utf-8") as f:
        mj = json.load(f)
    check(len([k for k in mj if k.endswith("_color")]) == 15 and mj["bg_color"] == "#24273a", "matugen.json: 15 keys, Macchiato base (theme file honored)")
    check(mj["bezel_color"] != mj["cava_color"] != mj["matrix_color"], "wave gradient gets three colors")
    check(all(mj.get(k, "").startswith("#") for k in ("popup_bg_color", "popup_hover_color", "popup_separator_color")),
          "matugen.json carries the app drawer's popup colors")
    check(not os.path.exists(os.path.join(cfg, "nwg-drawer", "drawer.css")), "no nwg-drawer CSS any more")
    fz = pt.read(os.path.join(cfg, "fuzzel", "fuzzel.ini"))
    check("[main]\nfont=Noto Sans:size=12" in fz and "[border]\nwidth=2" in fz, "fuzzel.ini: other sections untouched")
    check("border=" + mj["border_color"].lstrip("#") + "ff" in fz, "fuzzel.ini: colors follow the accent")
    st = pt.read(os.path.join(cfg, "strata", "themes", "tokyo-night.toml"))
    check(st and 'accent = "' + mj["border_color"] + '"' in st, "Strata theme written")
    mc = pt.read(os.path.join(cfg, "mango", "config.conf"))
    check(mc.count("source_optional=~/.config/mango/colors.conf") == 1, "Mango config sources colors.conf")
    check("focus_color=0x" + mj["border_color"].lstrip("#") in pt.read(os.path.join(cfg, "mango", "colors.conf")),
          "Mango border follows the accent")

    # 4. Second run: nothing changes; a different wallpaper changes everything.
    before = {p: pt.read(os.path.join(cfg, p)) for p in ("perihelionbar/matugen.json", "mango/config.conf")}
    run(home, img("green-purple.png"), "--force")
    check(all(pt.read(os.path.join(cfg, p)) == t for p, t in before.items()), "same wallpaper: same files, source line not repeated")
    run(home, img("dark-red.png"))
    check(pt.read(os.path.join(cfg, "perihelionbar", "matugen.json")) != before["perihelionbar/matugen.json"], "new wallpaper: new colors")

    # 4b. The same wallpaper again without --force does nothing. Through a
    # wrapper (output to a file or pipe) that leaves no trace in theme.log;
    # from a terminal it says so on stderr, and still writes no log line.
    log_path = os.path.join(home, ".local", "state", "perihelionbar", "theme.log")
    log_before = pt.read(log_path) or ""
    r = run(home, img("dark-red.png"))
    check(r.returncode == 0 and r.stdout == "" and r.stderr == "" and (pt.read(log_path) or "") == log_before,
          f"unchanged, not a terminal: silent, no theme.log line ({r.stderr.strip()!r})")
    import pty
    master, slave = pty.openpty()
    env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=cfg, XDG_CACHE_HOME=os.path.join(home, ".cache"),
               XDG_STATE_HOME=os.path.join(home, ".local", "state"),
               PERIHELION_THEME_SANDBOX=os.path.join(home, "sandbox.log"),
               PERIHELION_THEME_SHARE=os.path.join(home, "share"))
    env.pop("MANGO_INSTANCE_SIGNATURE", None)
    p = subprocess.run([sys.executable, "-I", SCRIPT, img("dark-red.png")], env=env,
                       stdout=subprocess.PIPE, stderr=slave, check=False)
    os.close(slave)
    said = b""
    try:
        while True:
            chunk = os.read(master, 4096)
            if not chunk:
                break
            said += chunk
    except OSError:  # EIO once the terminal's other end is closed
        pass
    os.close(master)
    check(p.returncode == 0 and b"unchanged since the last run; nothing to do (--force redoes it)" in said
          and (pt.read(log_path) or "") == log_before,
          f"unchanged, from a terminal: says so on stderr, no theme.log line ({said.decode(errors='replace').strip()!r})")

    # 5. Hand-edited files are left alone; "manual" turns it all off.
    with open(os.path.join(cfg, "fuzzel", "fuzzel.ini"), "w", encoding="utf-8") as f:
        f.write("[colors]\nbackground=000000ff\n")
    run(home, img("light.png"))
    check(pt.read(os.path.join(cfg, "fuzzel", "fuzzel.ini")) == "[colors]\nbackground=000000ff\n", "edited fuzzel colors kept")
    with open(os.path.join(cfg, "perihelionbar", "config.json"), "w", encoding="utf-8") as f:
        json.dump({"appearance": {"auto_theme": "manual"}}, f)
    snap = pt.read(os.path.join(cfg, "perihelionbar", "matugen.json"))
    r = run(home, img("green-purple.png"), "--force")
    check(pt.read(os.path.join(cfg, "perihelionbar", "matugen.json")) == snap and "off" in r.stdout, "auto_theme manual: nothing written")

    # 6. fastfetch: Veyl OS's terminal-color layout (OS 31, WM 32, PC and
    # after 33), kept as is or restored from older 24-bit files.
    os.remove(os.path.join(cfg, "perihelionbar", "config.json"))
    os.makedirs(os.path.join(share, "fastfetch"))
    veyl = """{
    "logo": {
        "padding": { "top": 3 }
    },
    "display": {
          "separator": " ➜  "
    },
    "modules": [
        "break",
        "break",
        "break",
         {
            "type": "os",
            "key": "OS   ",
            "keyColor": "31",  // = color1
        },
        "break",
        {
            "type": "wm",
            "key": "WM   ",
            "keyColor": "32",
        },
        "break",
        {
            "type": "host",
            "format": "{5} {1} Type {2}",
            "key": "PC   ",
            "keyColor": "33",
        },
        "break",
        {
            "type": "command",
            "format": "OS Age: {result}",
            "keyColor": "33",
        }
    ]
}
"""
    old = veyl.replace('"keyColor": "31"', '"keyColor": "1;38;2;237;135;150"').replace(
        '"keyColor": "32"', '"keyColor": "1;38;2;238;212;159"').replace(
        '"keyColor": "33"', '"keyColor": "1;38;2;238;212;159"').replace(
        '"padding": { "top": 3 }', '"padding": { "top": 3 },\n        "color": { "1": "38;2;95;117;166", "2": "38;2;138;173;244" }').replace(
        '"separator": " ➜  "', '"separator": " ➜  ",\n          "color": { "title": "1;38;2;138;173;244", "output": "38;2;194;206;245", "separator": "38;2;128;135;162" }')
    old = pt.FASTFETCH_NOTE + "\n" + old
    with open(os.path.join(share, "fastfetch", "config.jsonc"), "w", encoding="utf-8") as f:
        f.write(veyl)
    os.makedirs(os.path.join(cfg, "fastfetch"), exist_ok=True)
    ff_path = os.path.join(cfg, "fastfetch", "config.jsonc")
    with open(ff_path, "w", encoding="utf-8") as f:
        f.write(old)
    run(home, img("green-purple.png"), "--force")
    check(pt.read(ff_path) == veyl, "fastfetch: an older 24-bit file goes back to Veyl's terminal-color layout")
    run(home, img("dark-red.png"), "--force")
    check(pt.read(ff_path) == veyl, "fastfetch: Veyl's layout is left as is")
    with open(ff_path, "w", encoding="utf-8") as f:
        f.write(veyl.replace('"keyColor": "31"', '"keyColor": "35"'))
    run(home, img("light.png"), "--force")
    check('"keyColor": "35"' in pt.read(ff_path), "fastfetch: a hand-edited file is kept")

    # Perihelion Linux's default fixes the Fedora logo's colors (ring pastel
    # blue #8aadf4, F white). The theme keeps them: they are the distro's
    # mark, not a wallpaper accent (a mauve accent made the ring pink).
    logo = '"color": { "1": "%s", "2": "%s" }' % pt.FASTFETCH_LOGO_COLORS
    check(pt.FASTFETCH_LOGO_COLORS == ("38;2;138;173;244", "38;2;255;255;255"),
          "fastfetch: the logo colors are the pastel blue #8aadf4 and white")
    pdef = veyl.replace('"padding": { "top": 3 }', '"padding": { "top": 3 },\n        ' + logo)
    with open(os.path.join(share, "fastfetch", "config.jsonc"), "w", encoding="utf-8") as f:
        f.write(pdef)
    with open(ff_path, "w", encoding="utf-8") as f:
        f.write(pdef)
    run(home, img("green-purple.png"), "--force")
    check(pt.read(ff_path) == pdef, "fastfetch: Perihelion's shipped default (blue ring, white F) is left as is")
    run(home, img("dark-red.png"), "--force")
    check(pt.read(ff_path) == pdef, "fastfetch: ... on any wallpaper")
    old2 = pt.FASTFETCH_NOTE + "\n" + pdef.replace('"keyColor": "31"', '"keyColor": "1;38;2;237;135;150"').replace(
        '"keyColor": "32"', '"keyColor": "1;38;2;238;212;159"').replace('"keyColor": "33"', '"keyColor": "1;38;2;238;212;159"')
    with open(ff_path, "w", encoding="utf-8") as f:
        f.write(old2)
    run(home, img("green-purple.png"), "--force")
    check(pt.read(ff_path) == pdef, "fastfetch: an older 24-bit file goes back to the terminal-color layout and keeps the logo colors")
    with open(ff_path, "w", encoding="utf-8") as f:
        f.write(pt.FASTFETCH_NOTE + "\n" + pdef.replace(logo, '"color": { "1": "38;2;95;117;166", "2": "38;2;237;135;150" }'))
    run(home, img("green-purple.png"), "--force")
    check(pt.read(ff_path) == veyl, "fastfetch: logo colors the script wrote on an older wallpaper run are dropped")
    with open(os.path.join(share, "fastfetch", "config.jsonc"), "w", encoding="utf-8") as f:
        f.write(veyl)
    run(home, img("light.png"), "--force")  # the kitty checks below read the light wallpaper's run

    # kitty carries the colors: the matugen template's slots
    kc = pt.read(os.path.join(cfg, "kitty", "perihelion-colors.conf"))
    slots = dict(line.split(None, 1) for line in kc.splitlines() if line and not line.startswith("#"))
    check(all(f"color{i}" in slots for i in range(16)), "kitty: all 16 colors")
    check(len({slots["color1"].strip(), slots["color2"].strip(), slots["color3"].strip()}) == 3,
          f"kitty: OS/WM/PC colors differ ({slots['color1'].strip()}, {slots['color2'].strip()}, {slots['color3'].strip()})")
    check(pt.hsl_lighten("#808080", -20.0) == "#4d4d4d", "matugen's lighten: HSL lightness minus 20 points")
    # the last run was the light wallpaper: the terminal stays dark and readable
    lum = lambda h: pt.lch(pt.hex_rgb(h.strip().lstrip("#")))[0]  # noqa: E731
    check(lum(slots["background"]) < 0.35, f"kitty, light wallpaper: dark background ({slots['background'].strip()})")
    check(all(lum(slots[k]) > 0.6 for k in ("foreground", "color1", "color2", "color3")),
          "kitty, light wallpaper: text and fastfetch sections readable on it")
    check(float(slots["background_opacity"]) >= 0.9, "kitty, light wallpaper: less see-through")
    run(home, img("dark-red.png"), "--force")
    kc = pt.read(os.path.join(cfg, "kitty", "perihelion-colors.conf"))
    slots = dict(line.split(None, 1) for line in kc.splitlines() if line and not line.startswith("#"))
    check(lum(slots["color1"]) > 0.55, f"kitty: the OS color is bright enough to read ({slots['color1'].strip()})")
    check(float(slots["background_opacity"]) <= 0.82, "kitty, dark wallpaper: Perihelion's usual glass")
    check(lum(pt.ok_band("#401010", 0.66, 0.78)) >= 0.65, "ok_band lifts a too-dark red")
    check(lum(pt.ok_band("#20207a", 0.66, 0.78)) >= 0.65, "ok_band lifts a too-dark blue the same")

    # 6b. terminal cava, btop, cmatrix
    cava_default = "[color]\ngradient = 1\ngradient_count = 3\ngradient_color_1 = '#8aadf4'\ngradient_color_2 = '#f5bde6'\ngradient_color_3 = '#eed49f'\n"
    for d in (os.path.join(share, "cava"), os.path.join(cfg, "cava")):
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "config"), "w", encoding="utf-8") as f:
            f.write(cava_default)
    run(home, img("green-purple.png"), "--flavor", "mocha", "--force")
    with open(os.path.join(cfg, "perihelionbar", "matugen.json"), encoding="utf-8") as f:
        mj = json.load(f)
    cv = pt.read(os.path.join(cfg, "cava", "config"))
    check(f"gradient_color_1 = '{mj['bezel_color']}'" in cv and f"gradient_color_3 = '{mj['matrix_color']}'" in cv,
          "cava: terminal gradient = the bar wave's accents")
    check(cv.count("perihelion-theme") == 1 and cv.startswith("[color]"), "cava: one note line, rest kept")
    bt = pt.read(os.path.join(cfg, "btop", "themes", "perihelion.theme"))
    check(bt and f'theme[main_bg]="{mj["bg_color"]}"' in bt and f'theme[hi_fg]="{mj["bezel_color"]}"' in bt,
          "btop: theme follows the palette")
    check(len(re.findall(r'^theme\[\w+\]="#[0-9a-f]{6}"$', bt, re.M)) == len(pt.BTOP_KEYS), "btop: every theme key well-formed")
    cm = pt.read(os.path.join(cfg, "perihelion", "cmatrix-color")).strip()
    check(cm in ("red", "yellow", "green", "cyan", "blue", "magenta", "white"), f"cmatrix: named color ({cm})")
    check(pt.cmatrix_color(pt.build_theme("macchiato", ["blue", "pink", "yellow"])) == "blue", "cmatrix: blue accent -> blue")
    check(pt.cmatrix_color(pt.build_theme("macchiato", ["green", "pink", "yellow"])) == "green", "cmatrix: green accent -> green")

    mk = pt.mako_config(pt.build_theme("macchiato", ["blue", "pink", "yellow"]))
    check("border-color=#8aadf4" in mk and "background-color=#24273aee" in mk and "[urgency=high]" in mk,
          "mako: notification colors from the palette")
    check(mk.rstrip().endswith("[mode=do-not-disturb]\ninvisible=1"),
          "mako: do-not-disturb mode hides pop-ups, last section")

    # 6c. Wallpaper tint: backgrounds take the wallpaper's hue
    for name, rgb, lo, hi in (("purple", (150, 60, 210), 280, 330), ("green", (40, 190, 80), 120, 170)):
        png(img(name + ".png"), lambda x, y, rgb=rgb: rgb if (x + y) % 3 else (30, 30, 36))
        d = dry(home, img(name + ".png"), "--flavor", "macchiato", "--tint", "on")
        L, C, H = pt.lch(pt.hex_rgb(d["matugen"]["bg_color"].lstrip("#")))
        check(lo <= H <= hi and C > 0.02, f"tint: {name} wallpaper -> {name} bar background (hue {H:.0f})")
        base_L = pt.lch(pt.hex_rgb("24273a"))[0]
        check(abs(L - base_L) < 0.01, f"tint: {name} keeps Macchiato's lightness")
    d = dry(home, img("purple.png"), "--flavor", "macchiato", "--tint", "off")
    check(d["matugen"]["bg_color"] == "#24273a", "tint off: Macchiato's own base")
    d = dry(home, img("grey.png"), "--flavor", "macchiato", "--tint", "on")
    check(d["matugen"]["bg_color"] == "#24273a", "grey wallpaper: nothing to tint with")

    # 6d. Other palettes
    for pal in pt.PALETTE_CHOICES:
        d = dry(home, img("green-purple.png"), "--palette", pal)
        ok = len(set(d["accents"])) == 3 and all(
            re.fullmatch(r"#[0-9a-f]{6}", v) for k, v in d["matugen"].items() if k.endswith("_color"))
        check(ok, f"palette {pal}: {d['palette']}, accents {d['accents']}")
    check(dry(home, img("light.png"), "--palette", "gruvbox-auto")["palette"] == "gruvbox-light",
          "gruvbox-auto: light wallpaper -> Gruvbox Light")
    check(dry(home, img("dark-red.png"), "--palette", "rose-pine-auto")["palette"] == "rose-pine",
          "rose-pine-auto: dark wallpaper -> Rosé Pine")

    # 7. Material You through matugen (a stand-in when matugen isn't installed).
    fake_bin = os.path.join(tmp, "bin")
    os.makedirs(fake_bin)
    real = shutil.which("matugen")
    if not real:
        with open(os.path.join(fake_bin, "matugen"), "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\ncat <<'J'\n" + json.dumps({"colors": {
                r: {"dark": {"color": h}, "default": {"color": h}, "light": {"color": "#ffffff"}}
                for r, h in (("primary", "#d0bcff"), ("secondary", "#ccc2dc"), ("tertiary", "#efb8c8"),
                             ("surface", "#141218"), ("on_surface", "#e6e0e9"), ("error", "#f2b8b5"),
                             ("surface_container", "#211f26"), ("outline", "#938f99"))}}) + "\nJ\n")
        os.chmod(os.path.join(fake_bin, "matugen"), 0o755)
    os.environ["PATH"] = fake_bin + os.pathsep + os.environ["PATH"]
    d = dry(home, img("green-purple.png"), "--style", "material", "--scheme", "scheme-vibrant")
    check(d["flavor"] == "material" and d["accents"] == ["primary", "secondary", "tertiary"],
          "material: colors come from matugen" + (" (real matugen)" if real else " (stand-in)"))
    check(d["matugen"]["bezel_color"] != d["matugen"]["matrix_color"], "material: three-color wave")
    check(d["matugen"].get("card_bg_opacity") == pt.MATERIAL_CARD_OPACITY, "material: widget cards opaque like the bar")
    check("card_bg_opacity" not in dry(home, img("dark-red.png"), "--style", "catppuccin")["matugen"],
          "palette, dark wallpaper: shell.json's card opacity")
    check(dry(home, img("light.png"), "--style", "catppuccin")["matugen"].get("card_bg_opacity", 0) > 40,
          "palette, light wallpaper: cards opaque enough to read")
    r = run(home, img("green-purple.png"), "--style", "material", "--force")
    check(r.returncode == 0 and "Material You" in r.stdout, "material: full run")
    os.environ["PATH"] = os.pathsep.join(p for p in os.environ["PATH"].split(os.pathsep) if p != fake_bin)
    if not real:
        r = run(home, img("green-purple.png"), "--style", "material", "--force")
        check(r.returncode == 0 and "Catppuccin" in r.stdout and "instead" in r.stderr,
              "material without matugen: falls back to Catppuccin")

    # 8. Window glass (Mango): frosted GTK CSS, our gtk.css stub only, off/on.
    gh = os.path.join(tmp, "glasshome")
    os.makedirs(os.path.join(gh, ".config", "mango"))
    os.environ["PERIHELION_GLASS_FORCE"] = "1"
    r = run(gh, img("dark-red.png"), "--force")
    g4 = os.path.join(gh, ".config", "gtk-4.0")
    css4 = open(os.path.join(g4, "perihelion-glass.css")).read() if os.path.isfile(os.path.join(g4, "perihelion-glass.css")) else ""
    check(r.returncode == 0 and "--window-bg-color: rgba(" in css4, "glass: GTK 4 window frost written")
    a = float(re.search(r"--window-bg-color: rgba\([^)]*, ([0-9.]+)\)", css4).group(1)) if css4 else 0
    p = float(re.search(r"--popover-bg-color: rgba\([^)]*, ([0-9.]+)\)", css4).group(1)) if css4 else 0
    check(0.7 <= a <= 0.9 and p >= 0.95, f"glass: see-through windows ({a}), nearly solid popovers ({p})")
    check("border-radius: 0px" in css4, "glass: no appearance.conf, Perihelion's default radius (0)")
    os.makedirs(os.path.join(gh, ".config", "mango", "cfg"))
    with open(os.path.join(gh, ".config", "mango", "cfg", "appearance.conf"), "w") as f:
        f.write("# border_radius=3\nborder_radius=12\nborder_px=4\nborder_radius = 8\n")
    run(gh, img("dark-red.png"), "--force")
    css4 = open(os.path.join(g4, "perihelion-glass.css")).read()
    check("border-radius: 8px" in css4, "glass: corners follow Mango's border_radius (last line wins)")
    check(pt.GLASS_IMPORT in open(os.path.join(g4, "gtk.css")).read(), "glass: gtk.css imports it")
    css3 = open(os.path.join(gh, ".config", "gtk-3.0", "perihelion-glass.css")).read()
    check("window.background" in css3 and "menu" in css3, "glass: GTK 3 rules written")
    own = os.path.join(gh, ".config", "gtk-3.0", "gtk.css")
    with open(own, "w") as f:
        f.write("/* mine */\n")
    r = run(gh, img("light.png"), "--force")
    check(open(own).read() == "/* mine */\n", "glass: a gtk.css of your own is left alone")
    check("GTK 3: " in r.stderr and "GTK 4: " not in r.stderr,
          "glass: ...and the run says GTK 3 apps keep its colors")
    r = run(gh, img("light.png"), "--force", "--glass", "off")
    check("--window-bg-color" not in open(os.path.join(g4, "perihelion-glass.css")).read(), "glass: off empties it")
    with open(os.path.join(gh, ".config", "perihelionbar", "config.json"), "w") as f:
        json.dump({"appearance": {"auto_theme": "manual"}}, f)
    run(gh, "--glass", "on")
    check("--window-bg-color" in open(os.path.join(g4, "perihelion-glass.css")).read(),
          "glass: back on without a recolor (Match the wallpaper off)")
    del os.environ["PERIHELION_GLASS_FORCE"]
    nm = os.path.join(tmp, "nomango")
    os.makedirs(nm)
    run(nm, img("dark-red.png"), "--force")
    check(not os.path.exists(os.path.join(nm, ".config", "gtk-4.0", "perihelion-glass.css")),
          "glass: not written without Mango (Niri, other desktops)")

    # 9. Theme mode Dark: the GTK glass (Perihelion Settings) stays dark even
    #    when the palette is light (Auto on a light wallpaper, or picked).
    dh = os.path.join(tmp, "darkhome")
    os.makedirs(os.path.join(dh, ".config", "mango"))
    os.environ["PERIHELION_GLASS_FORCE"] = "1"
    run(dh, img("light.png"), "--force", "--mode", "dark")
    css = open(os.path.join(dh, ".config", "gtk-4.0", "perihelion-glass.css")).read()
    check("scheme=dark" in css, "dark mode: Auto palette (Latte on a light wallpaper) gives dark glass")
    run(dh, img("light.png"), "--force", "--mode", "dark", "--palette", "catppuccin-latte")
    css = open(os.path.join(dh, ".config", "gtk-4.0", "perihelion-glass.css")).read()
    check("scheme=dark" in css, "dark mode: a light palette still gives dark GTK glass")
    run(dh, img("light.png"), "--force", "--mode", "auto", "--palette", "catppuccin-latte")
    css = open(os.path.join(dh, ".config", "gtk-4.0", "perihelion-glass.css")).read()
    check("scheme=light" in css, "auto mode: a light palette keeps light glass")
    del os.environ["PERIHELION_GLASS_FORCE"]
finally:
    shutil.rmtree(tmp)

# Palette files: the imported themes (theme/palettes) and your own.
PAL = os.path.join(ROOT, "theme", "palettes")
with open(os.path.join(PAL, "SOURCE.json")) as f:
    source = json.load(f)
files = []
for root_dir, _d, names in os.walk(PAL):
    files += [os.path.join(root_dir, n) for n in names if n.endswith(".json") and n != "SOURCE.json"]
# 268 upstream, minus the 10 Monokai ones (no open licence).
check(len(files) == source["count"] == 258, f"palettes: {len(files)} files, SOURCE.json says {source['count']}")
check(not any("monokai" in os.path.basename(p) or "/monokai/" in p for p in files)
      and len(source.get("excluded", {}).get("ids", [])) == 10, "palettes: Monokai left out")
bad, flagged = [], set()
for p in files:
    with open(p) as f:
        d = json.load(f)
    pid = os.path.relpath(p, PAL)[:-5].replace(os.sep, "/")
    ok = (d.get("id") == pid and set(d["colors"]) == set(pt.PALETTE_ROLES)
          and all(re.fullmatch(r"#[0-9a-f]{6}", v) for v in d["colors"].values())
          and isinstance(d.get("light"), bool) and d.get("low_contrast", False) == (d["contrast"] < 4.5))
    if not ok:
        bad.append(pid)
    if d.get("low_contrast"):
        flagged.add(pid)
check(not bad, f"palettes: id = path, 16 #rrggbb roles, flags match the contrast ({bad[:3]})")
check(flagged == {x["id"] for x in source["low_contrast"]}, "palettes: SOURCE.json lists the low-contrast ones")
with open(os.path.join(PAL, "catppuccin", "mocha.json")) as f:
    mocha = json.load(f)["colors"]
check(mocha["background"] == "#1e1e2e" and mocha["error"] == "#eb535d",
      "palettes: Catppuccin Mocha keeps the upstream values")

tmp = tempfile.mkdtemp()
try:
    listed = run(tmp, "--list-palettes").stdout.splitlines()
    every = run(tmp, "--list-palettes", "--all").stdout.splitlines()
    check(len(listed) == 258 - len(flagged) and len(every) == 258,
          f"--list-palettes: {len(listed)} (low contrast left out), --all: {len(every)}")
    check(all(len(line.split("\t")) == 4 for line in every), "--list-palettes: id, label, light, yours")
    check(any(line.startswith("google/tokyo-night\t") for line in listed)
          and any(line.startswith("catppuccin/mocha-sky\t") for line in listed), "--list-palettes: stable ids")
    d = dry(tmp, "--color", "#3366cc", "--palette", "google/tokyo-night", "--tint", "off")
    with open(os.path.join(PAL, "google", "tokyo-night.json")) as f:
        tn = json.load(f)["colors"]
    check(d["palette"] == "google/tokyo-night" and d["matugen"]["bg_color"] == tn["background"]
          and d["matugen"]["text_color"] == tn["foreground"], "imported palette: its background and text")
    check(set(d["accents"]) == {"accent", "accent2", "accent3"}, f"imported palette: three accents ({d['accents']})")
    mine = os.path.join(tmp, ".local", "share", "perihelion", "palettes")
    os.makedirs(os.path.join(mine, "catppuccin"))
    with open(os.path.join(mine, "sunset.json"), "w") as f:
        json.dump({"name": "Sunset", "colors": {"background": "#1b1020", "foreground": "#f5e6ff",
                                                 "accent": "#ff7a59"}}, f)
    with open(os.path.join(mine, "catppuccin", "mocha.json"), "w") as f:
        json.dump({"name": "My Mocha", "colors": {"background": "#000000", "foreground": "#ffffff",
                                                   "accent": "#00ff00"}}, f)
    with open(os.path.join(mine, "broken.json"), "w") as f:
        f.write('{"colors": {"background": "nope"}}')
    listed = run(tmp, "--list-palettes").stdout.splitlines()
    check(listed[0].startswith("catppuccin/mocha\tCatppuccin · My Mocha (yours)") and "custom/sunset\tCustom · Sunset (yours)\t0\t1" in listed,
          "your palettes: listed first, yours win over the shipped id")
    check(not any(line.startswith("custom/broken") for line in listed), "your palettes: a broken file isn't offered")
    d = dry(tmp, "--color", "#3366cc", "--palette", "custom/sunset", "--tint", "off")
    check(d["matugen"]["bg_color"] == "#1b1020" and d["matugen"]["border_color"] == "#ff7a59",
          "your palette: background and accent used, the rest derived")
    os.makedirs(os.path.join(tmp, ".config", "perihelionbar"), exist_ok=True)
    with open(os.path.join(tmp, ".config", "perihelionbar", "theme"), "w") as f:
        f.write("style=catppuccin\npalette=custom/sunset\ntint=off\n")
    r = run(tmp, "--color", "#3366cc")
    mj = json.load(open(os.path.join(tmp, ".config", "perihelionbar", "matugen.json")))
    check(r.returncode == 0 and mj["bg_color"] == "#1b1020", "theme file palette=custom/sunset: full run")
    with open(os.path.join(mine, "sunset.json"), "w") as f:
        json.dump({"colors": {"background": "#102030", "foreground": "#ffffff", "accent": "#ff7a59"}}, f)
    os.utime(os.path.join(mine, "sunset.json"), (1, 2_000_000_000))
    run(tmp, "--color", "#3366cc")
    mj = json.load(open(os.path.join(tmp, ".config", "perihelionbar", "matugen.json")))
    check(mj["bg_color"] == "#102030", "your palette edited: recolored at the next run")
    with open(os.path.join(tmp, ".config", "perihelionbar", "theme"), "w") as f:
        f.write("palette=custom/broken\ntint=off\n")
    r = run(tmp, "--color", "#1e1e2e", "--force")
    check(r.returncode == 0 and "colors.background" in r.stderr, "broken palette: says why, falls back to Catppuccin")
    tlog = os.path.join(tmp, ".local", "state", "perihelionbar", "theme.log")
    tl = open(tlog).read() if os.path.isfile(tlog) else ""
    check("palette custom/broken" in tl and "colors.background" in tl,
          "theme.log: the broken palette's reason is kept for runs with no terminal")
    last = tl.rstrip().splitlines()[-1].split(" ", 2)[2]
    check(re.fullmatch(r"applied style=catppuccin wallpaper=#1e1e2e theme=\S+ accents=\S+ outputs=\S+ told=\S+", last)
          is not None, f"theme.log: every run ends with one 'applied' line ({last})")
    # Output sent into the log itself (the picker, Settings): no line twice.
    with open(tlog, "a") as lf:
        env = dict(os.environ, HOME=tmp, XDG_CONFIG_HOME=os.path.join(tmp, ".config"),
                   XDG_CACHE_HOME=os.path.join(tmp, ".cache"),
                   XDG_STATE_HOME=os.path.join(tmp, ".local", "state"),
                   PERIHELION_THEME_SANDBOX=os.path.join(tmp, "sandbox.log"),
                   PERIHELION_THEME_SHARE=os.path.join(tmp, "share"))
        subprocess.run([sys.executable, "-I", SCRIPT, "--color", "#1e1e2f", "--force"], env=env,
                       stdout=lf, stderr=lf, check=False)
    tl2 = open(tlog).read()[len(tl):]
    check(tl2.count("palette custom/broken") == 1 and tl2.count("applied style=") == 1
          and "perihelion-theme: " not in tl2, "theme.log: output sent into the log is not written twice")
    with open(tlog, "a") as lf:
        lf.write("x" * (101 * 1024) + "\n")
    run(tmp, "--color", "#1e1e30", "--force")
    check(os.path.getsize(tlog) < 4096 and os.path.getsize(tlog + ".1") > 100 * 1024
          and "applied style=" in open(tlog).read(), "theme.log: past 100 KB it moves to theme.log.1")
    sb = open(os.path.join(tmp, "sandbox.log")).read()
    check("signal SIGUSR1 perihelion-bar" in sb and "signal SIGUSR1 perihelion-shell" in sb,
          "reload: the bar and the shell are told (SIGUSR1)")
finally:
    shutil.rmtree(tmp)

# btop: every key btop 1.4 reads, a reload signal, and btop.conf left alone.
tmp = tempfile.mkdtemp()
try:
    bt = os.path.join(tmp, ".config", "btop")
    os.makedirs(os.path.join(bt, "themes"))
    conf = os.path.join(bt, "btop.conf")
    with open(conf, "w") as f:
        f.write('color_theme = "eh-matugen"\ntheme_background = false\n')
    r = run(tmp, "--color", "#3366cc", "--force")
    th = open(os.path.join(bt, "themes", "perihelion.theme")).read()
    keys = re.findall(r'^theme\[([a-z_]+)\]="#[0-9a-f]{6}"$', th, re.M)
    check(sorted(keys) == sorted(pt.BTOP_KEYS) and len(keys) == len(set(keys)) == 48,
          f"btop: all {len(pt.BTOP_KEYS)} keys, each a #rrggbb ({len(keys)} written)")
    check("signal SIGUSR2 btop" in open(os.path.join(tmp, "sandbox.log")).read(),
          "btop: a running btop is told to reread its theme (SIGUSR2)")
    check(open(conf).read() == 'color_theme = "eh-matugen"\ntheme_background = false\n',
          "btop: btop.conf naming another theme is left alone")
    check('color_theme "eh-matugen"' in r.stderr, "btop: ...and the run says why btop keeps its colors")
    with open(conf, "w") as f:
        f.write('color_theme = "perihelion"\n')
    r = run(tmp, "--color", "#cc3366", "--force")
    check("btop" not in r.stderr, "btop: no note while btop.conf picks perihelion")
    check(pt.btop_theme_in_use(conf) is None and pt.btop_theme_in_use(os.path.join(tmp, "none")) is None,
          "btop: no btop.conf, or perihelion, counts as in use")
finally:
    shutil.rmtree(tmp)

# Tint on a nearly grey wallpaper (a little blue-grey, like a space
# picture): the palette keeps its own colorful neutrals instead of going grey.
tmp = tempfile.mkdtemp()
try:
    wp = os.path.join(tmp, "grey-blue.png")
    png(wp, lambda x, y: (0x5a, 0x6a, 0x9a) if (x + y) % 10 == 0 else (0x3a, 0x3a, 0x3c))
    d = dry(tmp, wp, "--palette", "catppuccin-macchiato", "--tint", "on")
    mac = pt.PALETTES["macchiato"]
    cb = pt.lch(pt.hex_rgb(d["matugen"]["bg_color"].lstrip("#")))[1]
    ct = pt.lch(pt.hex_rgb(d["matugen"]["text_color"].lstrip("#")))[1]
    cb0, ct0 = pt.lch(pt.hex_rgb(mac["base"]))[1], pt.lch(pt.hex_rgb(mac["text"]))[1]
    check(d["tint"] and d["tint"][1] < 0.5, f"faint tint: a weakly colored wallpaper ({d['tint']})")
    check(cb >= 0.8 * cb0 and ct >= 0.6 * ct0,
          f"faint tint: Macchiato keeps its chroma (base {cb:.3f} of {cb0:.3f}, text {ct:.3f} of {ct0:.3f})")
finally:
    shutil.rmtree(tmp)

# fastfetch's colors (kitty 1-3 the sections, 6 the Arch/CachyOS logo):
# a palette's exact accents, lifted only when too dark for the terminal.
tmp = tempfile.mkdtemp()
try:
    for pal in ("catppuccin-macchiato", "catppuccin-mocha", "gruvbox-dark", "catppuccin-latte"):
        d = dry(tmp, "--color", "#3a6ad0", "--palette", pal, "--tint", "off")
        m, term = d["matugen"], d["terminal"]
        acc = [m["border_color"], m["cava_color"], m["matrix_color"]]
        got = [term["color1"], term["color2"], term["color3"], term["color6"]]
        if pal == "catppuccin-latte":
            Ls = [pt.lch(pt.hex_rgb(h.lstrip("#")))[0] for h in got]
            hues_kept = all(pt.hue_gap(pt.lch(pt.hex_rgb(a.lstrip("#")))[2], pt.lch(pt.hex_rgb(g.lstrip("#")))[2]) < 3
                            for a, g in zip(acc + [acc[2]], got))
            check(min(Ls) >= 0.615 and hues_kept, f"terminal, Latte: its accents' hues, lifted to read ({got})")
        else:
            check(got == acc + [acc[2]], f"terminal, {pal}: OS/WM/PC and the logo are the accents exactly ({got})")
    fb = os.path.join(tmp, "fakebin")
    os.makedirs(fb)
    with open(os.path.join(fb, "matugen"), "w") as f:
        f.write("#!/bin/sh\ncat <<'J'\n" + json.dumps({"colors": {
            r: {"dark": {"color": h}} for r, h in (("primary", "#bfc6e1"), ("secondary", "#c5c6d2"),
                                                     ("tertiary", "#ddbdd4"), ("surface", "#131315"),
                                                     ("on_surface", "#e4e2e4"),
                                                     ("on_tertiary_fixed_variant", "#573f52"))}}) + "\nJ\n")
    os.chmod(os.path.join(fb, "matugen"), 0o755)
    saved_path = os.environ["PATH"]
    os.environ["PATH"] = fb + os.pathsep + saved_path
    term = dry(tmp, "--color", "#3a6ad0", "--style", "material")["terminal"]
    os.environ["PATH"] = saved_path
    L6, _, H6 = pt.lch(pt.hex_rgb(term["color6"].lstrip("#")))
    check(L6 >= 0.615 and pt.hue_gap(H6, pt.lch(pt.hex_rgb("573f52"))[2]) < 5,
          f"terminal, Material You: the logo keeps the tertiary hue, readable ({term['color6']}, was #573f52)")
finally:
    shutil.rmtree(tmp)

# Switching styles: Material You -> palette -> Material You. A palette run
# never calls matugen, every target (the terminal and fastfetch's colors
# included) changes, and coming back gives byte-for-byte the same files.
tmp = tempfile.mkdtemp()
try:
    fb = os.path.join(tmp, "fakebin")
    os.makedirs(fb)
    calls = os.path.join(tmp, "matugen-calls")
    roles = {"primary": "#d0bcff", "secondary": "#ccc2dc", "tertiary": "#efb8c8", "surface": "#141218",
             "on_surface": "#e6e0e9", "error": "#f2b8b5", "surface_container": "#211f26",
             "surface_container_lowest": "#0f0d13", "outline": "#938f99",
             "on_tertiary_fixed_variant": "#633b48", "on_primary_fixed_variant": "#4f378b",
             "on_secondary_fixed_variant": "#4a4458"}
    with open(os.path.join(fb, "matugen"), "w", encoding="utf-8") as f:
        f.write(f'#!/bin/sh\necho "$*" >> "{calls}"\ncat <<\'J\'\n' + json.dumps({"colors": {
            r: {"dark": {"color": h}, "default": {"color": h}, "light": {"color": "#ffffff"}}
            for r, h in roles.items()}}) + "\nJ\n")
    os.chmod(os.path.join(fb, "matugen"), 0o755)
    saved_path = os.environ["PATH"]
    os.environ["PATH"] = fb + os.pathsep + saved_path
    home = os.path.join(tmp, "home")
    for d in ("kitty", "btop/themes", "perihelionbar", "fastfetch"):
        os.makedirs(os.path.join(home, ".config", d))
    shutil.copy(os.path.join(ROOT, "desktop", "config", "fastfetch", "config.jsonc"),
                os.path.join(home, ".config", "fastfetch", "config.jsonc"))
    targets = ("perihelionbar/matugen.json", "kitty/perihelion-colors.conf",
               "btop/themes/perihelion.theme", "fastfetch/config.jsonc")

    def style(name):
        with open(os.path.join(home, ".config", "perihelionbar", "theme"), "w") as f:
            f.write(f"style={name}\npalette=catppuccin-auto\ntint=on\naccent=wallpaper\n"
                    "scheme=scheme-content\nmode=dark\nglass=on\n")
        open(calls, "w").close()
        r = run(home, "--color", "#3a4a8c", "--force")
        if r.returncode:
            print(r.stderr)
        return {t: pt.read(os.path.join(home, ".config", t)) for t in targets}, pt.read(calls)

    m1, m1_calls = style("material")
    p1, p1_calls = style("catppuccin")
    m2, _ = style("material")
    p2, _ = style("catppuccin")
    check(m1_calls.count("color hex") >= 1, "switch: Material You runs matugen")
    check(p1_calls == "", f"switch: a palette run never calls matugen ({p1_calls.strip()!r})")
    check("Material You" in m1["kitty/perihelion-colors.conf"] and roles["primary"] in m1["kitty/perihelion-colors.conf"],
          "switch: Material You's terminal is matugen's")
    pk = p1["kitty/perihelion-colors.conf"]
    check("Catppuccin" in pk and not any(h in pk for h in roles.values()),
          "switch: the palette's terminal has no Material color left")
    mj = json.loads(p1["perihelionbar/matugen.json"])
    check("card_bg_opacity" not in mj and mj["border_color"] != roles["primary"],
          "switch: the bar's colors and card opacity go back to the palette's")
    check(all(m1[t] != p1[t] for t in targets if t != "fastfetch/config.jsonc"),
          "switch: bar, terminal and btop all change with the style")
    check(m1 == m2 and p1 == p2, "switch: Material -> palette -> Material leaves byte-identical files")
    with open(os.path.join(home, ".config", "kitty", "kitty.conf"), "w") as f:
        f.write("font_size 12\n")
    r = run(home, "--color", "#8c3a4a", "--force")
    check("kitty.conf does not include perihelion-colors.conf" in r.stderr,
          "kitty: a kitty.conf without the include is reported")
    with open(os.path.join(home, ".config", "kitty", "kitty.conf"), "w") as f:
        f.write("font_size 12\nglobinclude perihelion-colors.conf\n")
    r = run(home, "--color", "#4a8c3a", "--force")
    check("kitty" not in r.stderr and "signal SIGUSR1 kitty" in open(os.path.join(home, "sandbox.log")).read(),
          "kitty: with the include, no note, and open terminals are told (SIGUSR1)")
    os.environ["PATH"] = saved_path
finally:
    shutil.rmtree(tmp)

print(f"\n{failures} failure(s)")
sys.exit(1 if failures else 0)

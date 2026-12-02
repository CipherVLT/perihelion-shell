# Theming: colors matched to the wallpaper

`perihelion-theme` (repo root) has two styles:

- **Catppuccin** (default): a Catppuccin flavor from how light the wallpaper
  is and three Catppuccin accents from its strongest colors. Every color is
  a real Catppuccin color; the wallpaper only chooses which.
- **Material You**: matugen (perihelionbar's own engine) makes Material Design 3
  colors from the wallpaper, with its scheme types (tonal spot, vibrant, ...).

Either way they go to the bar, the cava wave, the desktop widgets, the app
drawer (nwg-drawer), fuzzel (launcher and power menu), Strata, Mango's
borders, fastfetch (the distro logo, labels and values), the terminal cava,
btop, cmatrix and notifications (mako).

| Key in `~/.config/perihelionbar/matugen.json` | Catppuccin color |
|---|---|
| bg_color | base |
| text_color | text |
| border_color, workspace_active_color, bezel_color | accent 1 |
| cava_color | accent 2 |
| matrix_color | accent 3 (the wave runs accent 1 → 2 → 3) |
| hover_color, module_bg_color | surface0 |
| popup_bg_color | mantle |
| popup_hover_color | surface1 |
| popup_separator_color | surface2 |
| workspace_inactive_color | overlay0 |
| popup_disabled_color | overlay1 |
| holiday_color | red |

Settings live in `~/.config/perihelionbar/theme`, written by Perihelion Settings:

```
style=catppuccin           # catppuccin (a palette), or material
flavor=auto                # Catppuccin: auto, latte, frappe, macchiato, mocha
accent=wallpaper           # Catppuccin: wallpaper, or flavor (blue, pink, yellow)
scheme=scheme-content      # Material You: matugen's --type
```

In Material You, accent 1 / 2 / 3 are primary / secondary / tertiary.

- `presets/` are the four flavors as fixed perihelionbar palettes, from Mirrez's
  Catppuccin matugen package. The test checks the script's palette
  against them. `COLOR_MAP.md` is that package's role table.
- `test-perihelion-theme.py` runs in CI: picking, writing, and leaving
  hand-edited files alone.

Palette: https://catppuccin.com/palette (MIT).

## Shipped colour themes, and your own palettes

`palettes/` holds an imported catalog of colour themes (credited in
`palettes/NOTICE.md`: Catppuccin, Gruvbox, Rosé Pine, Dracula, Nord, Tokyo Night,
Solarized, Everforest, Kanagawa, Ayu, Atom, Night Owl, Sonokai, Andromeda
and the big Google set), one JSON file each, with stable ids from the path:
`catppuccin/mocha-sky`, `google/tokyo-night`, `google/tokyo-night-light`.
They come after the 14 built-in choices in Perihelion Settings' Palette row
(type to search) and work like the built-in palettes: the wallpaper orders
the three accents and, with Wallpaper tint on, tints the backgrounds.

Re-import after an upstream release (one command; reads the table with
`git show`, so local patches in the checkout don't leak in):

```
theme/import-eh-palettes.py <upstream-checkout> --ref <commit>
```

It writes the files, `SOURCE.json` (commit, counts, flagged palettes) and
`NOTICE.md` (credits). Hex values are converted exactly as upstream
does (`rgbToHex`). Palettes whose text is hard to read (`low_contrast`,
WCAG below 4.5:1) or that upstream files under Light on a dark
background (`light_mismatch`) are flagged; `perihelion-theme
--list-palettes` leaves the low-contrast ones out (`--all` shows them).
Licence: GPL-3.0 like the upstream data, credits in `palettes/NOTICE.md`.

**Your own palettes:** put files of the same format in
`~/.local/share/perihelion/palettes/` (`$XDG_DATA_HOME/perihelion/palettes`).
A file there is `custom/<name>`; in a subfolder it's `<folder>/<name>`, and
the same id as a shipped palette replaces it. They show up in Perihelion
Settings (marked "yours") and follow the wallpaper like the rest; an edited
file recolors at the next wallpaper change or `perihelion-theme --force`.
Only `background`, `foreground` and `accent` are required:

```json
{
  "name": "Sunset",
  "light": false,
  "colors": {
    "background": "#1b1020", "foreground": "#f5e6ff", "accent": "#ff7a59",
    "accent2": "#ffb86c", "accent3": "#c792ea"
  },
  "ansi": ["#1b1020", "#ff5370", "#c3e88d", "#ffcb6b", "#82aaff", "#c792ea", "#89ddff", "#f5e6ff",
           "#4b3a55", "#ff5370", "#c3e88d", "#ffcb6b", "#82aaff", "#c792ea", "#89ddff", "#ffffff"]
}
```

| Key in `colors` | Upstream role | Used for |
|---|---|---|
| background | surface | base: bar, popups (mantle/crust are it mixed toward `shadow`) |
| foreground | on_surface | text |
| surface | surface_variant | surface0: module and hover backgrounds |
| surface_text | on_surface_variant | subtext0 (overlay1/2 sit between it and `outline`) |
| hover / hover_text | hover / on_hover | surface1 (surface2 is it mixed with `outline`) |
| outline | outline | overlay0: inactive workspaces |
| shadow | shadow | the darkest steps |
| accent, accent2, accent3 | primary, secondary, tertiary | the three accents (border, wave, matrix) |
| error | err | reserved; never picked as an accent |
| *_text | on_* | kept for exactness and later use |

Left out, `light` comes from the background; missing roles are mixed from
background and foreground. `ansi` (16 colors) sets the terminal's red to
cyan when Material You isn't there to; without it (all of the imported
themes) Catppuccin's are used, as in the Material You style.

Installed copies of `perihelion-theme` look in `/usr/share/perihelion/palettes`
(`$PERIHELION_THEME_SHARE/palettes`), so the ISO build has to install
`theme/palettes/` there (Perihelion's `build/install-perihelionbar.sh`); a git
checkout finds `theme/palettes/` next to the script.

## How a palette follows the wallpaper ("auto" and "From the wallpaper")

1. The wallpaper path comes from `~/.config/perihelion/wallpaper`, the file
   `perihelion-wallpaper` writes and starts swaybg from, so the colors and the
   picture on screen have one source. (swaybg's `-c #24273a` is only the
   letterbox color behind `-m fill`; it is not a theme input.)
2. It is read as a 96 px thumbnail. Flavor "auto" goes by its mean OKLab
   lightness: Latte from 0.76, Frappé from 0.58, Macchiato from 0.38, else
   Mocha (Gruvbox and Rosé Pine "auto" the same way).
3. Accents: every pixel with OKLCh chroma 0.045 or more votes, weighted by
   its chroma, for the palette accent nearest in hue (a vivid pixel prefers a
   vivid accent). The three accents with the most votes, at least 35° apart
   (then 20°), become accent 1 / 2 / 3; a wallpaper with fewer distinct colors
   fills the rest from the palette's defaults (Catppuccin: blue, pink, yellow...).
4. Wallpaper tint: the backgrounds and text move toward the winning accent's
   real hue in the picture, by how colorful the picture is (0 to 1). A vivid
   wallpaper gives a clearly tinted bar; a nearly grey one keeps the palette's
   own neutrals.
5. Fallbacks: an image that can't be read, or a grey one (almost no votes),
   uses the palette's own accents and no tint. "The palette's own" accents
   skip steps 3 and 4.

## The terminal and fastfetch

The terminal follows the chosen style like everything else. Material You:
matugen's own roles for the wallpaper (a light scheme still gets the same
wallpaper's dark scheme for the terminal), laid out like a matugen kitty
template: color1 = base16 base08 held bright enough to read, color2/3 =
secondary/primary fixed-dim, color4-6 the template's dark tones lifted to read
on the dark background. A palette: its own accents, exact (Catppuccin
Macchiato's blue is #8aadf4), as color1/2/3 and again 4/5/6, on its darkest
shade; a light palette's accents (Latte) are lifted just enough to read.
matugen does not run for a palette, so switching Material You -> palette ->
Material You leaves no colors of the other behind. Distro logos: Arch and
CachyOS draw in 36 (color6, accent 3), Fedora in 34/37.
`perihelion-theme --dry-run` prints the terminal colors it would write. fastfetch keeps
Veyl OS's layout, which names terminal colors (OS 31, WM 32, PC and after 33),
so it follows the wallpaper through kitty: there are no colors in its
config.jsonc to rewrite.

## Every output, and how it reloads

`perihelion-theme` is the one routine every path runs: Perihelion Settings
(Style, Palette, Matugen scheme, Mode...), the wallpaper picker
(Super+Shift+W, the app drawer, `perihelion-wallpaper`) and login. Runs take
a lock, so they never overlap; each file is written to a temporary name and
renamed into place, and only rewritten when its content changes.

| Output | Read by | Reload |
|---|---|---|
| `~/.config/perihelionbar/matugen.json` | bar, dock, desktop cards, Glance, app drawer, lock screen | SIGUSR1 to the bar and shell; the drawer watches the file; the lock screen reads it when it locks |
| `~/.config/kitty/perihelion-colors.conf` | kitty (`globinclude` in kitty.conf), so fastfetch | SIGUSR1 to kitty |
| `~/.config/btop/themes/perihelion.theme` | btop when btop.conf has `color_theme = "perihelion"` | SIGUSR2 to btop |
| `~/.config/mango/colors.conf` | Mango's borders | `mmsg dispatch reload_config` |
| `~/.config/gtk-{3,4}.0/perihelion-glass.css` | GTK windows (Mango) | gtk-theme round trip |
| fuzzel.ini `[colors]`, Strata, cava, mako, cmatrix | each program | cava SIGUSR2, `makoctl reload`, next start |

Your own files are never overwritten: btop.conf, kitty.conf and a gtk.css of
yours are only read. When one of them keeps the colors from showing (btop.conf
naming another theme, kitty.conf without the include), the run says so in the
log. The installer asks before changing the one line involved.

Problems are written to `~/.local/state/perihelionbar/theme.log`, one line
with the reason, plus one summary line per run.

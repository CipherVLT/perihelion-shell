
# Perihelion Bar

A native Zig/Wayland desktop for **MangoWM and Hyprland**: the bar and dock, desktop cards, Glance, the window overview, Settings (with Updates), a lock screen, an app drawer, wallpaper theming and a wallpaper picker. Light by design.

Where it came from and whose work it includes: [NOTICE.md](NOTICE.md).

## Install

Pick the guide for your distro below; each one is a complete walkthrough, from a freshly installed system to Perihelion Bar running on your desktop.

<!-- distro-table: each row's guide must have a CI job, or its status must say "experimental, not tested in CI" (tests/docs-check.sh) -->

| Your distro | Guide | Status |
|---|---|---|
| Arch, CachyOS (v3/v4 too), EndeavourOS, Garuda, other Arch-based | [docs/install/arch.md](docs/install/arch.md) | Tested in CI: Arch (MangoWM and Hyprland), CachyOS v3 (MangoWM). CachyOS v4, EndeavourOS, Garuda and other Arch-based: experimental, not tested in CI |
| Fedora 45 and later (Workstation, Server, spins; not Silverblue, Kinoite or Bazzite) | [docs/install/fedora.md](docs/install/fedora.md) | Tested in CI: Fedora 45 (MangoWM). Fedora 46 and later, Hyprland on Fedora: experimental, not tested in CI |
| PikaOS 4 | [docs/install/pikaos.md](docs/install/pikaos.md) | Experimental, not tested in CI (there is no official PikaOS container image) |
| Perihelion Linux (the ISO) | [docs/install/perihelion-linux.md](docs/install/perihelion-linux.md) | Already installed; updates come from Settings > Updates. Tested in CI: the ISO build rehearses the whole install |

On any other distro the installer stops with a clear message before it changes anything.

### Quick install

The same command on every distro in the table. Run it as your normal user; it asks for your password when a step needs root.

```sh
curl -fsSL https://raw.githubusercontent.com/CipherVLT/perihelion-shell/main/install.sh | bash
```

| Flag | What it does |
|---|---|
| `--yes` | Takes the default answer to every question, so it runs unattended. |
| `--wm=mango\|hyprland\|both` | Which window manager to set up. Default: the ones you have; MangoWM if you have neither. |
| `--existing=keep\|new\|beside` | What `--yes` does with a config of yours that differs from Perihelion's. Default: `beside` (Perihelion's goes next to yours as `<file>.perihelion-new`). |
| `--rebuild` | Builds again even when the installed programs already match this commit. |
| `--extras` | Also installs the optional extras (an image viewer, Blueman, wev). Perihelion Bar doesn't need them. |

With `curl | bash`, put flags after `bash -s --`, for example `curl -fsSL .../install.sh | bash -s -- --yes --wm=mango`.

To read the installer before running it, use a checkout:

```sh
git clone https://github.com/CipherVLT/perihelion-shell.git
cd perihelion-shell
./install.sh
```

### Build it yourself

If you already have the development packages your guide lists, you can build without the installer. With Zig 0.17.1 (`zig version` must print `0.17.1`), run in both folders the build command the installer uses (it also stamps the version and commit):

```sh
cd perihelionbar && zig build -Doptimize=fast --prefix "$HOME/.local" && cd ..
cd perihelionbar-shell && zig build -Doptimize=fast --prefix "$HOME/.local" && cd ..
```

The programs land in `~/.local/bin`. The installer does more than this (scripts, configs, the login session, the PAM file for the lock screen); the guides list every file.

## How the session starts

Log in with **Perihelion (MangoWM)** (`/usr/share/wayland-sessions/perihelion.desktop`). It runs `perihelion-session`, which copies Perihelion's Mango config from `/usr/share/perihelion/mango/` into `~/.config/mango` when you have none yet (an existing config is never touched), then starts Mango. The stock **Mango** session stays on the list.

`~/.config/mango/cfg/autostart.conf` holds one line, `exec_once=perihelion-session-start`. It starts each piece once and skips what is already running: notifications, the password prompt agent, the wallpaper, the bar and dock, the desktop widgets, the idle lock and the night light. The app drawer isn't started with the session: `Super + A` starts it and it quits after 10 minutes closed, so it uses no memory while you're not using it (`PERIHELION_DRAWER_IDLE_SEC` changes the 10 minutes; 0 keeps it running). Run it again to bring back anything that stopped; it logs to `~/.config/perihelionbar-config/logs/perihelion-session-start/trace.log`.

`perihelion-bar --version` prints the version and commit, for example `perihelion-bar 0.1.0-dev (20034aa)`.

## Updates

**Perihelion Settings → System → Updates** keeps Perihelion Shell current from its GitHub releases: **Check now**, **Download**, **Install update** (one password prompt), **Restart shell**. Before anything changes, a download is checked: its SHA-256, that it holds only the known program files at their known destinations, and that every program starts on your system. Your settings in `~/.config` and `/etc/pam.d` are never touched. A user timer (`perihelion-update-check.timer`) checks in the background and notifies you; switch off **Check automatically** to stop it.

From a terminal: `perihelion-settings --check-updates`, `perihelion-settings --download-update` (prints `ready <folder>`), `perihelion-settings --install-update <folder> <tag>`, then `perihelion-bar-start` and `appdrawer restart`. Running the installer again also updates (it builds the current commit). On **Perihelion Linux** the shell is updated with the system.

## Desktop widgets

`perihelionbar-shell` paints widget cards on the wallpaper layer: clock, weather, media controls, system monitor, top processes, network speed, user and uptime, fastfetch, calendar with reminders, sticky note.

- Same matugen colors as the bar, translucent cards.
- Turn cards on or off, and pick their options (clock face, System columns, bars or rings, units, Processes rows, Network graph and refresh, User card host and uptime wording, calendar reminders, note tabs and checklists), in **Perihelion Settings → Appearance → Desktop Widgets / Desktop Card Options**. The options are saved in `shell.json`, and the cards restart to apply them.
- **Ctrl + drag** any card to move it — position saves to `~/.config/perihelionbar/shell.json`.
- The Calendar card shows the month with arrows to step through months (click the month name to come back to today), the weekdays, and the days of the neighbouring months dimmed. Today sits on a soft disc in your accent colour, public holidays are in the holiday colour, and a day with a reminder has a short accent bar under its number. Under the month, today's holiday or the next one is shown with its date and how many days away it is.
- Calendar reminders live in `~/.config/perihelionbar/reminders.txt` (`YYYY-MM-DD HH:MM text`, or `YYYY-MM-DD HH:MM lead text` to be notified `lead` days early). Click a day to add or remove one.
  - The Calendar card can list today's and upcoming reminders under the month, earliest first, under a **Reminders** header. Each shows its text with the day and time under it (`Today · 09:00`); today's ones whose time has passed are dimmed. Click a row to open that day's reminders. Pick how many rows in Settings, or set `"calendar_reminders"` in `shell.json` to 0 (off, the default) up to 6. The card grows by one header plus the rows, so you may need to drag a card that sits right under it.
  - The card re-reads the file every 30 seconds (and right after you add or remove a reminder from the card). The read is at most 4 KB of a local file, and the list is only redrawn when it changes.
- The Notes card holds up to nine notes. Click a note to type in it. Esc, or clicking somewhere else, saves it, and it also saves itself a moment after you stop typing.
  - **Tabs:** the header has one tab per note, **+** for a new note and **×** to delete the open note. Click × twice to confirm. The deleted text is kept in `notes/.last-deleted.txt`, in case you change your mind. A new note you leave empty just goes away.
  - **Checklists:** start a line with `- [ ] ` and it shows as a checkbox when you're not typing. Click the box to tick it. `- ` lines show as bullets and `# ` lines as headings. While you type, you see the plain text.
  - **Files:** each note is a plain text file, `~/.config/perihelionbar/notes/note1.txt` to `note9.txt`, so your old note is note 1. Edit them with anything; the card picks up changes and new files by itself. A note can hold 4 KB. A bigger file is shown but not editable here, so it never gets cut short.
  - Scroll with the mouse wheel when a note is longer than the card, or drag the card's bottom-right corner to make it bigger.

  Settings in `shell.json`:

  ```json
  "notes_tabs": true,
  "notes_checklists": true,
  "notes_lines": 6,
  "notes_dir": "",
  "notes_page": 1
  ```

  `notes_tabs: false` hides the header for a single plain note. `notes_lines` (3–30) sets how many lines the card shows. `notes_dir` keeps notes in another folder, such as a synced one (`"~/Sync/notes"`). `notes_page` remembers which note was open.
- Weather comes from [Open-Meteo](https://open-meteo.com) (no API key): current conditions plus a 7-day strip on the card, icon + temperature on the bar, refreshed every 15 minutes. The bar and the card read the same settings and share one cached answer (`~/.cache/perihelionbar/weather.cache`), so they always agree. Click the card to open the full forecast (weather.gov in the US, Windy elsewhere). Temperatures are in °F for places in the US and °C elsewhere, unless you choose. Set the place in `shell.json`:

  ```json
  "weather_latitude": 41.8781,
  "weather_longitude": -87.6298,
  "weather_city": "Chicago",
  "weather_units": "auto",
  "weather_click": "forecast",
  "weather_auto_location": true,
  "weather_refresh_minutes": 15,
  "weather_ip_url": ""
  ```

  Coordinates are the most reliable choice, and `weather_city` is then just the label. With no coordinates, `weather_city` is looked up once. It can be a city or postal code, `"DeSoto, TX"` (a city in that US state), `"Lyon, FR"` (a city in that country) or `"32.59,-96.86"` (coordinates). With neither, the shell guesses the place from your IP address (turn that off with `weather_auto_location: false`). The first line of `~/.config/perihelionbar/weather-location` is read the same way when `weather_city` is empty.

  `weather_units` is `"auto"`, `"C"` or `"F"`. `weather_click: "units"` makes a click switch °C/°F instead of opening the forecast. Both are also in Perihelion Settings.
- The Fastfetch card follows your fastfetch config, the same one your terminal uses. With Perihelion's config, that means your distro's logo in the wallpaper's colours, then `user@host`, then the Hardware, Software and Uptime / Age / DT sections with the same rows and icons (PC, CPU, GPU, memory, disk, distro, kernel, BIOS, packages, WM, OS age, uptime, date and time). The terminal's box lines become section headers, and the tree marks before each key are dropped. Only modules your config lists are shown, so no local IP unless you add it.
  - **Which config:** `fastfetch_config`, else `~/.config/fastfetch/config.jsonc` (or under `$XDG_CONFIG_HOME`), else Perihelion's default at `/usr/share/perihelion/fastfetch/config.jsonc`.
  - **Which program:** `fastfetch_binary`, else `perihelion-fastfetch` if one is on your PATH, else `fastfetch`. With none of them, the card fills in what it can read itself.
  - **How often:** fastfetch runs at start and every 30 minutes. Uptime, memory, disk and the clock are updated every minute without starting a process.
  - **Rows fastfetch can't see from the desktop:** the card isn't started from a terminal, so it fills these itself. **Shell** is your login shell (from your account, else `$SHELL`) with its version, such as `bash 5.2.37`. **Terminal** is the terminal you'd get: `$TERMINAL`, else the first installed entry of xdg-terminal-exec's `xdg-terminals.list`, else what Mango's Super+Return bind launches, else foot if it's installed; shown with its version. **Terminal Font** comes from that terminal's config: foot's `foot.ini` (`font=`), kitty's `kitty.conf` (`font_family` / `font_size`, following `include` lines) or alacritty's `alacritty.toml`, with each terminal's default when the config doesn't set one. **Wmtheme** shows the GTK theme (gsettings, else `gtk-4.0` or `gtk-3.0` `settings.ini`), since Mango has no theme of its own. These are read once at start.
  - A key whose format repeats its own label (`"format": "Uptime: {formatted}"`, `"OS Age: {result}"`) shows that label once: the row reads `Uptime   11 mins` and `OS Age   0 days`.
  - A row with nothing to show is left out instead of showing a dash.

  Settings in `shell.json`:

  ```json
  "fastfetch_config": "",
  "fastfetch_binary": "",
  "fastfetch_refresh_minutes": 30,
  "fastfetch_logo": "auto",
  "fastfetch_fields": ["os", "host", "kernel", "uptime", "packages", "shell", "wm", "cpu", "gpu", "memory", "disk"]
  ```

  - **`fastfetch_config`:** a config file path, or `"none"` to ignore your config and show `fastfetch_fields` (fastfetch's plain rows; add `display`, `theme`, `icons`, `font`, `bios`, `de` or `datetime` if you like).
  - **`fastfetch_binary`:** a path, a name on your PATH, or `"none"` to never start a process.
  - **`fastfetch_logo`:** `"auto"` (the text logo your config points to), `"distro"`, `"none"`, or a path to a text logo.

- The System card shows CPU and memory use plus CPU and GPU temperatures, read straight from the kernel's sensors (no `lm_sensors` needed). NVIDIA's proprietary driver is read with `nvidia-smi` (from `nvidia-utils`), at most every 5 seconds. A sleeping laptop GPU shows "asleep" and is left alone, so it doesn't wake up. With more than one GPU, click the card to switch between them. Settings in `shell.json`:

  ```json
  "system_gpu": "auto",
  "system_temp_units": "C",
  "system_temp_interval_seconds": 2,
  "system_nvidia_smi": true
  ```

  `system_gpu` takes `"auto"` (prefers a dedicated card), `"none"` (shows the load average instead), a list position (`"0"`, `"1"`), a vendor (`"amd"`, `"intel"`, `"nvidia"`), or a PCI address such as `"0000:03:00.0"`.

  `"system_style"` picks the card's look. `"columns"` (the default) shows seven readings side by side: CPU, CPU temperature, memory, GPU temperature, GPU busy, download and upload. Each has its value on top, a thin rounded bar that fills from the bottom, and an icon under it. A reading is in your accent colour normally, turns amber when it gets busy or warm, and turns your theme's error colour when it's high. The marks are 60 % and 80 % for CPU and GPU, 75 % and 90 % for memory, and 70 °C and 85 °C for temperatures; the network bars are full at 10 MB/s. A reading the computer doesn't have (no GPU sensor in a virtual machine, say) stays in its place, dimmed, with "n/a". `"bars"` keeps the rows: CPU, memory, and the GPU, or the load average when the GPU has no reading. `"rings"` shows ring gauges for CPU, memory, GPU and CPU temperature, using the same colours; a reading the computer doesn't have gets no ring.

- The Clock card has four faces. Pick one with `clock_style`:
  - `"digital"` (default): big hours and minutes, with the date underneath and the weekday in your accent colour.
  - `"flip"`: split-flap tiles.
  - `"stacked"` (or `"macos"`): hours above minutes, with the date beside them.
  - `"classic"`: the original two lines of text.

  The other settings work with every face:

  ```json
  "clock_style": "digital",
  "clock_24h": true,
  "clock_seconds": false,
  "clock_date": true
  ```

  Without seconds, the card only redraws once a minute.

- The Processes card lists the busiest programs, by CPU or by memory. Click it to switch, and your choice is saved. It only shows them: it can't stop or change a process. It reads `/proc` itself every 3 seconds and never starts a program. CPU is shown as a share of one core, like `top`, so one program can show more than 100 %. Kernel threads are left out. Settings in `shell.json`:

  ```json
  "processes_sort": "cpu",
  "processes_count": 6,
  "processes_interval_seconds": 3,
  "processes_group": false
  ```

  `processes_count` can be 3 to 8. `processes_group: true` adds up programs that run as several processes, such as a browser, and shows how many there are (`firefox ×12`). The card is on by default. You can hide it in Settings like any other card.

- The Network card shows your download and upload speed, added up over your wired, Wi-Fi and mobile-broadband connections. Loopback, VPN tunnels, bridges and container interfaces are left out, so nothing is counted twice. Under the header, a graph shows the last 60 readings (two minutes at the default): download in your accent colour, upload dimmer, scaled to the busiest reading. It reads `/proc/net/dev` itself and never starts a program. It says *offline* when no such connection exists, and it only redraws when a number or the graph changes. Settings in `shell.json`:

  ```json
  "network_graph": true,
  "network_interval_seconds": 2
  ```

  `network_interval_seconds` can be 1 to 10. With `network_graph: false` the card is just the header and the two speeds.

- The User card shows your distro's logo on a rounded square tile, `user@host` as a bold heading with a thin line under it, and how long the computer has been up (`Uptime  2 hours, 39 mins`, or `2h 39m` when the long form doesn't fit) next to a small clock. The logo is the icon your `/etc/os-release` names in `LOGO=` (on Perihelion, Fedora's `fedora-logo-icon`), found through your icon theme; without one, the distro symbol the Fastfetch card uses, and failing that the first letter of your name on an accent-coloured circle. Your name, the host name and the logo are read once at startup, and the uptime from `/proc/uptime`. The card redraws once a minute. Settings in `shell.json`:

  ```json
  "user_host": true,
  "user_uptime_short": false,
  "user_show_name": false
  ```

  `user_host: false` makes the heading just your user name. `user_uptime_short: true` always uses the short form. `user_show_name: true` adds your full name (from your account, or your login name) under the heading.

**Overview (`Alt + W`):** GNOME-style grid of live window screenshots with search + workspace strip + favorites dash. `perihelion-shell overview toggle` works from scripts too.

**Glance (`Super + I` on MangoWM, in Perihelion Linux and in the Mango config `install.sh` deploys):** a dashboard over your windows: a glass panel in the middle of the screen with the wallpaper dimmed behind it, a row of tabs (**Overview**, **Media**, **Weather**, **Apps**) and a gear that opens Perihelion Settings. The Overview has the desktop cards themselves: Clock and Weather on the left, the Calendar in the middle, User and Media on the right, and System along the bottom. They look and behave like their desktop versions: the calendar's month arrows work, and so do the media buttons. Clicking the Weather card opens the Weather tab, and clicking the Media card anywhere but its buttons opens the Media tab. **Esc** or a click outside the panel closes it. You don't need the cards on your desktop to use Glance.

- **Media tab:** the large cover, the player and whether it's playing, the title, artist and album; a seek bar (click or drag it, the track jumps there when you let go) with the elapsed and total time; shuffle, previous, play/pause, next and repeat (a small 1 means repeat one); the output volume with a mute button and a slider you can drag (the sound follows while you drag). With more than one player running, a row of buttons along the bottom picks which one the tab shows and controls. It reads the player every 2 seconds while the tab is on screen (one short `playerctl`/`pactl` run), and not at all otherwise. Player names go to `playerctl -p` as plain arguments, never through a shell.
- **Weather tab:** the current conditions large (icon, temperature, condition, today's high and low, the place, and when the reading is from, marked Offline in the accent if the last refresh failed), six small tiles (feels like, humidity, wind with its direction, sea-level pressure, sunrise, sunset), an hourly strip starting at Now with the time, icon, temperature and chance of rain (as many hours as fit, up to 24; midnight shows the new day's name), and the 7-day forecast with each day's low and high on a bar scaled to the week. Units follow the Weather card (°F, mph and inHg, or °C, km/h and hPa) and times follow the clock's 12/24-hour setting. The arrow button opens the full forecast in the browser, the circular one refreshes now. Without a reading it says why: no location set, city not found, finding your location, loading, or offline with a Try again button. It shares the Weather card's cache and refresh period (15 minutes unless `weather_refresh_minutes` says otherwise), and checks it only while the tab is on screen.
- **Apps tab:** an **All apps** button (with your distro's logo) that opens the app drawer, and a **Trash** button that says whether the trash is empty and opens it in the file manager (there is no empty-trash button here). Under them, **Pinned**: the dock's pinned apps, from the dock's own list and in its order, with the same icons. An app with open windows has a marker under it (wider when it has focus, one dot per window up to three). Then **Running**: open apps that aren't pinned, one per app, as the dock's taskbar groups them. Clicking an app raises its window, or starts it when nothing is open, and Glance closes. Pins are read-only here: pin and unpin from the app drawer and the dock. The tab follows Mango's window events (as the dock does) plus a 2-second re-read while it's on screen, and nothing at all otherwise. Apps start from their pin's command split into words, never through a shell. Running apps are listed on MangoWM only.
- From a script: `perihelion-shell glance [toggle|open|close] [overview|media|weather|apps]`. The tab picks the page an open shows, and `toggle media` while Glance is up on another page switches to Media instead of closing.
- Light by design: nothing exists while it's closed (no surface, no buffers, no card copies, no timers, no `playerctl` or `curl` runs). Open, its cards tick on their own schedules, and the panel is drawn again only when something on it changes. After the 220 ms fade-and-grow there is no animation running. Weather comes from the answer the bar and the desktop card already share, so opening Glance doesn't fetch it again.
- **Perihelion Settings → Appearance → Glance**, or in `shell.json`:

  ```json
  "glance_enabled": true,
  "glance_start_tab": "overview"
  ```

  `glance_enabled: false` makes the command answer that Glance is off. `glance_start_tab` (`overview`, `media`, `weather` or `apps`) is the page a plain toggle opens on.

## Bar extras

**Brightness OSD:** when the screen brightness changes (the brightness keys run `brightnessctl`), the bar shows the same panel as the volume OSD: a sun icon, the level bar and the percentage, gone about 2 seconds after the last change. The bar doesn't listen to the keyboard: it keeps the backlight's `actual_brightness` file open and the kernel wakes it on every change (plus one tiny re-read a second for drivers that don't signal). It picks the device brightnessctl would (firmware over platform over raw). Without a backlight (desktops, virtual machines) it does nothing at all. Turn it off with `"bar": { "brightness_osd": false }` in `~/.config/perihelionbar/config.json`.

**Notifications:** mako still shows the pop-ups; the bar adds a bell (module `notifications`, on unless `config.json` gives it `"enabled": false`). Clicking it opens a panel with mako's recent notifications, newest first (up to 20 kept, 10 shown with a "+N older" line): the app, the title and the first line of the text. mako's history has no times, so there is no age. Underneath:

- **Do not disturb** turns mako's `do-not-disturb` mode on or off (`makoctl mode -a` / `-r`): no pop-ups, while the history still fills. The bell is crossed out while it's on. mako forgets modes when it restarts, so the bar saves the choice in `~/.local/state/perihelionbar/notifications` and puts it back when mako starts again. The mode comes from the `[mode=do-not-disturb]` / `invisible=1` section `perihelion-theme` writes into `~/.config/mako/config` (a mako config you wrote yourself needs those two lines).
- **Clear all** dismisses the pop-ups (`makoctl dismiss --all`) and empties the panel. mako can't delete its history, so the bar remembers the newest notification it cleared (in the same state file) and hides everything up to it, until mako restarts.

makoctl runs only when you open the panel or press one of the two buttons, never on a timer, and is stopped if it doesn't answer within 3 seconds. Without mako running, the bell is dimmed and the panel says so. The bell shows no unread count: that would mean asking mako every few seconds.

**Control Center:** a sliders icon (module `control_center`, on unless `config.json` gives it `"enabled": false`) opens one panel:

- **Volume** slider for the main output (click the speaker to mute), and **Brightness** for the screen backlight (`brightnessctl`). While the panel is open the volume and brightness OSDs stay away, since the sliders already show the level. Without a backlight the Brightness slider is dimmed.
- **Wi-Fi**: turns the Wi-Fi radio on or off (`nmcli radio wifi`) and shows the network you're on. Dimmed with "No Wi-Fi" when there's no Wi-Fi hardware.
- **Bluetooth**: powers the adapter on or off (`bluetoothctl power`, unblocking it with `rfkill` first). Dimmed with "No adapter" when there is none or bluetoothd isn't running.
- **Power**: each click moves to the next profile power-profiles-daemon offers (Saver, Balanced, Performance). Dimmed without the daemon.
- **Keep awake**: stops the screen from locking and the session from going idle (swayidle's 10-minute lock) while it's on. The bar holds an idle inhibitor on its own surface, so when the bar quits the inhibitor goes with it and the machine can't stay awake by accident. It only lasts for the session, and it doesn't stop a lock when you suspend yourself. Mango counts an inhibitor only while its surface is shown, which the bar always is; with the bar switched off there's no Control Center either. Dimmed if the compositor doesn't offer idle inhibiting.
- **Do not disturb**: the same switch as in the notifications panel (mako's do-not-disturb mode); changing it in either place changes both and the bell.

Pills that are on wear your accent colour. The states are read only while the panel is open: once when it opens and every 2 seconds after, each command stopped if it hangs for 3 seconds. Nothing runs while it's closed.

## Lock screen (MangoWM)

**perihelion-lockscreen** locks the session: the wallpaper under soft fades, the date and a large clock cut from frosted glass (AM/PM beside it in 12-hour mode), your account photo in a glass circle (`~/.face`, then the AccountsService icon, otherwise your initial on a frosted plate), your username, a frosted **Enter Password** pill with an arrow, and one hint line: *Press Enter to unlock*, *Caps Lock is on*, *Checking…* or *Incorrect password*. Escape clears what you typed.

- **When it runs:** `Super + L`, **Lock** in the power menu, and swayidle after 10 idle minutes and before every suspend. All three run `/usr/bin/perihelion-lock`, which starts `perihelion-lockscreen -f`. `-f` returns only once the compositor has confirmed the lock and every monitor shows it (at most 2 seconds), so a suspend can't catch the desktop unlocked. Pressing `Super + L` while locked does nothing and leaves the lock as it is.
- **Follows your setup:** the current wallpaper (or the theme's background colour if the wallpaper can't be read), the theme's accent and red from `perihelion-theme`, and **Settings → 24-hour clock** (`clock_24h` in `shell.json`). The username is read when it starts.
- **Safe by design:** it uses ext-session-lock-v1, so only a correct password unlocks. If the lock screen crashes or is killed, Mango keeps the session locked (see *If the lock screen crashes* below). It puts one lock surface on every monitor, including monitors plugged in while locked. The password is checked by PAM on a separate thread, using `/etc/pam.d/perihelion-lock` (`auth include login`, the same check as a console login; `login` itself if that file is missing). The typed password stays in memory that is never swapped and is wiped after every attempt and on exit. The log (`perihelion-lockscreen/` in the log folder) records only locks, unlocks, wrong attempts, PAM problems and monitors coming and going, never anything about the password.
- **Screens off while you're away (OLED burn-in):** 30 seconds after the last key press or mouse move on the lock screen, every monitor is powered off (DPMS, through wlr-output-power-management) and the lock frame drops to near black, so a monitor that can't be powered off still shows almost nothing. Any key or mouse move turns them back on; unlocking, or the lock screen being stopped, always turns them on first. Idle inhibitors from apps hidden under the lock don't keep the screens on. Nothing to set up: Mango has both protocols. `trace.log` in `perihelion-lockscreen/` records *idle, screens off* and *input, screens on*.
- **After suspend:** if the monitor is re-detected on resume (some GPUs and virtual machines do that), Mango closes everything on the old monitor; the bar, the dock and the desktop widgets now start again on the new one by themselves (at most 6 times in 5 minutes).
- **Readable on any wallpaper:** when the wallpaper behind the date, the username or the hint is bright, a soft dark patch and a stronger shadow sit behind that line (measured once per monitor size; dark wallpapers look exactly as designed). Pictures: `assets/lock-preview/` (a bright wallpaper before and after, and a dark one).
- **Light:** it isn't running while you're unlocked. While locked it draws a frame when the minute changes, when you type, and once a second for the caret while there's text in the field. cairo, pango and PAM are linked into this one program only.

### If the lock screen crashes

Mango then shows a plain locked background. Nothing on the desktop takes input, but Mango still switches consoles with `Ctrl + Alt + F1`–`F12`, and the session (with your open windows) is still there. To unlock:

1. Switch to a text console: `Ctrl + Alt + F3`, and log in as yourself.
2. Start the lock screen again on your session:

   ```sh
   export XDG_RUNTIME_DIR=/run/user/$(id -u)
   ls "$XDG_RUNTIME_DIR"            # your session's socket: wayland-0 (or wayland-1, …)
   WAYLAND_DISPLAY=wayland-0 perihelion-lockscreen -f
   ```

   Use the `wayland-N` name `ls` printed (not the `.lock` file). If there are several, it's the one Mango created; `perihelion-lockscreen` exits with an error on the wrong one, so try the next. With `-f` it returns to the prompt once the lock is back, and keeps running when you log out of the console (`exit`).
3. Go back to the graphical session: `Ctrl + Alt + F1` (or `F2`, whichever shows your desktop), and unlock with your password.

## Welcome & Settings

**Perihelion Bar Welcome** (`perihelionbar-welcome`): a first-login tour with update and Settings shortcuts, a few optional extras (audio effects, graphics apps, video players, text editors), the keybindings and the project links.

**Perihelion Settings** (`perihelion-settings`): the bar's look and modules, the dock, desktop cards, colours, Sound, Bluetooth, Updates, and pages for your window manager (keys, monitors, animations, rules, autostart, environment). On MangoWM it edits `~/.config/mango/cfg/` directly. When a newer Mango stops reading a key Settings used to write (`dwindle_smart_resize` in 0.19.1, `drag_tile_small` in 0.19.10), Settings no longer offers it and drops its line the next time it saves that file, so Mango shows no config error for it.

**Settings → System → Sound** works with PipeWire (through its PulseAudio side, `pipewire-pulse`, and its own tools). It has four tabs:

- **Devices:** the output and input to use, their volume and mute, a speaker test (front left, then front right; needs `sound-theme-freedesktop`), and each sound card's profile. Software devices such as Easy Effects or a loopback are listed too, marked *(virtual)*. **Allow volume above 100%** lets the sliders go up to 150% (`"sound": { "allow_over_amplification": true }` in `~/.config/perihelionbar/config.json`; off by default).
- **Bluetooth Audio:** connected Bluetooth headphones and speakers, with their profile, codec and, when the device reports it, battery. Pairing and connecting are on the Bluetooth page (**Manage in Bluetooth**).
- **Apps:** each app that plays or records, with its own volume, mute and the device it uses.
- **Engine:** PipeWire's sample rate (default, allowed, forced) and quantum (default, forced). These apply at once and last until PipeWire restarts; nothing is written to its configuration. Also: live latency, xruns and DSP load (from `pw-top`, once a second while the tab is open), a per-device latency offset in frames or nanoseconds (**Apply**, **Reset all**), and **Restart WirePlumber** / **Restart PipeWire**, each after a confirmation.

The page costs nothing until you open it. While it is open, one `pactl subscribe` tells it about changes; the Engine tab adds its once-a-second reading only while that tab is shown. `perihelion-settings --page Sound/Engine` opens it on a tab (`Devices`, `Bluetooth`, `Apps`, `Engine`). The latency row names the format the device really runs at (`S24LE`, for example), whatever a configuration asked for.

**Settings → System → Bluetooth** works with BlueZ, through `bluetoothctl`:

- **Adapter:** Bluetooth on or off. When it is blocked in software (airplane mode, `rfkill block`) the page says so and offers **Unblock**; a hardware switch is named as such.
- **My devices:** paired devices, connected first, with the battery when the device reports one, and **Connect** / **Disconnect**. Open a device for **Trusted** (it may connect by itself), **Open Sound** (headphones and speakers: Sound → Bluetooth Audio) and **Forget** (asked first).
- **Nearby devices:** put a device in pairing mode and press **Scan** (30 s, and it stops when you leave the page), then **Pair**. Pairing brings its own agent (`bluetoothctl --agent NoInputNoOutput pair`), then marks the device trusted and connects it. If pairing or connecting fails, the page explains BlueZ's reason and offers **Forget and Re-pair**, which is what fixes a device that was reset or paired with another computer.

Devices that need a PIN or passkey typed in (some keyboards) can't be paired here yet; pair those with `bluetoothctl` in a terminal. The page costs nothing until you open it; while it is open, one `bluetoothctl` (with no agent of its own) tells it about changes. `perihelion-settings --page Bluetooth` opens it.

## Keybindings

The same on MangoWM (`~/.config/mango/cfg/keybinds.conf`) and Hyprland
(`~/.config/hypr/perihelion.lua`); `Super + H` lists every key.

| Keys | Action |
|---|---|
| `Super + Enter` | Terminal (kitty); `Super + Shift + Enter` floating |
| `Super + D` | App launcher |
| `Super + A` | App drawer |
| `Super + I` | Glance |
| `Alt + W` | Window overview |
| `Super + Shift + W` | Wallpapers |
| `Super + E` / `Super + B` | Files (Strata) / browser |
| `Super + L` | Lock the screen |
| `Super + Shift + Q` | Power menu |
| `Super + Shift + D` | Restart the bar and dock |
| `Super + Q` / `Super + W` / `Super + F` | Close / float / fullscreen |
| `Super + 1–9`, `Super + Shift + 1–9` | Workspaces, move window there |
| `Super + Shift + S`, `Print` | Screenshot: region, screen |
| `Super + G`, `Super + Shift + G` | Glass windows, blur strength (MangoWM) |

MangoWM starts everything with `perihelion-session-start` (see *How the session
starts* above); Hyprland starts the bar and its dock with `perihelion-bar-start` (run it
again to restart both), plus `perihelion-shell`, the app drawer, swayidle (lock after 10
minutes and before suspend) and the dbus activation line the portals need.

## Credits

- The lock screen's design and much of its code (`perihelionbar-shell/src/lock/`): **Event Horizon**'s lock screen. Copyright and licence in [perihelionbar-shell/src/lock/NOTICE.md](perihelionbar-shell/src/lock/NOTICE.md).
- Palettes in `theme/palettes/`: **Event Horizon**'s colour themes (GPL-3.0), each crediting the scheme it is named after in `theme/palettes/NOTICE.md`. Monokai's are left out (no open licence).

## License

Perihelion Shell is free software under the [GNU General Public License v3.0](LICENSE):
you may redistribute and modify it under the terms of the GPL, version 3.

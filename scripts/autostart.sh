# shellcheck shell=bash
# What starts with the session, and how Settings > Updates knows this copy.
# Sourced by install.sh.

# What a Mango config needs for the full desktop: the starter line (it starts
# every piece once) or, in configs from before it, each piece on its own line.
MANGO_SESSION_LINE='exec_once=perihelion-session-start'
MANGO_NEEDS_OLD=(
    'exec_once=perihelion-bar-start'
    'exec_once=perihelion-shell'
    'exec_once=appdrawer start'
    'exec_once=swayidle -w timeout 600 perihelion-lock before-sleep perihelion-lock'
    'exec_once=dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_TYPE'
)
MANGO_NEEDS_KEYS=(
    'bind=SUPER,i,spawn,perihelion-shell glance toggle'
    'bind=SUPER,l,spawn,perihelion-lock'
)

# The Control Center's rows talk to these services. An existing system may
# manage its network another way, so they are never switched on here; the
# report says which are off and how to turn them on.
check_services() {
    local unit
    for unit in NetworkManager.service bluetooth.service power-profiles-daemon.service; do
        systemctl list-unit-files "${unit}" >/dev/null 2>&1 || continue
        systemctl is-enabled "${unit}" >/dev/null 2>&1 && continue
        warn "${unit} is not enabled (Control Center row stays dim). To use it: sudo systemctl enable --now ${unit}"
    done
}

# The update check Settings > Updates expects: a user timer that fires every
# hour and runs `perihelion-settings --check-updates --if-due`, which checks
# only when "Check automatically" is on and its interval has passed.
write_unit() { # NAME CONTENT
    local dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user" tmp
    mkdir -p "${dir}"
    tmp=$(mktemp)
    printf '%s\n' "$2" > "${tmp}"
    if cmp -s "${tmp}" "${dir}/$1"; then rm -f "${tmp}"; return 1; fi
    mv -f "${tmp}" "${dir}/$1"
    chmod 644 "${dir}/$1"
}

install_update_timer() {
    local dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user" changed=0
    write_unit perihelion-update-check.service '[Unit]
Description=Check for a new Perihelion Shell release

[Service]
Type=oneshot
ExecStart=/usr/bin/perihelion-settings --check-updates --if-due' && changed=1
    write_unit perihelion-update-check.timer '[Unit]
Description=Check for a new Perihelion Shell release (Settings > Updates decides how often)

[Timer]
OnBootSec=5min
OnUnitActiveSec=1h
Persistent=true

[Install]
WantedBy=timers.target' && changed=1
    # Enabled the way `systemctl --user enable` does it, so it works even
    # without a running user session (first install over SSH, containers).
    mkdir -p "${dir}/timers.target.wants"
    if [[ ! -L ${dir}/timers.target.wants/perihelion-update-check.timer ]]; then
        ln -sfn ../perihelion-update-check.timer "${dir}/timers.target.wants/perihelion-update-check.timer"
        changed=1
    fi
    if (( changed )) && systemctl --user daemon-reload >/dev/null 2>&1; then
        systemctl --user start perihelion-update-check.timer >/dev/null 2>&1 || true
    fi
    if (( changed )); then ok "Update check: perihelion-update-check.timer"; else ok "Update check already set up"; fi
}

# Settings > Updates reads "install.sh <commit>" from here.
write_install_marker() {
    local marker="${STATE_DIR}/install-method" want="install.sh ${COMMIT}"
    if [[ -f ${marker} && $(< "${marker}") == "${want}" ]]; then
        return 0
    fi
    printf '%s\n' "${want}" > "${marker}"
    ok "Settings > Updates: installed with install.sh at ${COMMIT}"
}

check_mango_autostart() {
    local dir="${XDG_CONFIG_HOME:-$HOME/.config}/mango" line missing=()
    if [[ ! -f ${dir}/config.conf ]]; then
        note "No ~/.config/mango yet: the \"Perihelion (MangoWM)\" login session writes it at your first login"
        return 0
    fi
    if ! grep -rqsxF "${MANGO_SESSION_LINE}" "${dir}" --include='*.conf'; then
        for line in "${MANGO_NEEDS_OLD[@]}"; do
            grep -rqsxF "${line}" "${dir}" --include='*.conf' || missing+=("${line}")
        done
        (( ${#missing[@]} )) && missing=("${MANGO_SESSION_LINE}  (or each of: ${missing[*]})")
    fi
    for line in "${MANGO_NEEDS_KEYS[@]}"; do
        grep -rqsxF "${line}" "${dir}" --include='*.conf' || missing+=("${line}")
    done
    if (( ${#missing[@]} )); then
        warn "Your Mango config lacks lines Perihelion Bar needs; add them to ~/.config/mango/cfg/ (autostart.conf / keybinds.conf):"
        printf '      %s\n' "${missing[@]}"
        log "missing mango lines: ${missing[*]}"
    else
        ok "MangoWM starts the bar, dock, shell, drawer and idle lock"
    fi
}

check_hyprland_autostart() {
    local dir="${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
    if { grep -qE 'require[[:space:]]*\(?[[:space:]]*["'"'"']perihelion["'"'"']' "${dir}/hyprland.lua" 2>/dev/null &&
        grep -q 'perihelion-bar-start' "${dir}/perihelion.lua" 2>/dev/null; } ||
        { grep -qxF 'source = ~/.config/hypr/perihelion.conf' "${dir}/hyprland.conf" 2>/dev/null &&
            grep -q 'perihelion-bar-start' "${dir}/perihelion.conf" 2>/dev/null; }; then
        ok "Hyprland starts the bar, dock, shell, drawer and idle lock"
    else
        warn "Hyprland does not load Perihelion Bar yet (see the lines above)"
    fi
}

# Quickshell (the app drawer) uses Qt's private API, so it must run on the
# exact Qt it was built against: when Qt is updated before the distro
# rebuilds Quickshell, it crashes at start ("likely due to a Qt version
# mismatch"). `quickshell -V -v` says so itself: "Qt: 6.12.1 (built against
# 6.12.0)"; it prints "(built against ...)" even when the two match, so the
# versions are compared, not the text. Package metadata can't
# tell (quickshell depends on an unversioned qt6-base), so this asks
# Quickshell, which works the same on every distro. Warns only: Qt and the
# user's packages are never changed here.
quickshell_qt_versions() { # prints "RUNTIME BUILT", or nothing when Quickshell can't say
    check_command quickshell || return 0
    NO_COLOR=1 timeout 10 quickshell -V -v 2>/dev/null |
        sed -n 's/^Qt: \([0-9][0-9.]*\) (built against \([0-9][0-9.]*\)).*/\1 \2/p' | head -n 1
}

# The pkgrel for a local rebuild of the installed quickshell: the next one up
# (1 -> 1.1, 1.1 -> 1.2, 1.9 -> 1.10), so pacman counts it newer than the
# repo build it replaces and lets any later repo rebuild (1.3, 2, 2.1)
# replace it in turn. makepkg takes a pkgrel only as integer[.integer]
# (^[0-9]+(\.[0-9]+)?$); anything else here fails rather than print a pkgrel
# makepkg would reject.
next_pkgrel() {
    [[ $1 =~ ^([0-9]+)(\.([0-9]+))?$ ]] || return 1
    if [[ -n ${BASH_REMATCH[2]} ]]; then
        printf '%s.%s\n' "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[3]} + 1))"
    else
        printf '%s.1\n' "$((10#${BASH_REMATCH[1]}))"
    fi
}

# Arch family, only Qt's patch release changed (6.12.0 -> 6.12.1) and
# quickshell is a pacman package (not quickshell-git): the same Quickshell
# release rebuilt from Arch's PKGBUILD fixes it, so print the exact commands.
# A minor jump (6.12 -> 6.13) may need a newer Quickshell; prints nothing.
quickshell_rebuild_hint() { # RUNTIME BUILT
    local installed pkgver pkgrel rel
    [[ $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $2 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && ${1%.*} == "${2%.*}" ]] || return 1
    installed=$(LC_ALL=C pacman -Q quickshell 2>/dev/null) || return 1
    installed=${installed#quickshell }          # 0.3.2-1.1
    pkgver=${installed%-*} pkgrel=${installed##*-}
    [[ -n ${pkgver} && ${pkgver} != "${installed}" ]] || return 1
    rel=$(next_pkgrel "${pkgrel}") || return 1
    printf '%s' "Only Qt's patch release changed (${2} -> ${1}), so rebuilding the same Quickshell fixes it: git clone https://gitlab.archlinux.org/archlinux/packaging/packages/quickshell.git && cd quickshell && git checkout ${pkgver}-${pkgrel%%.*} && sed -i 's/^pkgrel=.*/pkgrel=${rel}/' PKGBUILD && makepkg -si, then appdrawer restart (docs/install/arch.md, \"Quickshell built for another Qt\")."
}

check_quickshell_qt() {
    local versions runtime built fix
    versions=$(quickshell_qt_versions)
    [[ -n ${versions} ]] || return 0
    read -r runtime built <<< "${versions}"
    [[ ${runtime} != "${built}" ]] || return 0
    case ${DISTRO_FAMILY:-arch} in
        fedora) fix="Run sudo dnf upgrade --refresh; if it persists, wait for the repo rebuild of quickshell." ;;
        pikaos) fix="Run sudo apt update && sudo apt full-upgrade; if it persists, wait for the repo rebuild of quickshell." ;;
        *) fix=$(quickshell_rebuild_hint "${runtime}" "${built}") ||
            fix="Run sudo pacman -Syu; if it persists, wait for the repo rebuild or rebuild quickshell against your Qt (docs/install/arch.md, \"Quickshell built for another Qt\"). QS_DISABLE_CRASH_HANDLER=1 only hides the crash dialog; it does not fix the crash." ;;
    esac
    warn "Quickshell was built for Qt ${built}, your system has Qt ${runtime}; the app drawer may crash. ${fix}"
}

install_autostart() {
    check_services
    check_quickshell_qt
    (( WANT_MANGO )) && check_mango_autostart
    (( WANT_HYPR )) && check_hyprland_autostart
    install_update_timer
    write_install_marker
}

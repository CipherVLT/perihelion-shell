pragma Singleton

import Quickshell
import Quickshell.Io

// Icon name -> absolute file path.
//
// Qt's Image does NOT resolve freedesktop icon theme names: `source: "firefox"`
// fails with Image.Error even though the file is installed, and this Qt build
// has no theme-aware Image type (IconImage exists in
// libQt6QuickControls2Impl but exposes no fromTheme, and Quickshell's
// IconImage is only a thin Image wrapper). So we resolve names ourselves:
// icon-scan.sh lists candidate files, then we pick the best one per name.
//
// The icon theme picked in Perihelion Settings (gtk-icon-theme-name in
// ~/.config/gtk-3.0/settings.ini) wins, then the themes it inherits from,
// then hicolor, the loose/pixmaps files and Flatpak exports, and only then
// any other installed theme (for a name nothing above has).
//
// The scan runs at startup and on every open, but icon-scan.sh only walks
// when its stamp (theme chain, the set of Icon= names, folder mtimes)
// differs from the last one; otherwise it answers "@@unchanged" in ~15 ms
// and the map here is left alone. It only lists files for names a desktop
// entry asks for: ~500 lines instead of the ~130,000 paths (~9 MB) the old
// walk of every theme handed to this JS heap on each Super+A.
Singleton {
    id: root

    // Theme roots, handed to icon-scan.sh. HOME paths are built with
    // Quickshell.env("HOME") because plain QML strings do NOT interpolate
    // `${...}`: literal ${HOME} roots once made every user-directory icon
    // (Lutris art, user flatpak exports) resolve to nothing. Flatpak's
    // appstream store is not walked any more: it holds art for the whole
    // Flathub catalogue (~6,800 files), while an installed flatpak exports
    // its own icon into exports/share/icons.
    readonly property var roots: [
        "/usr/share/icons",
        (Quickshell.env("HOME") || "") + "/.local/share/icons",
        (Quickshell.env("HOME") || "") + "/.icons",
        "/var/lib/flatpak/exports/share/icons",
        (Quickshell.env("HOME") || "") + "/.local/share/flatpak/exports/share/icons"
    ]
    readonly property string pixmaps: "/usr/share/pixmaps"

    // icon-scan.sh next to this file, as a plain path.
    readonly property string scanScript: decodeURIComponent(
        Qt.resolvedUrl("icon-scan.sh").toString().replace(/^file:\/\//, ""))

    // The last scan's stamp; a scan that finds the same one changes nothing.
    property string stamp: ""

    property var best: ({})     // basename -> { path: ..., rank: ... }

    // The picked theme and the ones it inherits, best first (from the scan).
    property var themeChain: []

    // Icon roots whose next path segment is a theme name.
    readonly property var themeRoots: roots

    // The theme a path belongs to ("" when it is not under a theme root).
    function themeOf(path) {
        for (var i = 0; i < themeRoots.length; i++) {
            var r = themeRoots[i] + "/";
            if (path.indexOf(r) === 0) {
                var rest = path.substring(r.length);
                var slash = rest.indexOf("/");
                return slash > 0 ? rest.substring(0, slash) : "";
            }
        }
        return "";
    }
    property bool ready: false

    // Mirrors the scan process so a consumer can tell a finished walk from one
    // that is still running: a snapshot taken mid-scan would bake in empty
    // icon strings for apps whose art only exists in the fresh pass.
    property bool scanning: true

    // A lookup made now is guaranteed to see every icon on disk: the last
    // scan finished and no rescan is in flight.
    readonly property bool settled: ready && !scanning

    // Ask icon-scan.sh again so icons installed after startup resolve too
    // (called by AppModel.refresh() on every open). Cheap when nothing
    // changed: the script compares stamps and the map is kept as is.
    function rescan() {
        if (scan.running)
            return;
        scanning = true;
        scan.running = true;
    }

    // Rank candidates: the picked theme (and what it inherits) first, then
    // the closest-to-native-size icon. Higher is better.
    function rankOf(path, chain) {
        var theme = themeOf(path);
        if (theme !== "" && theme !== "hicolor") {
            var at = chain.indexOf(theme);
            if (at >= 0)
                return (chain.length - at) * 100000 + sizeRank(path);
            // Another installed theme: only for a name nothing else has.
            return sizeRank(path) - 50000;
        }
        return sizeRank(path);
    }

    // Size and format preference within one tier.
    function sizeRank(path) {
        var ext = path.substring(path.lastIndexOf(".") + 1).toLowerCase();

        var score = 0;

        // Scalable art stays crisp at any tile size.
        if (ext === "svg")
            score += 1000;

        // pixmaps have no size directory; trust them but rank below a real
        // theme hit at a sensible resolution.
        if (path.indexOf("/pixmaps/") !== -1)
            return 700 + score;

        var m = path.match(/\/(\d+)x(\d+)(?:@\d+x\d+)?\//);
        if (m) {
            var w = parseInt(m[1], 10);
            // Sweet spot is 96-192px: crisp for a ~44px tile, not wasteful.
            if (w >= 96 && w <= 192)
                score += 400;
            else if (w < 96)
                score += 200 + w;          // prefer bigger among the small
            else
                score += 400 - Math.min(300, (w - 192) / 4);
        } else {
            score += 300;
        }

        // One-color symbolic art is for status icons; an app tile wants
        // the full-color one.
        if (path.indexOf("/symbolic/") !== -1)
            score -= 900;

        return score;
    }

    function offer(map, chain, path) {
        var dot = path.lastIndexOf(".");
        if (dot <= 0)
            return;
        var name = path.substring(path.lastIndexOf("/") + 1, dot);
        if (name.length === 0)
            return;
        var rank = rankOf(path, chain);
        var cur = map[name];
        if (cur === undefined || rank > cur.rank) {
            map[name] = { "path": path, "rank": rank };
        }
    }

    // Public lookup. Returns "" when nothing matches so callers can fall back to
    // a text glyph rather than showing a broken image.
    function path(name) {
        if (!name)
            return "";
        if (name.indexOf("/") === 0)      // already an absolute path
            return name;
        var hit = best[name];
        return hit ? hit.path : "";
    }

    Process {
        id: scan
        // `sh icon-scan.sh STAMP PIXMAPS ROOT...`; roots that do not exist on
        // this machine are skipped by the script, which always exits 0.
        command: ["sh", root.scanScript, root.stamp, root.pixmaps].concat(root.roots)
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                var lines = String(this.text).split("\n");
                var chain = [];
                var map = null;
                var stamp = "";
                for (var i = 0; i < lines.length; i++) {
                    var l = lines[i].trim();
                    if (l.length === 0)
                        continue;
                    if (l.indexOf("@@theme ") === 0) {
                        chain.push(l.substring(8));
                    } else if (l.indexOf("@@stamp ") === 0) {
                        stamp = l.substring(8);
                    } else if (l === "@@unchanged") {
                        break;
                    } else {
                        if (map === null)
                            map = {};
                        root.offer(map, chain, l);
                    }
                }
                lines = null;
                if (stamp !== "" && stamp === root.stamp && map === null) {
                    // Nothing on disk moved: keep the map, allocate nothing.
                    Trace.log("icons scan unchanged");
                    root.scanning = false;
                    return;
                }
                // A fresh map each changed scan: winners from the previous
                // theme must not linger. The old map is dropped here and
                // collected now rather than at the engine's leisure, so the
                // daemon's heap does not keep two catalogues around.
                root.themeChain = chain;
                root.best = map || {};
                root.stamp = stamp;
                root.ready = true;
                root.scanning = false;
                gc();
                Trace.log("icons scan changed entries=" + Object.keys(root.best).length);
                console.log("ICONS ready entries=" + Object.keys(root.best).length + " theme=" + chain.join(">"));
            }
        }
    }
}

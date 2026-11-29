// Runs the app drawer's icon scan outside Quickshell: the same script
// (quickshell/appdrawer/icon-scan.sh) and the same ranking functions, taken
// from Icons.qml itself, so this tests what ships.
//
//   node tests/drawer-icons.js HOME [--stamp S] NAME...
//
// Prints "chain A>B", "stamp S", "unchanged" when the script said so, and
// the icon picked for each NAME. HOME is the home folder whose
// gtk-3.0/settings.ini names the theme, whose .icons / .local/share/icons
// are searched, and whose .local/share/applications holds the desktop
// entries (XDG_DATA_DIRS is pointed at HOME/share so the host's own entries
// stay out of it). PIXMAPS defaults to HOME/pixmaps.
"use strict";
const fs = require("fs");
const path = require("path");
const { execFileSync } = require("child_process");

const qml = fs.readFileSync(path.join(__dirname, "../quickshell/appdrawer/Icons.qml"), "utf8");

const script = path.join(__dirname, "../quickshell/appdrawer/icon-scan.sh");

function grabFn(name) {
    const start = qml.indexOf("function " + name + "(");
    if (start < 0) throw new Error("function " + name + " not found");
    let depth = 0, i = qml.indexOf("{", start);
    for (; i < qml.length; i++) {
        if (qml[i] === "{") depth++;
        else if (qml[i] === "}" && --depth === 0) break;
    }
    return qml.substring(start, i + 1);
}

const home = process.argv[2];
let args = process.argv.slice(3);
let stamp = "";
if (args[0] === "--stamp") { stamp = args[1]; args = args.slice(2); }
const names = args;
const root = {
    themeRoots: ["/usr/share/icons", home + "/.local/share/icons", home + "/.icons"],
};
const fns = ["themeOf", "rankOf", "sizeRank", "offer"].map(grabFn).join("\n");
const bound = new Function("root", fns + "\nreturn {themeOf, rankOf, sizeRank, offer};")(root);
Object.assign(root, bound);
// The QML functions call each other bare (themeOf(...)) inside the item.
globalThis.themeOf = bound.themeOf;
globalThis.sizeRank = bound.sizeRank;
globalThis.rankOf = bound.rankOf;
globalThis.themeRoots = root.themeRoots;

const out = execFileSync("sh", [script, stamp, home + "/pixmaps",
    "/usr/share/icons", home + "/.local/share/icons", home + "/.icons"],
    { env: { ...process.env, HOME: home, XDG_CONFIG_HOME: home + "/.config",
             XDG_DATA_HOME: home + "/.local/share", XDG_DATA_DIRS: home + "/share" },
      maxBuffer: 1 << 28 }).toString();

const chain = [];
const map = {};
let lines = 0;
for (const raw of out.split("\n")) {
    const l = raw.trim();
    if (l.startsWith("@@theme ")) chain.push(l.substring(8));
    else if (l.startsWith("@@stamp ")) console.log("stamp " + l.substring(8));
    else if (l === "@@unchanged") console.log("unchanged");
    else if (l.length > 0) { lines++; bound.offer(map, chain, l); }
}
console.log("chain " + chain.join(">"));
console.log("paths " + lines);
console.log("names " + Object.keys(map).sort().join(","));
for (const n of names) console.log(n + " " + (map[n] ? map[n].path : "(none)"));

// AppModel (quickshell/appdrawer/AppModel.qml) run outside Quickshell
// against stubbed DesktopEntries / Icons, using the functions from the QML
// file itself.
//
// - Catalogue items hold strings (and string lists) only. A QObject inside
//   them reaches the grid's model as a raw pointer, and Quickshell replaces
//   its DesktopEntry objects on every applications-folder rescan: the next
//   tile then wrapped a deleted object (both quickshell crash reports).
// - launch() acts on the entry DesktopEntries holds *now*, looked up by id.
// - Terminal apps start detached (Quickshell.execDetached), never as a
//   Process child of the drawer that would die with it.
// - A reload that finds the same catalogue keeps the same `apps` array, so
//   the grid's model is not reset and every tile rebuilt on each open (an
//   open runs load() three or more times); a real change assigns a new one.
//
//   node tests/drawer-catalogue.js
"use strict";
const fs = require("fs");
const path = require("path");
const qml = fs.readFileSync(path.join(__dirname, "../quickshell/appdrawer/AppModel.qml"), "utf8");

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

let entries = [];
let executed = [];
let detached = [];
function entry(id, name, icon) {
    return { id, name, icon, noDisplay: false, categories: ["Utility"], keywords: ["k"],
             runInTerminal: false, execString: id, execute() { executed.push(this); } };
}
let assigns = 0;
const scope = {
    Icons: { settled: true, path: (n) => (n ? "/icons/" + n + ".svg" : "") },
    Trace: { on: false, log() {} },
    DesktopEntries: {
        applications: { get values() { return entries; } },
        byId(id) { return entries.find((e) => e.id === id) || null; },
    },
    mainCats: ["Utility"],
    _apps: [], ready: false, catalogueSig: "",
    get apps() { return this._apps; },
    set apps(v) { assigns++; this._apps = v; },
    Quickshell: { execDetached(argv) { detached.push(argv); } },
    console: { log() {} },
};
scope.root = scope;
const names = ["mainCat", "load", "entryFor", "launch"];
const src = names.map(grabFn).join("\n") + "\nreturn {" + names.join(",") + "};";
// The QML functions use the singleton's properties bare; `with` stands in
// for the component scope.
const fns = new Function("scope", "with (scope) { " + src + " }")(scope);
Object.assign(scope, fns);

let fail = 0;
function check(label, got, want) {
    const ok = got === want;
    console.log((ok ? "ok    " : "FAIL  ") + label + (ok ? "" : ": got " + got + ", want " + want));
    if (!ok) fail = 1;
}

entries.push(entry("a", "Alpha", "alpha"), entry("b", "Beta", "beta"));
check("load succeeds", fns.load(true), true);
const plain = scope.apps.every((a) => Object.keys(a).every((k) => {
    const v = a[k];
    return v === null || typeof v !== "object" || (Array.isArray(v) && v.every((x) => typeof x === "string"));
}));
check("catalogue items hold no objects", plain, true);

// Quickshell rescans and replaces its entries; launching must use the new one.
const item = scope.apps[0];
entries = [entry("a", "Alpha", "alpha"), entry("b", "Beta", "beta")];
fns.launch(item);
check("launch uses the live entry", executed.length === 1 && executed[0] === entries[0], true);
entries = [entries[1]];
fns.launch(item);
check("launch of a removed app does nothing", executed.length, 1);

// A terminal app: foot, detached, with the entry's command.
const term = entry("t", "Top", "top");
term.runInTerminal = true;
term.execString = "htop";
entries = [term];
fns.launch({ id: "t", name: "Top" });
check("terminal app starts detached in foot",
      detached.length === 1 && detached[0].join(" ") === "foot -e sh -c htop" && executed.length === 1, true);

// Reloads: start over with a fresh catalogue.
entries = [entry("a", "Alpha", "alpha"), entry("b", "Beta", "beta")];
scope.ready = false; scope.catalogueSig = ""; assigns = 0;
check("first load assigns", fns.load(true) && assigns, 1);
const first = scope.apps;
entries[0] = entry("a", "Alpha", "alpha"); // Quickshell hands out new objects
fns.load(true); fns.load(true); fns.load(true);
check("same catalogue: no new array", assigns, 1);
check("same catalogue: same array", scope.apps === first, true);
entries[1] = entry("b", "Beta 2", "beta");
fns.load(true);
check("renamed app: new array", assigns, 2);
entries.push(entry("c", "Gamma", "gamma"));
fns.load(true);
check("new app: new array", assigns === 3 && scope.apps.length === 3, true);
process.exit(fail);

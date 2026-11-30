pragma Singleton

import QtQuick
import Quickshell

// Timing trace for the drawer, off unless the daemon was started with
// PERIHELION_DRAWER_TRACE=1 (tests/drawer-trace.sh does that). Every hook
// that feeds it checks `on` first, so a normal session pays one boolean
// read per tile and nothing per frame.
//
// Lines go to the Quickshell log as
//   TRACE <epoch ms> +<ms since the last open request> <event> key=value...
// so a run can be lined up against a request time taken outside the daemon
// (the cold path's process start) and read without a parser.
Singleton {
    id: root

    readonly property bool on: Quickshell.env("PERIHELION_DRAWER_TRACE") === "1"

    // Epoch ms of the last open request (0 before the first one).
    property double t0: 0

    function log(msg) {
        if (!root.on)
            return;
        var now = Date.now();
        console.log("TRACE " + now + " +" + (root.t0 > 0 ? now - root.t0 : 0) + " " + msg);
    }
}

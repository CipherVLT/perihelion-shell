//! Perihelion Settings > System > Bluetooth: the adapter (power, rfkill),
//! paired devices (connect, disconnect, trust, forget, battery) and nearby
//! ones (scan, pair).
//!
//! BlueZ does the work, through bluetoothctl, never through a shell with a
//! name or address in it; bluez.zig parses what comes back. Pairing runs
//! `bluetoothctl --agent NoInputNoOutput pair`, so the run brings its own
//! pairing agent (BlueZ refuses to bond without one), then marks the device
//! Trusted (so it may reconnect on its own) and connects it. Devices that
//! need a PIN or passkey typed in are not supported here yet.
//!
//! Cost: the page is built the first time it is shown. While it is on
//! screen one `bluetoothctl --agent off` reports BlueZ's changes (it
//! registers no agent of its own) and each burst becomes one refresh.
//! Scanning runs only when asked, for 30 s at most, and stops when the page
//! is left. When the page is hidden nothing runs and no timer is set (a
//! pairing already started is allowed to finish).

const std = @import("std");
const gtk = @import("welcome_gtk.zig");
const hg = @import("hypr_gtk.zig");
const hp = @import("hypr_pages.zig");
const bluez = @import("bluez.zig");

extern "c" fn g_subprocess_newv(argv: [*]const ?[*:0]const u8, flags: c_int, err: ?*?*anyopaque) ?*anyopaque;
extern "c" fn g_subprocess_communicate_async(sub: *anyopaque, stdin_buf: ?*anyopaque, cancellable: ?*anyopaque, callback: *const fn (?*anyopaque, *anyopaque, ?*anyopaque) callconv(.c) void, user_data: ?*anyopaque) void;
extern "c" fn g_subprocess_communicate_finish(sub: *anyopaque, result: *anyopaque, stdout_buf: ?*?*anyopaque, stderr_buf: ?*?*anyopaque, err: ?*?*anyopaque) c_int;
extern "c" fn g_subprocess_wait_async(sub: *anyopaque, cancellable: ?*anyopaque, callback: *const fn (?*anyopaque, *anyopaque, ?*anyopaque) callconv(.c) void, user_data: ?*anyopaque) void;
extern "c" fn g_subprocess_wait_finish(sub: *anyopaque, result: *anyopaque, err: ?*?*anyopaque) c_int;
extern "c" fn g_subprocess_get_if_exited(sub: *anyopaque) c_int;
extern "c" fn g_subprocess_get_exit_status(sub: *anyopaque) c_int;
extern "c" fn g_subprocess_get_stdout_pipe(sub: *anyopaque) ?*anyopaque;
extern "c" fn g_subprocess_force_exit(sub: *anyopaque) void;
extern "c" fn g_subprocess_send_signal(sub: *anyopaque, signal_num: c_int) void;
extern "c" fn g_input_stream_read_bytes_async(stream: *anyopaque, count: usize, io_priority: c_int, cancellable: ?*anyopaque, callback: *const fn (?*anyopaque, *anyopaque, ?*anyopaque) callconv(.c) void, user_data: ?*anyopaque) void;
extern "c" fn g_input_stream_read_bytes_finish(stream: *anyopaque, result: *anyopaque, err: ?*?*anyopaque) ?*anyopaque;
extern "c" fn g_cancellable_new() *anyopaque;
extern "c" fn g_cancellable_cancel(c: *anyopaque) void;
extern "c" fn g_error_free(err: *anyopaque) void;
extern "c" fn g_bytes_get_data(bytes: *anyopaque, size: *usize) ?[*]const u8;
extern "c" fn g_bytes_unref(bytes: *anyopaque) void;
extern "c" fn g_source_remove(id: c_uint) c_int;
extern "c" fn gtk_widget_set_visible(widget: *anyopaque, visible: c_int) void;
extern "c" fn gtk_widget_get_mapped(widget: *anyopaque) c_int;
extern "c" fn adw_expander_row_new() *anyopaque;
extern "c" fn adw_expander_row_set_subtitle(self: *anyopaque, subtitle: [*:0]const u8) void;
extern "c" fn adw_expander_row_add_suffix(self: *anyopaque, widget: *anyopaque) void;
extern "c" fn adw_expander_row_add_prefix(self: *anyopaque, widget: *anyopaque) void;
extern "c" fn adw_expander_row_add_row(self: *anyopaque, child: *anyopaque) void;
extern "c" fn adw_expander_row_get_expanded(self: *anyopaque) c_int;
extern "c" fn adw_expander_row_set_expanded(self: *anyopaque, expanded: c_int) void;
extern "c" fn adw_preferences_group_set_header_suffix(self: *anyopaque, suffix: ?*anyopaque) void;
extern "c" fn adw_alert_dialog_new(heading: ?[*:0]const u8, body: ?[*:0]const u8) *anyopaque;
extern "c" fn adw_alert_dialog_add_response(self: *anyopaque, id: [*:0]const u8, label: [*:0]const u8) void;
extern "c" fn adw_alert_dialog_set_response_appearance(self: *anyopaque, id: [*:0]const u8, appearance: c_int) void;
extern "c" fn adw_alert_dialog_set_default_response(self: *anyopaque, id: [*:0]const u8) void;
extern "c" fn adw_alert_dialog_set_close_response(self: *anyopaque, id: [*:0]const u8) void;

const SUBPROCESS_STDIN_PIPE: c_int = 1 << 0;
const SUBPROCESS_STDOUT_PIPE: c_int = 1 << 2;
const SUBPROCESS_STDOUT_SILENCE: c_int = 1 << 3;
const SUBPROCESS_STDERR_SILENCE: c_int = 1 << 5;
const SUBPROCESS_STDERR_MERGE: c_int = 1 << 6;
const ADW_RESPONSE_SUGGESTED: c_int = 1;
const ADW_RESPONSE_DESTRUCTIVE: c_int = 2;
const SIGTERM: c_int = 15;

/// How long one press of Scan looks for devices.
const SCAN_SECONDS = "30";

/// The Settings window, for dialogs (set by config_main).
pub var parent_window: ?*anyopaque = null;
/// Opens Sound > Bluetooth Audio (set by config_main).
pub var on_open_sound: ?*const fn () void = null;

// ---------------------------------------------------------------------
// Running bluetoothctl without blocking the window
// ---------------------------------------------------------------------

const Done = *const fn (ok: bool, out: []const u8) void;

fn onRunDone(source: ?*anyopaque, res: *anyopaque, user_data: ?*anyopaque) callconv(.c) void {
    const sub = source orelse return;
    var out_bytes: ?*anyopaque = null;
    const finished = g_subprocess_communicate_finish(sub, res, &out_bytes, null, null) != 0;
    var ok = false;
    if (finished and g_subprocess_get_if_exited(sub) != 0) ok = g_subprocess_get_exit_status(sub) == 0;
    var text: []const u8 = "";
    if (out_bytes) |b| {
        var size: usize = 0;
        if (g_bytes_get_data(b, &size)) |p| text = p[0..size];
    }
    if (user_data) |ud| {
        const done: Done = @ptrCast(@alignCast(ud));
        done(ok, text);
    }
    if (out_bytes) |b| g_bytes_unref(b);
    gtk.g_object_unref(sub);
}

/// Starts `argv` (null-terminated, no shell) and calls `done` on the GTK
/// thread when it has finished. False when it could not be started.
fn run(argv: []const ?[*:0]const u8, done: Done) bool {
    const sub = g_subprocess_newv(argv.ptr, SUBPROCESS_STDOUT_PIPE | SUBPROCESS_STDERR_MERGE, null) orelse return false;
    g_subprocess_communicate_async(sub, null, null, &onRunDone, @ptrCast(@constCast(done)));
    return true;
}

// ---------------------------------------------------------------------
// The event monitor: interactive bluetoothctl, its stdin held open and
// never written to. --agent off: it registers no pairing agent, so it never
// stands between BlueZ and the agent a pairing run brings.
// ---------------------------------------------------------------------

const MONITOR_ARGV = [_]?[*:0]const u8{ "bluetoothctl", "--agent", "off", null };

const Monitor = struct {
    sub: ?*anyopaque = null,
    stream: ?*anyopaque = null,
    cancel: ?*anyopaque = null,
    line: [512]u8 = undefined,
    line_len: usize = 0,
    retry_id: c_uint = 0,
    wanted: bool = false,

    fn start(m: *Monitor) void {
        m.wanted = true;
        if (m.sub != null) return;
        const sub = g_subprocess_newv(&MONITOR_ARGV, SUBPROCESS_STDIN_PIPE | SUBPROCESS_STDOUT_PIPE | SUBPROCESS_STDERR_MERGE, null) orelse {
            m.scheduleRetry();
            return;
        };
        m.sub = sub;
        m.stream = g_subprocess_get_stdout_pipe(sub);
        m.cancel = g_cancellable_new();
        m.line_len = 0;
        m.readMore();
    }

    fn readMore(m: *Monitor) void {
        const s = m.stream orelse return;
        g_input_stream_read_bytes_async(s, 4096, 0, m.cancel, &onMonitorRead, @ptrCast(m));
    }

    fn stop(m: *Monitor) void {
        m.wanted = false;
        if (m.retry_id != 0) {
            _ = g_source_remove(m.retry_id);
            m.retry_id = 0;
        }
        m.close();
    }

    fn close(m: *Monitor) void {
        if (m.cancel) |c| {
            g_cancellable_cancel(c);
            gtk.g_object_unref(c);
        }
        if (m.sub) |s| {
            g_subprocess_force_exit(s);
            gtk.g_object_unref(s);
        }
        m.cancel = null;
        m.sub = null;
        m.stream = null;
    }

    fn scheduleRetry(m: *Monitor) void {
        if (!m.wanted or m.retry_id != 0) return;
        // bluetoothd restarting ends bluetoothctl; try again.
        m.retry_id = gtk.g_timeout_add(2000, &onMonitorRetry, @ptrCast(m));
    }

    fn feed(m: *Monitor, data: []const u8) void {
        for (data) |c| {
            if (c == '\n') {
                onMonitorLine(m.line[0..m.line_len]);
                m.line_len = 0;
            } else if (m.line_len < m.line.len) {
                m.line[m.line_len] = c;
                m.line_len += 1;
            }
        }
    }
};

fn onMonitorRead(source: ?*anyopaque, res: *anyopaque, user_data: ?*anyopaque) callconv(.c) void {
    const m: *Monitor = @ptrCast(@alignCast(user_data.?));
    const stream = source orelse return;
    var err: ?*anyopaque = null;
    const bytes = g_input_stream_read_bytes_finish(stream, res, &err);
    if (err) |e| g_error_free(e);
    if (m.stream != stream) {
        if (bytes) |b| g_bytes_unref(b);
        return;
    }
    const b = bytes orelse {
        m.close();
        m.scheduleRetry();
        return;
    };
    var size: usize = 0;
    const p = g_bytes_get_data(b, &size);
    if (size == 0 or p == null) {
        g_bytes_unref(b);
        m.close();
        m.scheduleRetry();
        return;
    }
    m.feed(p.?[0..size]);
    g_bytes_unref(b);
    m.readMore();
}

fn onMonitorRetry(user_data: ?*anyopaque) callconv(.c) c_int {
    const m: *Monitor = @ptrCast(@alignCast(user_data.?));
    m.retry_id = 0;
    if (m.wanted) {
        m.start();
        scheduleRefresh();
    }
    return 0;
}

var g_monitor: Monitor = .{};

fn onMonitorLine(line: []const u8) void {
    if (bluez.parseEvent(line) != null) scheduleRefresh();
}

// ---------------------------------------------------------------------
// State
// ---------------------------------------------------------------------

var g_page: ?*gtk.GtkBox = null;
var g_built = false;
var g_message: ?*gtk.GtkLabel = null;

var g_snap: bluez.Snapshot = .{};
var g_have_snap = false;
var g_refresh_busy = false;
var g_refresh_again = false;
var g_refresh_timer: c_uint = 0;

/// One action at a time: the device it is about ("" for the adapter).
const Op = enum { none, pair, trust_after_pair, connect_after_pair, connect, disconnect, trust, untrust, remove, power, unblock };
var g_op: Op = .none;
var g_op_addr: bluez.Str(bluez.ADDR_LEN) = .{};
var g_op_name: bluez.Str(96) = .{};
var g_settle_timer: c_uint = 0;

/// "Forget and re-pair": the device to pair again as soon as a scan finds
/// it (it was just removed).
var g_repair_addr: bluez.Str(bluez.ADDR_LEN) = .{};

var g_scan_sub: ?*anyopaque = null;

// Widgets
var g_power_row: ?*gtk.AdwActionRow = null;
var g_power_switch: ?*gtk.GtkSwitch = null;
var g_unblock_btn: ?*gtk.GtkButton = null;
var g_paired_list: ?*gtk.GtkListBox = null;
var g_nearby_list: ?*gtk.GtkListBox = null;
var g_scan_btn: ?*gtk.GtkButton = null;
var g_updating = false;

/// The lists as last drawn, so they are rebuilt only when something shown
/// in them changed.
var g_paired_sig: u64 = 1;
var g_nearby_sig: u64 = 1;
/// Row tag -> address, for the lists as drawn.
var g_row_addr: [bluez.MAX_DEVICES]bluez.Str(bluez.ADDR_LEN) = undefined;
var g_row_count: usize = 0;
/// Paired rows the user had opened, kept open across a rebuild.
var g_expander: [bluez.MAX_DEVICES]?*anyopaque = @splat(null);
var g_expander_addr: [bluez.MAX_DEVICES]bluez.Str(bluez.ADDR_LEN) = undefined;
var g_expander_n: usize = 0;

fn setVisible(widget: ?*anyopaque, on: bool) void {
    if (widget) |w| gtk_widget_set_visible(w, if (on) 1 else 0);
}

fn setSensitive(widget: ?*anyopaque, on: bool) void {
    if (widget) |w| gtk.gtk_widget_set_sensitive(w, if (on) 1 else 0);
}

fn setMessage(text: []const u8) void {
    const label = g_message orelse return;
    var buf: [600]u8 = undefined;
    const n = @min(text.len, buf.len - 1);
    @memcpy(buf[0..n], text[0..n]);
    buf[n] = 0;
    gtk.gtk_label_set_text(label, buf[0..n :0].ptr);
    setVisible(@ptrCast(label), n > 0);
}

fn setMessageFmt(comptime fmt: []const u8, args: anytype) void {
    var buf: [600]u8 = undefined;
    setMessage(std.fmt.bufPrint(&buf, fmt, args) catch return);
}

/// Pango markup: row titles and subtitles are markup, and device names
/// come from the devices themselves.
fn markupZ(s: []const u8, buf: []u8) [*:0]const u8 {
    var n: usize = 0;
    for (s) |c| {
        const rep: []const u8 = switch (c) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            else => "",
        };
        if (rep.len == 0) {
            if (n + 1 >= buf.len) break;
            buf[n] = c;
            n += 1;
            continue;
        }
        if (n + rep.len >= buf.len) break;
        @memcpy(buf[n .. n + rep.len], rep);
        n += rep.len;
    }
    buf[n] = 0;
    return buf[0..n :0].ptr;
}

fn pageShown() bool {
    const page = g_page orelse return false;
    return gtk_widget_get_mapped(@ptrCast(page)) != 0;
}

fn nameOf(d: *const bluez.Device, buf: []u8) []const u8 {
    const n = d.displayName();
    if (n.len > 0) return n;
    return std.fmt.bufPrint(buf, "Unnamed device ({s})", .{d.address.get()}) catch "Unnamed device";
}

fn busy() bool {
    return g_op != .none;
}

// ---------------------------------------------------------------------
// Refreshing
// ---------------------------------------------------------------------

const REFRESH_ARGV = [_]?[*:0]const u8{ "/bin/sh", "-c", bluez.REFRESH_SCRIPT, null };

fn scheduleRefresh() void {
    if (g_refresh_timer != 0) return;
    // A device appearing or connecting brings a burst of changes.
    g_refresh_timer = gtk.g_timeout_add(250, &onRefreshTimer, null);
}

fn onRefreshTimer(_: ?*anyopaque) callconv(.c) c_int {
    g_refresh_timer = 0;
    refresh();
    return 0;
}

fn refresh() void {
    if (!pageShown()) return;
    if (g_refresh_busy) {
        g_refresh_again = true;
        return;
    }
    g_refresh_busy = true;
    if (!run(&REFRESH_ARGV, onRefreshDone)) {
        g_refresh_busy = false;
        setMessage("The page could not ask BlueZ (/bin/sh could not be started).");
    }
}

fn onRefreshDone(_: bool, out: []const u8) void {
    g_refresh_busy = false;
    bluez.parseAll(out, &g_snap);
    g_have_snap = true;
    render();
    repairIfFound();
    if (g_refresh_again) {
        g_refresh_again = false;
        scheduleRefresh();
    }
}

fn onShownChanged() void {
    if (pageShown()) {
        g_monitor.start();
        refresh();
    } else {
        g_monitor.stop();
        stopScan();
        if (g_refresh_timer != 0) {
            _ = g_source_remove(g_refresh_timer);
            g_refresh_timer = 0;
        }
    }
}

fn onMap(_: *anyopaque, _: ?*anyopaque) callconv(.c) void {
    if (!g_built) buildContent();
    onShownChanged();
}

fn onUnmap(_: *anyopaque, _: ?*anyopaque) callconv(.c) void {
    onShownChanged();
}

// ---------------------------------------------------------------------
// Scanning: `bluetoothctl --timeout 30 scan on` keeps discovery on for
// as long as it runs; BlueZ ends a client's discovery when it exits.
// ---------------------------------------------------------------------

const SCAN_ARGV = [_]?[*:0]const u8{ "bluetoothctl", "--timeout", SCAN_SECONDS, "scan", "on", null };

fn startScan() void {
    if (g_scan_sub != null or !pageShown()) return;
    const sub = g_subprocess_newv(&SCAN_ARGV, SUBPROCESS_STDOUT_SILENCE | SUBPROCESS_STDERR_SILENCE, null) orelse {
        setMessage("bluetoothctl could not be started. It comes with BlueZ (bluez-utils).");
        return;
    };
    g_scan_sub = sub;
    g_subprocess_wait_async(sub, null, &onScanExited, null);
    renderScan();
}

fn stopScan() void {
    if (g_scan_sub) |s| g_subprocess_send_signal(s, SIGTERM);
}

fn onScanExited(source: ?*anyopaque, res: *anyopaque, _: ?*anyopaque) callconv(.c) void {
    const sub = source orelse return;
    _ = g_subprocess_wait_finish(sub, res, null);
    gtk.g_object_unref(sub);
    if (g_scan_sub == sub) g_scan_sub = null;
    if (g_repair_addr.len > 0 and g_op == .none) {
        setMessage("The device did not show up. Put it in pairing mode and press Scan; it is paired again as soon as it is found.");
    }
    renderScan();
    scheduleRefresh();
}

fn onScanClicked(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (g_scan_sub != null) stopScan() else startScan();
}

fn renderScan() void {
    const btn = g_scan_btn orelse return;
    const scanning = g_scan_sub != null;
    gtk.gtk_button_set_label(btn, if (scanning) "Stop" else "Scan");
    const usable = g_snap.adapter.present and g_snap.adapter.powered;
    setSensitive(@ptrCast(btn), scanning or (usable and !busy()));
}

// ---------------------------------------------------------------------
// Actions
// ---------------------------------------------------------------------

fn addrZ(buf: *[bluez.ADDR_LEN + 1]u8, addr: []const u8) ?[*:0]const u8 {
    if (!bluez.validAddress(addr)) return null;
    @memcpy(buf[0..bluez.ADDR_LEN], addr);
    buf[bluez.ADDR_LEN] = 0;
    return @ptrCast(buf);
}

/// Starts `bluetoothctl [pre...] VERB ADDR` for the device the current
/// operation is about.
fn runOnDevice(op: Op, pre: []const ?[*:0]const u8, verb: [*:0]const u8, done: Done) bool {
    var ab: [bluez.ADDR_LEN + 1]u8 = undefined;
    const a = addrZ(&ab, g_op_addr.get()) orelse return false;
    var argv: [10]?[*:0]const u8 = undefined;
    argv[0] = "bluetoothctl";
    var n: usize = 1;
    for (pre) |p| {
        argv[n] = p;
        n += 1;
    }
    argv[n] = verb;
    argv[n + 1] = a;
    argv[n + 2] = null;
    g_op = op;
    if (!run(argv[0 .. n + 3], done)) {
        g_op = .none;
        setMessage("bluetoothctl could not be started. It comes with BlueZ (bluez-utils).");
        return false;
    }
    render();
    return true;
}

fn beginOn(addr: []const u8) bool {
    if (busy() or !bluez.validAddress(addr)) return false;
    g_op_addr.set(addr);
    var nb: [64]u8 = undefined;
    if (g_snap.find(addr)) |d| g_op_name.set(nameOf(d, &nb)) else g_op_name.set(addr);
    return true;
}

fn finish() void {
    g_op = .none;
    render();
    scheduleRefresh();
}

// Pair -> trust -> connect -------------------------------------------

fn pair(addr: []const u8) void {
    if (!beginOn(addr)) return;
    // Discovery competes with pairing for the radio on many adapters.
    stopScan();
    setMessageFmt("Pairing with {s}\u{2026} Accept on the device if it asks.", .{g_op_name.get()});
    _ = runOnDevice(.pair, &.{ "--agent", "NoInputNoOutput", "--timeout", "60" }, "pair", onPairDone);
}

fn onPairDone(ok: bool, out: []const u8) void {
    const r = bluez.parseResult(out, ok);
    if (r.ok or r.already) {
        // bluetoothctl can exit a moment before BlueZ has stored the bond.
        g_op = .trust_after_pair;
        g_settle_timer = gtk.g_timeout_add(700, &onSettled, null);
        return;
    }
    const why = r.reason;
    finish();
    failure(.pair, why.get());
}

fn onSettled(_: ?*anyopaque) callconv(.c) c_int {
    g_settle_timer = 0;
    if (!runOnDevice(.trust_after_pair, &.{}, "trust", onPairTrusted)) finish();
    return 0;
}

fn onPairTrusted(_: bool, _: []const u8) void {
    // Trust failing is not worth stopping for: the device is paired.
    setMessageFmt("Paired with {s}. Connecting\u{2026}", .{g_op_name.get()});
    if (!runOnDevice(.connect_after_pair, &.{ "--timeout", "20" }, "connect", onConnectDone)) finish();
}

fn onConnectDone(ok: bool, out: []const u8) void {
    const r = bluez.parseResult(out, ok);
    const was = g_op;
    const why = r.reason;
    finish();
    if (r.ok) {
        setMessageFmt("{s} is connected.", .{g_op_name.get()});
    } else {
        failure(if (was == .connect_after_pair) .pair else .connect, why.get());
    }
}

fn connect(addr: []const u8) void {
    if (!beginOn(addr)) return;
    setMessageFmt("Connecting to {s}\u{2026}", .{g_op_name.get()});
    _ = runOnDevice(.connect, &.{ "--timeout", "20" }, "connect", onConnectDone);
}

fn disconnect(addr: []const u8) void {
    if (!beginOn(addr)) return;
    setMessage("");
    _ = runOnDevice(.disconnect, &.{}, "disconnect", onSimpleDone);
}

fn setTrust(addr: []const u8, on: bool) void {
    if (!beginOn(addr)) return;
    _ = runOnDevice(if (on) .trust else .untrust, &.{}, if (on) "trust" else "untrust", onSimpleDone);
}

fn onSimpleDone(ok: bool, out: []const u8) void {
    const r = bluez.parseResult(out, ok);
    const why = r.reason;
    finish();
    if (!r.ok) {
        const words = bluez.reasonText(why.get());
        if (words.len > 0) setMessage(words) else setMessageFmt("That did not work. Bluetooth said: {s}", .{why.get()});
    }
}

// Forget ----------------------------------------------------------------

fn forget(addr: []const u8, then_repair: bool) void {
    if (!beginOn(addr)) return;
    if (then_repair) g_repair_addr.set(addr) else g_repair_addr.len = 0;
    _ = runOnDevice(.remove, &.{}, "remove", onRemoved);
}

fn onRemoved(ok: bool, out: []const u8) void {
    const r = bluez.parseResult(out, ok);
    const why = r.reason;
    finish();
    if (!r.ok) {
        g_repair_addr.len = 0;
        setMessageFmt("Could not forget {s}. Bluetooth said: {s}", .{ g_op_name.get(), why.get() });
        return;
    }
    if (g_repair_addr.len > 0) {
        setMessageFmt("Forgot {s}. Put it in pairing mode now; it is paired again as soon as it shows up.", .{g_op_name.get()});
        startScan();
    } else {
        setMessageFmt("Forgot {s}.", .{g_op_name.get()});
    }
}

/// After "Forget and re-pair": pairs the device once a scan has found it.
fn repairIfFound() void {
    if (g_repair_addr.len == 0 or busy()) return;
    const d = g_snap.find(g_repair_addr.get()) orelse return;
    if (d.paired) {
        g_repair_addr.len = 0;
        return;
    }
    const a = g_repair_addr;
    g_repair_addr.len = 0;
    pair(a.get());
}

fn onForgetResponse(_: *anyopaque, response: [*:0]const u8, user_data: ?*anyopaque) callconv(.c) void {
    if (!std.mem.eql(u8, std.mem.span(response), "forget")) return;
    const tag = @intFromPtr(user_data) -% 1;
    if (tag >= g_row_count) return;
    forget(g_row_addr[tag].get(), false);
}

fn confirmForget(tag: usize) void {
    if (tag >= g_row_count) return;
    var nb: [64]u8 = undefined;
    const d = g_snap.find(g_row_addr[tag].get()) orelse return;
    var hb: [200]u8 = undefined;
    const heading = std.fmt.bufPrintSentinel(&hb, "Forget {s}?", .{nameOf(d, &nb)}, 0) catch return;
    const dialog = adw_alert_dialog_new(heading.ptr, "It has to be paired again, in pairing mode, before it can connect to this computer.");
    adw_alert_dialog_add_response(dialog, "cancel", "Cancel");
    adw_alert_dialog_add_response(dialog, "forget", "Forget");
    adw_alert_dialog_set_response_appearance(dialog, "forget", ADW_RESPONSE_DESTRUCTIVE);
    adw_alert_dialog_set_default_response(dialog, "cancel");
    adw_alert_dialog_set_close_response(dialog, "cancel");
    _ = gtk.g_signal_connect_data(dialog, "response", @ptrCast(&onForgetResponse), @ptrFromInt(tag + 1), null, 0);
    if (parent_window) |w| hg.adw_dialog_present(@ptrCast(dialog), w);
}

// A failed pair or connect ----------------------------------------------

const Failure = enum { pair, connect };
var g_failed_addr: bluez.Str(bluez.ADDR_LEN) = .{};

fn onFailureResponse(_: *anyopaque, response: [*:0]const u8, _: ?*anyopaque) callconv(.c) void {
    if (!std.mem.eql(u8, std.mem.span(response), "repair")) return;
    const addr = g_failed_addr;
    const d = g_snap.find(addr.get());
    if (d != null and (d.?.paired or d.?.bonded)) {
        forget(addr.get(), true);
    } else {
        // Never bonded: nothing to forget, just try again.
        pair(addr.get());
    }
}

/// Says what went wrong, with "Forget and re-pair" as the way out: a
/// device reset or paired elsewhere no longer accepts the keys stored here.
fn failure(kind: Failure, reason: []const u8) void {
    g_failed_addr = g_op_addr;
    setMessage("");
    var hb: [200]u8 = undefined;
    const heading = std.fmt.bufPrintSentinel(&hb, "{s} {s}", .{
        if (kind == .pair) "Could not pair with" else "Could not connect to",
        g_op_name.get(),
    }, 0) catch return;
    var bb: [700]u8 = undefined;
    const words = bluez.reasonText(reason);
    const body = std.fmt.bufPrintSentinel(&bb, "{s}{s}Bluetooth said: {s}\n\nDevices that need a PIN or passkey typed in (some keyboards) can't be paired here yet; pair those with bluetoothctl in a terminal.", .{
        words, if (words.len > 0) "\n\n" else "", reason,
    }, 0) catch return;
    const dialog = adw_alert_dialog_new(heading.ptr, body.ptr);
    adw_alert_dialog_add_response(dialog, "close", "Close");
    adw_alert_dialog_add_response(dialog, "repair", "Forget and Re-pair");
    adw_alert_dialog_set_response_appearance(dialog, "repair", ADW_RESPONSE_SUGGESTED);
    adw_alert_dialog_set_default_response(dialog, "repair");
    adw_alert_dialog_set_close_response(dialog, "close");
    _ = gtk.g_signal_connect_data(dialog, "response", @ptrCast(&onFailureResponse), null, null, 0);
    if (parent_window) |w| hg.adw_dialog_present(@ptrCast(dialog), w);
}

// The adapter -----------------------------------------------------------

const POWER_ON = [_]?[*:0]const u8{ "bluetoothctl", "power", "on", null };
const POWER_OFF = [_]?[*:0]const u8{ "bluetoothctl", "power", "off", null };
const UNBLOCK = [_]?[*:0]const u8{ "rfkill", "unblock", "bluetooth", null };

fn onPowerToggled(sw: *gtk.GtkSwitch, _: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    if (g_updating or busy()) return;
    const on = gtk.gtk_switch_get_active(sw) != 0;
    if (on == g_snap.adapter.powered) return;
    g_op = .power;
    g_op_addr.len = 0;
    if (!on) stopScan();
    if (!run(if (on) &POWER_ON else &POWER_OFF, onPowerDone)) {
        g_op = .none;
        setMessage("bluetoothctl could not be started. It comes with BlueZ (bluez-utils).");
    }
    render();
}

fn onPowerDone(ok: bool, out: []const u8) void {
    const r = bluez.parseResult(out, ok);
    const why = r.reason;
    finish();
    if (!r.ok) {
        const words = bluez.reasonText(why.get());
        if (words.len > 0) setMessage(words) else setMessageFmt("Could not switch Bluetooth. It said: {s}", .{why.get()});
    }
}

fn onUnblockClicked(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (busy()) return;
    g_op = .unblock;
    if (!run(&UNBLOCK, onUnblockDone)) {
        g_op = .none;
        setMessage("rfkill could not be started (util-linux).");
    }
    render();
}

fn onUnblockDone(ok: bool, out: []const u8) void {
    finish();
    if (!ok) {
        const t = std.mem.trim(u8, out, " \t\r\n");
        setMessageFmt("Could not unblock Bluetooth{s}{s}", .{ if (t.len > 0) ": " else ".", t });
    }
}

// Row buttons -------------------------------------------------------------

fn tagAddr(user_data: ?*anyopaque) ?[]const u8 {
    const tag = @intFromPtr(user_data) -% 1;
    if (tag >= g_row_count) return null;
    return g_row_addr[tag].get();
}

fn onConnectClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    const a = tagAddr(user_data) orelse return;
    const d = g_snap.find(a) orelse return;
    if (d.connected) disconnect(a) else connect(a);
}

fn onPairClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    const a = tagAddr(user_data) orelse return;
    pair(a);
}

fn onTrustToggled(row: *hg.AdwSwitchRow, _: ?*anyopaque, user_data: ?*anyopaque) callconv(.c) void {
    if (g_updating) return;
    const a = tagAddr(user_data) orelse return;
    setTrust(a, hg.adw_switch_row_get_active(row) != 0);
}

fn onForgetClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    confirmForget(@intFromPtr(user_data) -% 1);
}

fn onSoundClicked(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (on_open_sound) |f| f();
}

// ---------------------------------------------------------------------
// Drawing
// ---------------------------------------------------------------------

fn renderAdapter() void {
    const row = g_power_row orelse return;
    const a = &g_snap.adapter;
    const rf = g_snap.rfkill;
    var sb: [200]u8 = undefined;
    var connected: usize = 0;
    for (g_snap.list()) |*d| {
        if (d.connected) connected += 1;
    }
    const sub: []const u8 = if (!g_snap.ok)
        "Asking BlueZ\u{2026}"
    else if (!a.present and rf.hard)
        "Turned off by a hardware switch or the firmware"
    else if (!a.present and rf.soft)
        "Blocked in software (airplane mode or rfkill)"
    else if (!a.present)
        "No Bluetooth adapter found. Desktops often have none, and a headset's USB receiver (Logitech LIGHTSPEED) is not one: use the receiver mode or add an adapter. Has one? systemctl status bluetooth"
    else if (rf.hard)
        "Turned off by a hardware switch or the firmware"
    else if (rf.soft or a.power_state == .off_blocked)
        "Blocked in software (airplane mode or rfkill)"
    else if (a.power_state == .turning_on)
        "Turning on\u{2026}"
    else if (a.power_state == .turning_off)
        "Turning off\u{2026}"
    else if (!a.powered)
        "Off"
    else
        onSummary(&sb, connected, a.discovering);
    var zb: [220]u8 = undefined;
    gtk.adw_action_row_set_subtitle(row, hp.zCopy(sub, &zb));

    const blocked_soft = rf.soft or a.power_state == .off_blocked;
    setVisible(@ptrCast(g_unblock_btn), blocked_soft and !rf.hard);
    setSensitive(@ptrCast(g_unblock_btn), !busy());
    if (g_power_switch) |sw| {
        g_updating = true;
        gtk.gtk_switch_set_active(sw, if (a.powered) 1 else 0);
        g_updating = false;
        setVisible(@ptrCast(sw), a.present);
        setSensitive(@ptrCast(sw), a.present and !rf.hard and !blocked_soft and !busy());
    }
}

fn onSummary(buf: []u8, connected: usize, scanning: bool) []const u8 {
    const scan: []const u8 = if (scanning) " \u{00b7} scanning" else "";
    if (connected == 0) return std.fmt.bufPrint(buf, "On \u{00b7} no device connected{s}", .{scan}) catch "On";
    if (connected == 1) return std.fmt.bufPrint(buf, "On \u{00b7} 1 device connected{s}", .{scan}) catch "On";
    return std.fmt.bufPrint(buf, "On \u{00b7} {d} devices connected{s}", .{ connected, scan }) catch "On";
}

fn hashStr(h: *std.hash.Wyhash, s: []const u8) void {
    h.update(s);
    h.update(&.{0});
}

/// What the lists show, hashed: they are rebuilt only when it changes.
fn listSig(paired: bool) u64 {
    var h = std.hash.Wyhash.init(if (paired) 1 else 2);
    for (g_snap.list()) |*d| {
        if (d.paired != paired) continue;
        hashStr(&h, d.address.get());
        hashStr(&h, d.name.get());
        hashStr(&h, d.icon.get());
        h.update(&.{ @intFromBool(d.connected), @intFromBool(d.trusted), d.battery orelse 255 });
    }
    // Buttons are insensitive while an action runs; the device the action
    // is about shows it.
    h.update(&.{ @backingInt(g_op), @intFromBool(g_snap.adapter.powered) });
    hashStr(&h, g_op_addr.get());
    return h.final();
}

fn deviceIcon(d: *const bluez.Device, buf: []u8) [*:0]const u8 {
    const icon = d.icon.get();
    if (icon.len == 0) return "bluetooth-symbolic";
    return std.fmt.bufPrintSentinel(buf, "{s}-symbolic", .{icon}, 0) catch "bluetooth-symbolic";
}

fn rememberExpanded() void {
    // Which paired rows are open, by address.
    var open: [bluez.MAX_DEVICES]bluez.Str(bluez.ADDR_LEN) = undefined;
    var n: usize = 0;
    for (g_expander[0..g_expander_n], 0..) |e, i| {
        if (e) |row| if (adw_expander_row_get_expanded(row) != 0) {
            open[n] = g_expander_addr[i];
            n += 1;
        };
    }
    g_expander_n = n;
    for (0..n) |i| {
        g_expander_addr[i] = open[i];
        g_expander[i] = null;
    }
}

fn wasExpanded(addr: []const u8) bool {
    for (g_expander_addr[0..g_expander_n]) |*a| if (std.mem.eql(u8, a.get(), addr)) return true;
    return false;
}

fn emptyRow(list: *gtk.GtkListBox, title: [:0]const u8, subtitle: [:0]const u8) void {
    const row = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(row), title);
    if (subtitle.len > 0) gtk.adw_action_row_set_subtitle(row, subtitle);
    gtk.gtk_list_box_append(list, @ptrCast(row));
}

fn addRowTag(addr: []const u8) usize {
    const tag = g_row_count;
    if (tag < g_row_addr.len) {
        g_row_addr[tag].set(addr);
        g_row_count += 1;
    }
    return tag;
}

fn renderLists() void {
    const plist = g_paired_list orelse return;
    const nlist = g_nearby_list orelse return;
    const psig = listSig(true);
    const nsig = listSig(false);
    if (psig == g_paired_sig and nsig == g_nearby_sig) return;
    g_paired_sig = psig;
    g_nearby_sig = nsig;

    rememberExpanded();
    gtk.gtk_list_box_remove_all(plist);
    gtk.gtk_list_box_remove_all(nlist);
    g_row_count = 0;
    var open_n: usize = 0;
    var open_addr: [bluez.MAX_DEVICES]bluez.Str(bluez.ADDR_LEN) = undefined;

    var idx: [bluez.MAX_DEVICES]usize = undefined;
    const n = bluez.order(&g_snap, &idx);
    var paired_n: usize = 0;
    var nearby_n: usize = 0;
    const powered = g_snap.adapter.powered;
    for (idx[0..n]) |i| {
        const d = &g_snap.devices[i];
        const tag = addRowTag(d.address.get());
        const tag_ptr: ?*anyopaque = @ptrFromInt(tag + 1);
        const this_op = busy() and std.mem.eql(u8, g_op_addr.get(), d.address.get());
        var nb: [96]u8 = undefined;
        var tb: [256]u8 = undefined;
        var ib: [64]u8 = undefined;
        if (d.paired) {
            paired_n += 1;
            const row = adw_expander_row_new();
            gtk.adw_preferences_row_set_title(@ptrCast(row), markupZ(nameOf(d, &nb), &tb));
            var sb: [160]u8 = undefined;
            var battery: [24]u8 = undefined;
            const batt: []const u8 = if (d.battery) |b| std.fmt.bufPrint(&battery, " \u{00b7} Battery {d}%", .{b}) catch "" else "";
            const state: []const u8 = if (this_op) switch (g_op) {
                .connect, .connect_after_pair => "Connecting\u{2026}",
                .disconnect => "Disconnecting\u{2026}",
                .pair, .trust_after_pair => "Pairing\u{2026}",
                .remove => "Forgetting\u{2026}",
                else => "Working\u{2026}",
            } else if (d.connected) "Connected" else "Not connected";
            const sub = std.fmt.bufPrintSentinel(&sb, "{s}{s}{s}", .{
                state, batt, if (d.trusted) "" else " \u{00b7} Not trusted",
            }, 0) catch "";
            adw_expander_row_set_subtitle(row, sub.ptr);
            adw_expander_row_add_prefix(row, @ptrCast(gtk.gtk_image_new_from_icon_name(deviceIcon(d, &ib))));

            const btn = gtk.gtk_button_new_with_label(if (d.connected) "Disconnect" else "Connect");
            gtk.gtk_widget_set_valign(@ptrCast(btn), gtk.ALIGN_CENTER);
            setSensitive(@ptrCast(btn), powered and !busy());
            _ = gtk.g_signal_connect_data(@ptrCast(btn), "clicked", @ptrCast(&onConnectClicked), tag_ptr, null, 0);
            adw_expander_row_add_suffix(row, @ptrCast(btn));

            const trust = hg.adw_switch_row_new();
            gtk.adw_preferences_row_set_title(@ptrCast(trust), "Trusted");
            gtk.adw_action_row_set_subtitle(@ptrCast(trust), "Lets it connect to this computer by itself, without asking");
            g_updating = true;
            hg.adw_switch_row_set_active(trust, if (d.trusted) 1 else 0);
            g_updating = false;
            setSensitive(@ptrCast(trust), !busy());
            _ = gtk.g_signal_connect_data(@ptrCast(trust), "notify::active", @ptrCast(&onTrustToggled), tag_ptr, null, 0);
            adw_expander_row_add_row(row, @ptrCast(trust));

            if (d.isAudio()) {
                const snd = gtk.adw_action_row_new();
                gtk.adw_preferences_row_set_title(@ptrCast(snd), "Sound");
                gtk.adw_action_row_set_subtitle(snd, "Profile, codec and volume are in Sound \u{203a} Bluetooth Audio");
                const open = gtk.gtk_button_new_with_label("Open Sound");
                gtk.gtk_widget_set_valign(@ptrCast(open), gtk.ALIGN_CENTER);
                _ = gtk.g_signal_connect_data(@ptrCast(open), "clicked", @ptrCast(&onSoundClicked), null, null, 0);
                gtk.adw_action_row_add_suffix(snd, @ptrCast(open));
                adw_expander_row_add_row(row, @ptrCast(snd));
            }

            const fr = gtk.adw_action_row_new();
            gtk.adw_preferences_row_set_title(@ptrCast(fr), "Forget this device");
            gtk.adw_action_row_set_subtitle(fr, "Removes the pairing; it has to be paired again to connect");
            const fb = gtk.gtk_button_new_with_label("Forget");
            gtk.gtk_widget_set_valign(@ptrCast(fb), gtk.ALIGN_CENTER);
            gtk.gtk_widget_add_css_class(@ptrCast(fb), "destructive-action");
            setSensitive(@ptrCast(fb), !busy());
            _ = gtk.g_signal_connect_data(@ptrCast(fb), "clicked", @ptrCast(&onForgetClicked), tag_ptr, null, 0);
            gtk.adw_action_row_add_suffix(fr, @ptrCast(fb));
            adw_expander_row_add_row(row, @ptrCast(fr));

            if (wasExpanded(d.address.get())) adw_expander_row_set_expanded(row, 1);
            if (open_n < open_addr.len) {
                g_expander[open_n] = row;
                open_addr[open_n] = d.address;
                open_n += 1;
            }
            gtk.gtk_list_box_append(plist, row);
        } else {
            nearby_n += 1;
            const row = gtk.adw_action_row_new();
            gtk.adw_preferences_row_set_title(@ptrCast(row), markupZ(nameOf(d, &nb), &tb));
            var ab: [bluez.ADDR_LEN + 1]u8 = undefined;
            if (d.displayName().len > 0) gtk.adw_action_row_set_subtitle(row, addrZ(&ab, d.address.get()) orelse "");
            gtk.adw_action_row_add_prefix(row, @ptrCast(gtk.gtk_image_new_from_icon_name(deviceIcon(d, &ib))));
            const btn = gtk.gtk_button_new_with_label(if (this_op) "Pairing\u{2026}" else "Pair");
            gtk.gtk_widget_set_valign(@ptrCast(btn), gtk.ALIGN_CENTER);
            if (!busy()) gtk.gtk_widget_add_css_class(@ptrCast(btn), "suggested-action");
            setSensitive(@ptrCast(btn), powered and !busy());
            _ = gtk.g_signal_connect_data(@ptrCast(btn), "clicked", @ptrCast(&onPairClicked), tag_ptr, null, 0);
            gtk.adw_action_row_add_suffix(row, @ptrCast(btn));
            gtk.gtk_list_box_append(nlist, @ptrCast(row));
        }
    }
    g_expander_n = open_n;
    for (0..open_n) |i| g_expander_addr[i] = open_addr[i];
    if (paired_n == 0) emptyRow(plist, "No paired devices", "Devices you pair here are listed with their connection and battery.");
    if (nearby_n == 0) emptyRow(nlist, if (g_scan_sub != null) "Looking for devices\u{2026}" else "No devices found yet", "Put the device in pairing mode, then press Scan.");
}

fn render() void {
    if (!g_built) return;
    renderAdapter();
    renderLists();
    renderScan();
}

// ---------------------------------------------------------------------
// Building
// ---------------------------------------------------------------------

fn buildContent() void {
    const outer = g_page orelse return;
    g_built = true;

    const adapter = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(adapter, "Adapter");
    const prow = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(prow), "Bluetooth");
    gtk.adw_action_row_set_icon_name(prow, "bluetooth-symbolic");
    const unblock = gtk.gtk_button_new_with_label("Unblock");
    gtk.gtk_widget_set_valign(@ptrCast(unblock), gtk.ALIGN_CENTER);
    hg.gtk_widget_set_tooltip_text(@ptrCast(unblock), "rfkill unblock bluetooth");
    _ = gtk.g_signal_connect_data(@ptrCast(unblock), "clicked", @ptrCast(&onUnblockClicked), null, null, 0);
    gtk.adw_action_row_add_suffix(prow, @ptrCast(unblock));
    const sw = gtk.gtk_switch_new();
    gtk.gtk_widget_set_valign(@ptrCast(sw), gtk.ALIGN_CENTER);
    _ = gtk.g_signal_connect_data(@ptrCast(sw), "notify::active", @ptrCast(&onPowerToggled), null, null, 0);
    gtk.adw_action_row_add_suffix(prow, @ptrCast(sw));
    gtk.adw_preferences_group_add(adapter, @ptrCast(prow));
    g_power_row = prow;
    g_power_switch = sw;
    g_unblock_btn = unblock;
    setVisible(@ptrCast(unblock), false);
    gtk.gtk_box_append(outer, @ptrCast(adapter));

    const paired = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(paired, "My devices");
    gtk.adw_preferences_group_set_description(paired, "Paired devices, connected ones first. Open a device for Trusted, Sound and Forget.");
    const plist = hp.newListBox();
    gtk.gtk_list_box_set_selection_mode(plist, 0);
    gtk.adw_preferences_group_add(paired, @ptrCast(plist));
    g_paired_list = plist;
    gtk.gtk_box_append(outer, @ptrCast(paired));

    const nearby = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(nearby, "Nearby devices");
    gtk.adw_preferences_group_set_description(nearby, "Put a device in pairing mode, then press Scan. Scanning stops after " ++ SCAN_SECONDS ++ " s or when you leave this page. Pairing makes the device trusted and connects it. Devices that need a PIN or passkey typed in (some keyboards) can't be paired here yet: use bluetoothctl in a terminal for those.");
    const scan = gtk.gtk_button_new_with_label("Scan");
    gtk.gtk_widget_set_valign(@ptrCast(scan), gtk.ALIGN_CENTER);
    _ = gtk.g_signal_connect_data(@ptrCast(scan), "clicked", @ptrCast(&onScanClicked), null, null, 0);
    adw_preferences_group_set_header_suffix(@ptrCast(nearby), @ptrCast(scan));
    g_scan_btn = scan;
    const nlist = hp.newListBox();
    gtk.gtk_list_box_set_selection_mode(nlist, 0);
    gtk.adw_preferences_group_add(nearby, @ptrCast(nlist));
    g_nearby_list = nlist;
    gtk.gtk_box_append(outer, @ptrCast(nearby));

    const message = gtk.gtk_label_new("");
    gtk.gtk_label_set_wrap(message, 1);
    gtk.gtk_label_set_xalign(message, 0.5);
    gtk.gtk_widget_add_css_class(@ptrCast(message), "dim-label");
    gtk.gtk_box_append(outer, @ptrCast(message));
    g_message = message;
    setVisible(@ptrCast(message), false);
    render();
}

/// The (empty) page box for the Settings stack. Its content is made, and
/// BlueZ is asked, only once it is shown.
pub fn build() *gtk.GtkBox {
    const outer = hp.pageBox();
    g_page = outer;
    _ = gtk.g_signal_connect_data(@ptrCast(outer), "map", @ptrCast(&onMap), null, null, 0);
    _ = gtk.g_signal_connect_data(@ptrCast(outer), "unmap", @ptrCast(&onUnmap), null, null, 0);
    return outer;
}

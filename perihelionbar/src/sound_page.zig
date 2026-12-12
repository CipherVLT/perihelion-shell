//! Perihelion Settings > System > Sound: output and input devices, card
//! profiles, Bluetooth audio, each app's playback and recording, and
//! PipeWire's engine (clock, quantum, live latency, latency offsets).
//!
//! The work is done by PipeWire's own tools, never through a shell with a
//! name in it: pactl (devices, streams, cards, volumes), pw-metadata (the
//! engine's runtime clock settings), pw-top (live figures), pw-cli (latency
//! offsets), pw-play (the speaker test), bluetoothctl (battery). Every run
//! is an async GSubprocess; audio.zig parses what comes back.
//!
//! Cost: the page is built the first time it is shown. While it is on
//! screen one `pactl subscribe` reports changes and each burst of events
//! becomes one refresh (debounced). The Engine tab adds a
//! `pw-metadata -m` watch and one `pw-top` sample a second, only while
//! that tab is the one shown. When the page is hidden all of it stops:
//! no process, no timer.

const std = @import("std");
const gtk = @import("welcome_gtk.zig");
const hg = @import("hypr_gtk.zig");
const hp = @import("hypr_pages.zig");
const audio = @import("audio.zig");

extern "c" fn g_subprocess_newv(argv: [*]const ?[*:0]const u8, flags: c_int, err: ?*?*anyopaque) ?*anyopaque;
extern "c" fn g_subprocess_communicate_async(sub: *anyopaque, stdin_buf: ?*anyopaque, cancellable: ?*anyopaque, callback: *const fn (?*anyopaque, *anyopaque, ?*anyopaque) callconv(.c) void, user_data: ?*anyopaque) void;
extern "c" fn g_subprocess_communicate_finish(sub: *anyopaque, result: *anyopaque, stdout_buf: ?*?*anyopaque, stderr_buf: ?*?*anyopaque, err: ?*?*anyopaque) c_int;
extern "c" fn g_subprocess_get_if_exited(sub: *anyopaque) c_int;
extern "c" fn g_subprocess_get_exit_status(sub: *anyopaque) c_int;
extern "c" fn g_subprocess_get_stdout_pipe(sub: *anyopaque) ?*anyopaque;
extern "c" fn g_subprocess_force_exit(sub: *anyopaque) void;
extern "c" fn g_input_stream_read_bytes_async(stream: *anyopaque, count: usize, io_priority: c_int, cancellable: ?*anyopaque, callback: *const fn (?*anyopaque, *anyopaque, ?*anyopaque) callconv(.c) void, user_data: ?*anyopaque) void;
extern "c" fn g_input_stream_read_bytes_finish(stream: *anyopaque, result: *anyopaque, err: ?*?*anyopaque) ?*anyopaque;
extern "c" fn g_cancellable_new() *anyopaque;
extern "c" fn g_cancellable_cancel(c: *anyopaque) void;
extern "c" fn g_error_free(err: *anyopaque) void;
extern "c" fn g_bytes_get_data(bytes: *anyopaque, size: *usize) ?[*]const u8;
extern "c" fn g_bytes_unref(bytes: *anyopaque) void;
extern "c" fn g_source_remove(id: c_uint) c_int;
extern "c" fn g_get_monotonic_time() i64;
extern "c" fn gtk_widget_set_visible(widget: *anyopaque, visible: c_int) void;
extern "c" fn gtk_widget_get_mapped(widget: *anyopaque) c_int;
extern "c" fn gtk_widget_set_tooltip_text(widget: *anyopaque, text: [*:0]const u8) void;
extern "c" fn gtk_scale_new_with_range(orientation: c_int, min: f64, max: f64, step: f64) *anyopaque;
extern "c" fn gtk_scale_set_draw_value(scale: *anyopaque, draw_value: c_int) void;
extern "c" fn gtk_scale_add_mark(scale: *anyopaque, value: f64, position: c_int, markup: ?[*:0]const u8) void;
extern "c" fn gtk_scale_clear_marks(scale: *anyopaque) void;
extern "c" fn gtk_range_get_value(range: *anyopaque) f64;
extern "c" fn gtk_range_set_value(range: *anyopaque, value: f64) void;
extern "c" fn gtk_range_set_range(range: *anyopaque, min: f64, max: f64) void;
extern "c" fn gtk_range_set_increments(range: *anyopaque, step: f64, page: f64) void;
extern "c" fn gtk_button_set_icon_name(button: *anyopaque, icon_name: [*:0]const u8) void;
extern "c" fn gtk_drop_down_set_model(self: *anyopaque, model: ?*anyopaque) void;
extern "c" fn adw_view_stack_new() *anyopaque;
extern "c" fn adw_view_stack_add_titled_with_icon(self: *anyopaque, child: *anyopaque, name: [*:0]const u8, title: [*:0]const u8, icon_name: [*:0]const u8) *anyopaque;
extern "c" fn adw_view_stack_get_visible_child_name(self: *anyopaque) ?[*:0]const u8;
extern "c" fn adw_view_stack_set_visible_child_name(self: *anyopaque, name: [*:0]const u8) void;
extern "c" fn adw_view_switcher_new() *anyopaque;
extern "c" fn adw_view_switcher_set_stack(self: *anyopaque, stack: *anyopaque) void;
extern "c" fn adw_view_switcher_set_policy(self: *anyopaque, policy: c_int) void;
extern "c" fn adw_alert_dialog_new(heading: ?[*:0]const u8, body: ?[*:0]const u8) *anyopaque;
extern "c" fn adw_alert_dialog_add_response(self: *anyopaque, id: [*:0]const u8, label: [*:0]const u8) void;
extern "c" fn adw_alert_dialog_set_response_appearance(self: *anyopaque, id: [*:0]const u8, appearance: c_int) void;
extern "c" fn adw_alert_dialog_set_default_response(self: *anyopaque, id: [*:0]const u8) void;
extern "c" fn adw_alert_dialog_set_close_response(self: *anyopaque, id: [*:0]const u8) void;
extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
extern "c" fn adw_preferences_group_set_header_suffix(self: *anyopaque, suffix: ?*anyopaque) void;

const SUBPROCESS_STDOUT_PIPE: c_int = 1 << 2;
const SUBPROCESS_STDERR_SILENCE: c_int = 1 << 5;
const SUBPROCESS_STDERR_MERGE: c_int = 1 << 6;
const ADW_RESPONSE_DESTRUCTIVE: c_int = 2;
const ADW_VIEW_SWITCHER_POLICY_WIDE: c_int = 1;
const GTK_POS_BOTTOM: c_int = 3;
const INVALID_POSITION: c_uint = std.math.maxInt(c_uint);

/// The Settings window, for dialogs (set by config_main).
pub var parent_window: ?*anyopaque = null;
/// "Allow volume above 100%" (config.json sound.allow_over_amplification),
/// set by config_main before the page is built.
pub var over_amp: bool = false;
/// Called when the switch changes; config_main saves it.
pub var on_over_amp: ?*const fn (bool) void = null;
/// The tab to open on (`perihelion-settings --page Sound/Engine`).
pub var start_tab: []const u8 = "";
/// Opens the Bluetooth page (set by config_main).
pub var on_open_bluetooth: ?*const fn () void = null;

/// Shows tab `name` now, or when the page is first built.
pub fn showTab(name: [:0]const u8) void {
    if (g_stack) |st| adw_view_stack_set_visible_child_name(st, name) else start_tab = name;
}

const TABS = [_][:0]const u8{ "devices", "bluetooth", "apps", "engine" };

// ---------------------------------------------------------------------
// Running tools without blocking the window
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
fn run(argv: []const ?[*:0]const u8, done: ?Done) bool {
    const sub = g_subprocess_newv(argv.ptr, SUBPROCESS_STDOUT_PIPE | SUBPROCESS_STDERR_MERGE, null) orelse return false;
    g_subprocess_communicate_async(sub, null, null, &onRunDone, if (done) |d| @ptrCast(@constCast(d)) else null);
    return true;
}

/// A long-running tool whose output is read line by line while it runs
/// (`pactl subscribe`, `pw-metadata -m`). Stopping cancels the read and
/// ends the process.
const Watcher = struct {
    argv: []const ?[*:0]const u8,
    on_line: *const fn ([]const u8) void,
    sub: ?*anyopaque = null,
    stream: ?*anyopaque = null,
    cancel: ?*anyopaque = null,
    line: [512]u8 = undefined,
    line_len: usize = 0,
    /// A restart is scheduled (the tool died while it was wanted).
    retry_id: c_uint = 0,
    wanted: bool = false,

    fn start(w: *Watcher) void {
        w.wanted = true;
        if (w.sub != null) return;
        const sub = g_subprocess_newv(w.argv.ptr, SUBPROCESS_STDOUT_PIPE | SUBPROCESS_STDERR_SILENCE, null) orelse {
            w.scheduleRetry();
            return;
        };
        w.sub = sub;
        w.stream = g_subprocess_get_stdout_pipe(sub);
        w.cancel = g_cancellable_new();
        w.line_len = 0;
        w.readMore();
    }

    fn readMore(w: *Watcher) void {
        const s = w.stream orelse return;
        g_input_stream_read_bytes_async(s, 4096, 0, w.cancel, &onWatchRead, @ptrCast(w));
    }

    fn stop(w: *Watcher) void {
        w.wanted = false;
        if (w.retry_id != 0) {
            _ = g_source_remove(w.retry_id);
            w.retry_id = 0;
        }
        w.close();
    }

    fn close(w: *Watcher) void {
        if (w.cancel) |c| {
            g_cancellable_cancel(c);
            gtk.g_object_unref(c);
        }
        if (w.sub) |s| {
            g_subprocess_force_exit(s);
            gtk.g_object_unref(s);
        }
        w.cancel = null;
        w.sub = null;
        w.stream = null;
    }

    fn scheduleRetry(w: *Watcher) void {
        if (!w.wanted or w.retry_id != 0) return;
        // PipeWire restarting (Engine > Restart) ends pactl; try again.
        w.retry_id = gtk.g_timeout_add(2000, &onWatchRetry, @ptrCast(w));
    }

    fn feed(w: *Watcher, data: []const u8) void {
        for (data) |c| {
            if (c == '\n') {
                w.on_line(w.line[0..w.line_len]);
                w.line_len = 0;
            } else if (w.line_len < w.line.len) {
                w.line[w.line_len] = c;
                w.line_len += 1;
            }
        }
    }
};

fn onWatchRead(source: ?*anyopaque, res: *anyopaque, user_data: ?*anyopaque) callconv(.c) void {
    const w: *Watcher = @ptrCast(@alignCast(user_data.?));
    const stream = source orelse return;
    var err: ?*anyopaque = null;
    const bytes = g_input_stream_read_bytes_finish(stream, res, &err);
    if (err) |e| g_error_free(e);
    // Stopped (or restarted) since this read began: nothing to do.
    if (w.stream != stream) {
        if (bytes) |b| g_bytes_unref(b);
        return;
    }
    const b = bytes orelse {
        w.close();
        w.scheduleRetry();
        return;
    };
    var size: usize = 0;
    const p = g_bytes_get_data(b, &size);
    if (size == 0 or p == null) {
        g_bytes_unref(b);
        w.close(); // end of output: the tool exited
        w.scheduleRetry();
        return;
    }
    w.feed(p.?[0..size]);
    g_bytes_unref(b);
    w.readMore();
}

fn onWatchRetry(user_data: ?*anyopaque) callconv(.c) c_int {
    const w: *Watcher = @ptrCast(@alignCast(user_data.?));
    w.retry_id = 0;
    if (w.wanted) {
        w.start();
        scheduleRefresh();
    }
    return 0;
}

const PACTL_SUBSCRIBE = [_]?[*:0]const u8{ "pactl", "subscribe", null };
const PW_METADATA_MONITOR = [_]?[*:0]const u8{ "pw-metadata", "-m", "-n", "settings", null };

var g_pactl_watch: Watcher = .{ .argv = &PACTL_SUBSCRIBE, .on_line = onPactlEvent };
var g_meta_watch: Watcher = .{ .argv = &PW_METADATA_MONITOR, .on_line = onMetadataEvent };

fn onPactlEvent(line: []const u8) void {
    if (audio.subscribeLineMatters(line)) scheduleRefresh();
}

fn onMetadataEvent(line: []const u8) void {
    if (std.mem.indexOf(u8, line, "clock.") != null) scheduleEngineRefresh();
}

// ---------------------------------------------------------------------
// State
// ---------------------------------------------------------------------

var g_page: ?*gtk.GtkBox = null;
var g_built = false;
var g_stack: ?*anyopaque = null;
var g_message: ?*gtk.GtkLabel = null;

/// The snapshot the widgets show, and the arena its strings live in.
var g_snap: audio.Snapshot = .{};
var g_snap_arena: ?std.heap.ArenaAllocator = null;
var g_refresh_busy = false;
var g_refresh_again = false;
var g_refresh_timer: c_uint = 0;

var g_engine: audio.Engine = .{};
var g_engine_busy = false;
var g_engine_timer: c_uint = 0;
var g_top_timer: c_uint = 0;
var g_top_busy = false;

/// Set while the page itself changes widgets, so their change signals
/// don't run commands.
var g_updating = false;

fn alloc() std.mem.Allocator {
    return std.heap.c_allocator;
}

fn setVisible(widget: ?*anyopaque, on: bool) void {
    if (widget) |w| gtk_widget_set_visible(w, if (on) 1 else 0);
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

/// Pango markup: titles and subtitles of rows are markup, and device and
/// app names come from outside ("R&B Radio").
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

fn zbuf(buf: []u8, s: []const u8) [*:0]const u8 {
    return hp.zCopy(s, buf);
}

fn visibleTab() []const u8 {
    const st = g_stack orelse return "";
    const name = adw_view_stack_get_visible_child_name(st) orelse return "";
    return std.mem.span(name);
}

fn pageShown() bool {
    const page = g_page orelse return false;
    return gtk_widget_get_mapped(@ptrCast(page)) != 0;
}

fn engineShown() bool {
    return pageShown() and std.mem.eql(u8, visibleTab(), "engine");
}

fn btShown() bool {
    return pageShown() and std.mem.eql(u8, visibleTab(), "bluetooth");
}

// ---------------------------------------------------------------------
// Refreshing
// ---------------------------------------------------------------------

const REFRESH_ARGV = [_]?[*:0]const u8{ "/bin/sh", "-c", audio.REFRESH_SCRIPT, null };

fn scheduleRefresh() void {
    if (g_refresh_timer != 0) return;
    // A burst of events (a device appearing brings a dozen) becomes one run.
    g_refresh_timer = gtk.g_timeout_add(120, &onRefreshTimer, null);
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
        setMessage("pactl could not be started. It comes with PipeWire's PulseAudio support (pipewire-pulse) and the pactl tool (libpulse or pulseaudio-utils).");
    }
}

fn onRefreshDone(_: bool, out: []const u8) void {
    g_refresh_busy = false;
    var arena = std.heap.ArenaAllocator.init(alloc());
    const snap = audio.parseAll(arena.allocator(), out);
    if (g_snap_arena) |*old| old.deinit();
    g_snap_arena = arena;
    g_snap = snap;
    if (!snap.ok) {
        setMessage("No sound server answered. Is PipeWire running? (systemctl --user status pipewire pipewire-pulse)");
    } else if (g_message_is_server_error) {
        setMessage("");
    }
    g_message_is_server_error = !snap.ok;
    render();
    if (g_refresh_again) {
        g_refresh_again = false;
        scheduleRefresh();
    }
}
var g_message_is_server_error = false;

/// After a command: the subscription brings the change, but a refresh
/// also covers tools that change nothing pactl reports.
fn onActionDone(ok: bool, out: []const u8) void {
    if (!ok) {
        const text = std.mem.trim(u8, out, " \t\r\n");
        setMessage(if (text.len > 0) text else "That did not work.");
    }
    scheduleRefresh();
}

fn onShownChanged() void {
    if (pageShown()) {
        g_pactl_watch.start();
        refresh();
    } else {
        g_pactl_watch.stop();
        if (g_refresh_timer != 0) {
            _ = g_source_remove(g_refresh_timer);
            g_refresh_timer = 0;
        }
    }
    onTabChanged();
}

fn onTabChanged() void {
    if (engineShown()) {
        g_meta_watch.start();
        engineRefresh();
        if (g_top_timer == 0) {
            sampleTop();
            g_top_timer = gtk.g_timeout_add(1000, &onTopTimer, null);
        }
    } else {
        g_meta_watch.stop();
        if (g_top_timer != 0) {
            _ = g_source_remove(g_top_timer);
            g_top_timer = 0;
        }
        if (g_engine_timer != 0) {
            _ = g_source_remove(g_engine_timer);
            g_engine_timer = 0;
        }
    }
    if (btShown()) refreshBatteries();
}

fn onMap(_: *anyopaque, _: ?*anyopaque) callconv(.c) void {
    if (!g_built) buildContent();
    onShownChanged();
}

fn onUnmap(_: *anyopaque, _: ?*anyopaque) callconv(.c) void {
    onShownChanged();
}

fn onStackChanged(_: *anyopaque, _: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    onTabChanged();
}

// ---------------------------------------------------------------------
// Volume sliders
// ---------------------------------------------------------------------

const SliderKind = enum { sink, source, playback, recording };

const Slider = struct {
    kind: SliderKind = .sink,
    index: u32 = audio.NO_TARGET,
    vol: audio.Volume = .{},
    muted: bool = false,
    scale: ?*anyopaque = null,
    label: ?*gtk.GtkLabel = null,
    mute: ?*gtk.GtkButton = null,
    pending: bool = false,
    pending_pct: u16 = 0,
    touched_us: i64 = 0,
};

fn muteIcon(muted: bool, kind: SliderKind) [*:0]const u8 {
    const input = kind == .source or kind == .recording;
    if (input) return if (muted) "microphone-sensitivity-muted-symbolic" else "audio-input-microphone-symbolic";
    return if (muted) "audio-volume-muted-symbolic" else "audio-volume-high-symbolic";
}

fn setLabelPct(s: *Slider, pct: u16) void {
    const l = s.label orelse return;
    var b: [16]u8 = undefined;
    gtk.gtk_label_set_text(l, hp.fmtZ(&b, "{d} %", .{pct}));
}

/// Builds the mute button, slider and value label into `box`.
fn buildSlider(s: *Slider, box: *gtk.GtkBox) void {
    const mute = gtk.gtk_button_new_from_icon_name(muteIcon(false, s.kind));
    gtk.gtk_widget_add_css_class(@ptrCast(mute), "flat");
    gtk.gtk_widget_set_valign(@ptrCast(mute), gtk.ALIGN_CENTER);
    gtk_widget_set_tooltip_text(@ptrCast(mute), "Mute");
    _ = gtk.g_signal_connect_data(@ptrCast(mute), "clicked", @ptrCast(&onMuteClicked), @ptrCast(s), null, 0);
    const scale = gtk_scale_new_with_range(0, 0, 100, 1);
    gtk_scale_set_draw_value(scale, 0);
    gtk_range_set_increments(scale, 1, 5);
    // A fixed width, so the sliders of every row line up.
    gtk.gtk_widget_set_valign(scale, gtk.ALIGN_CENTER);
    gtk.gtk_widget_set_size_request(scale, 260, -1);
    _ = gtk.g_signal_connect_data(scale, "value-changed", @ptrCast(&onSliderMoved), @ptrCast(s), null, 0);
    const label = gtk.gtk_label_new("");
    gtk.gtk_label_set_xalign(label, 1.0);
    gtk.gtk_widget_set_size_request(@ptrCast(label), 52, -1);
    gtk.gtk_widget_add_css_class(@ptrCast(label), "numeric");
    gtk.gtk_widget_add_css_class(@ptrCast(label), "dim-label");
    gtk.gtk_box_append(box, @ptrCast(mute));
    gtk.gtk_box_append(box, scale);
    gtk.gtk_box_append(box, @ptrCast(label));
    s.scale = scale;
    s.label = label;
    s.mute = mute;
}

/// Shows `vol`/`muted` unless the user moved this slider in the last
/// second (pactl's report of the change is on its way).
fn updateSlider(s: *Slider, kind: SliderKind, idx: u32, vol: audio.Volume, muted: bool) void {
    s.kind = kind;
    s.index = idx;
    s.muted = muted;
    if (s.mute) |m| {
        gtk_button_set_icon_name(@ptrCast(m), muteIcon(muted, kind));
        gtk_widget_set_tooltip_text(@ptrCast(m), if (muted) "Unmute" else "Mute");
    }
    const recent = g_get_monotonic_time() - s.touched_us < 1_000_000;
    if (s.pending or recent) return;
    s.vol = vol;
    const pct = vol.percent();
    const scale = s.scale orelse return;
    const max = audio.sliderMax(over_amp, pct);
    g_updating = true;
    gtk_range_set_range(scale, 0, @floatFromInt(max));
    gtk_scale_clear_marks(scale);
    if (max > 100) gtk_scale_add_mark(scale, 100, GTK_POS_BOTTOM, null);
    gtk_range_set_value(scale, @floatFromInt(pct));
    g_updating = false;
    setLabelPct(s, pct);
}

fn setSliderEnabled(s: *Slider, on: bool) void {
    if (s.scale) |sc| gtk.gtk_widget_set_sensitive(sc, if (on) 1 else 0);
    if (s.mute) |m| gtk.gtk_widget_set_sensitive(@ptrCast(m), if (on) 1 else 0);
    if (!on) if (s.label) |l| gtk.gtk_label_set_text(l, "");
}

fn onSliderMoved(range: *anyopaque, user_data: ?*anyopaque) callconv(.c) void {
    if (g_updating) return;
    const s: *Slider = @ptrCast(@alignCast(user_data.?));
    const v = @round(gtk_range_get_value(range));
    const pct: u16 = @intFromFloat(std.math.clamp(v, 0, 1000));
    s.pending_pct = pct;
    s.touched_us = g_get_monotonic_time();
    setLabelPct(s, pct);
    if (!s.pending) {
        s.pending = true;
        // At most one pactl per 60 ms while dragging.
        _ = gtk.g_timeout_add(60, &onSliderApply, @ptrCast(s));
    }
}

fn onSliderApply(user_data: ?*anyopaque) callconv(.c) c_int {
    const s: *Slider = @ptrCast(@alignCast(user_data.?));
    s.pending = false;
    if (s.index == audio.NO_TARGET) return 0;
    const verb: [*:0]const u8 = switch (s.kind) {
        .sink => "set-sink-volume",
        .source => "set-source-volume",
        .playback => "set-sink-input-volume",
        .recording => "set-source-output-volume",
    };
    var ib: [16]u8 = undefined;
    var vb: [audio.MAX_CHANNELS * 12]u8 = undefined;
    var vals: [audio.MAX_CHANNELS][*:0]const u8 = undefined;
    const n = audio.volumeArgs(s.vol, s.pending_pct, &vb, &vals);
    var argv: [5 + audio.MAX_CHANNELS]?[*:0]const u8 = undefined;
    argv[0] = "pactl";
    argv[1] = "--";
    argv[2] = verb;
    argv[3] = hp.fmtZ(&ib, "{d}", .{s.index});
    for (0..n) |i| argv[4 + i] = vals[i];
    argv[4 + n] = null;
    s.vol = audio.scaled(s.vol, s.pending_pct);
    s.touched_us = g_get_monotonic_time();
    _ = run(argv[0 .. 5 + n], onActionDone);
    return 0;
}

fn onMuteClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    const s: *Slider = @ptrCast(@alignCast(user_data.?));
    if (s.index == audio.NO_TARGET) return;
    const verb: [*:0]const u8 = switch (s.kind) {
        .sink => "set-sink-mute",
        .source => "set-source-mute",
        .playback => "set-sink-input-mute",
        .recording => "set-source-output-mute",
    };
    var ib: [16]u8 = undefined;
    const argv = [_]?[*:0]const u8{ "pactl", "--", verb, hp.fmtZ(&ib, "{d}", .{s.index}), "toggle", null };
    _ = run(&argv, onActionDone);
}

// ---------------------------------------------------------------------
// String-list models for combo rows and drop-downs
// ---------------------------------------------------------------------

const MAX_ITEMS = 64;

/// A GtkStringList from `labels` (copied by GTK).
fn stringList(labels: []const []const u8) *anyopaque {
    var bufs: [MAX_ITEMS][160]u8 = undefined;
    var ptrs: [MAX_ITEMS + 1]?[*:0]const u8 = undefined;
    const n = @min(labels.len, MAX_ITEMS);
    for (labels[0..n], 0..) |l, i| ptrs[i] = zbuf(&bufs[i], l);
    ptrs[n] = null;
    return @ptrCast(gtk.gtk_string_list_new(@ptrCast(&ptrs)));
}

fn comboRow(group: *gtk.AdwPreferencesGroup, title: [:0]const u8, subtitle: ?[:0]const u8, cb: gtk.GCallback, user_data: ?*anyopaque) *gtk.AdwComboRow {
    const row = gtk.adw_combo_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(row), title);
    if (subtitle) |s| gtk.adw_action_row_set_subtitle(@ptrCast(row), s);
    _ = gtk.g_signal_connect_data(@ptrCast(row), "notify::selected", cb, user_data, null, 0);
    gtk.adw_preferences_group_add(group, @ptrCast(row));
    return row;
}

/// Replaces a combo row's items (only when they changed) and its
/// selection, without running its handler.
fn setCombo(row: *gtk.AdwComboRow, sig: *u64, labels: []const []const u8, selected: ?usize) void {
    var h = std.hash.Wyhash.init(labels.len);
    for (labels) |l| {
        h.update(l);
        h.update("\x00");
    }
    const new_sig = h.final();
    g_updating = true;
    defer g_updating = false;
    if (new_sig != sig.*) {
        sig.* = new_sig;
        gtk.adw_combo_row_set_model(row, stringList(labels));
    }
    const pos: c_uint = if (selected) |s| @intCast(s) else INVALID_POSITION;
    if (gtk.adw_combo_row_get_selected(row) != pos) gtk.adw_combo_row_set_selected(row, pos);
}

fn comboSelected(row: *anyopaque) ?usize {
    const sel = gtk.adw_combo_row_get_selected(@ptrCast(row));
    if (sel == INVALID_POSITION) return null;
    return sel;
}

// ---------------------------------------------------------------------
// Devices tab
// ---------------------------------------------------------------------

var g_out_combo: ?*gtk.AdwComboRow = null;
var g_out_sig: u64 = 0;
var g_in_combo: ?*gtk.AdwComboRow = null;
var g_in_sig: u64 = 0;
var g_out_slider: Slider = .{ .kind = .sink };
var g_in_slider: Slider = .{ .kind = .source };
var g_out_vol_row: ?*gtk.AdwActionRow = null;
var g_in_vol_row: ?*gtk.AdwActionRow = null;
var g_test_row: ?*gtk.AdwActionRow = null;
var g_test_btn: ?*gtk.GtkButton = null;
var g_profiles_group: ?*gtk.AdwPreferencesGroup = null;
var g_profiles_list: ?*gtk.GtkListBox = null;
var g_profiles_sig: u64 = 0;
var g_no_devices_row: ?*gtk.AdwActionRow = null;

/// Profile rows by position, and which card each one sets.
const MAX_CARDS = 24;
var g_card_rows: [MAX_CARDS]?*gtk.AdwComboRow = @splat(null);
var g_card_index: [MAX_CARDS]u32 = @splat(0);
var g_card_sig: [MAX_CARDS]u64 = @splat(0);
var g_card_count: usize = 0;

/// Combo label for a device: its description, marked when it is a
/// Bluetooth or software (virtual) device.
fn deviceLabel(d: audio.Device, buf: []u8) []const u8 {
    if (d.bluetooth) return std.fmt.bufPrint(buf, "{s} (Bluetooth)", .{d.description}) catch d.description;
    if (d.virtual) return std.fmt.bufPrint(buf, "{s} (virtual)", .{d.description}) catch d.description;
    return d.description;
}

fn deviceLabels(devs: []const audio.Device, bufs: [][160]u8, out: [][]const u8) usize {
    const n = @min(devs.len, out.len);
    for (devs[0..n], 0..) |d, i| out[i] = deviceLabel(d, &bufs[i]);
    return n;
}

fn defaultPos(devs: []const audio.Device) ?usize {
    for (devs, 0..) |d, i| if (d.is_default) return i;
    return null;
}

fn renderDevices() void {
    const snap = g_snap;
    var bufs: [MAX_ITEMS][160]u8 = undefined;
    var labels: [MAX_ITEMS][]const u8 = undefined;

    if (g_out_combo) |row| {
        const n = deviceLabels(snap.sinks, &bufs, &labels);
        setCombo(row, &g_out_sig, labels[0..n], defaultPos(snap.sinks));
        gtk.gtk_widget_set_sensitive(@ptrCast(row), if (n > 0) 1 else 0);
    }
    if (g_in_combo) |row| {
        const n = deviceLabels(snap.sources, &bufs, &labels);
        setCombo(row, &g_in_sig, labels[0..n], defaultPos(snap.sources));
        gtk.gtk_widget_set_sensitive(@ptrCast(row), if (n > 0) 1 else 0);
    }

    if (defaultPos(snap.sinks)) |i| {
        const d = snap.sinks[i];
        updateSlider(&g_out_slider, .sink, d.index, d.volume, d.muted);
        setSliderEnabled(&g_out_slider, true);
        if (g_out_vol_row) |r| setRowSubtitle(r, d.description);
    } else {
        g_out_slider.index = audio.NO_TARGET;
        setSliderEnabled(&g_out_slider, false);
        if (g_out_vol_row) |r| setRowSubtitle(r, "No output device");
    }
    if (defaultPos(snap.sources)) |i| {
        const d = snap.sources[i];
        updateSlider(&g_in_slider, .source, d.index, d.volume, d.muted);
        setSliderEnabled(&g_in_slider, true);
        if (g_in_vol_row) |r| setRowSubtitle(r, d.description);
    } else {
        g_in_slider.index = audio.NO_TARGET;
        setSliderEnabled(&g_in_slider, false);
        if (g_in_vol_row) |r| setRowSubtitle(r, "No input device");
    }
    if (g_test_btn) |b| gtk.gtk_widget_set_sensitive(@ptrCast(b), if (defaultPos(snap.sinks) != null and !g_testing) 1 else 0);

    renderProfiles(false);
}

fn setRowSubtitle(row: *gtk.AdwActionRow, text: []const u8) void {
    var b: [320]u8 = undefined;
    gtk.adw_action_row_set_subtitle(row, markupZ(text, &b));
}

/// The profile rows of the cards that are (bluetooth == false) wired or
/// (true) Bluetooth. Rebuilt only when the set of cards changes.
fn renderProfiles(bluetooth: bool) void {
    const list = (if (bluetooth) g_bt_list else g_profiles_list) orelse return;
    const sig_ptr = if (bluetooth) &g_bt_sig else &g_profiles_sig;
    const rows = if (bluetooth) &g_bt_rows else &g_card_rows;
    const idxs = if (bluetooth) &g_bt_index else &g_card_index;
    const sigs = if (bluetooth) &g_bt_card_sig else &g_card_sig;
    const count = if (bluetooth) &g_bt_count else &g_card_count;

    var h = std.hash.Wyhash.init(0);
    var n: usize = 0;
    for (g_snap.cards) |c| {
        if (c.bluetooth != bluetooth) continue;
        h.update(c.name);
        h.update("\x00");
        n += 1;
    }
    const sig = h.final();
    if (sig != sig_ptr.* or n != count.*) {
        sig_ptr.* = sig;
        gtk.gtk_list_box_remove_all(list);
        count.* = 0;
        for (g_snap.cards) |c| {
            if (c.bluetooth != bluetooth) continue;
            if (count.* == MAX_CARDS) break;
            const k = count.*;
            const row = gtk.adw_combo_row_new();
            var tb: [200]u8 = undefined;
            gtk.adw_preferences_row_set_title(@ptrCast(row), markupZ(c.description, &tb));
            if (bluetooth) gtk.adw_action_row_add_prefix(@ptrCast(row), @ptrCast(gtk.gtk_image_new_from_icon_name("audio-headphones-symbolic")));
            _ = gtk.g_signal_connect_data(@ptrCast(row), "notify::selected", @ptrCast(&onProfileSelected), @ptrFromInt(k + 1 + (if (bluetooth) @as(usize, 1000) else 0)), null, 0);
            gtk.gtk_list_box_append(@ptrCast(list), @ptrCast(row));
            rows[k] = row;
            sigs[k] = 0;
            count.* += 1;
        }
    }
    if (!bluetooth) {
        setVisible(@ptrCast(g_no_devices_row), count.* == 0);
    } else {
        setVisible(@ptrCast(g_bt_none_row), count.* == 0);
    }
    // Items and selection of each row.
    var k: usize = 0;
    for (g_snap.cards) |c| {
        if (c.bluetooth != bluetooth) continue;
        if (k == count.*) break;
        const row = rows[k] orelse break;
        idxs[k] = c.index;
        var bufs: [MAX_ITEMS][160]u8 = undefined;
        var labels: [MAX_ITEMS][]const u8 = undefined;
        var sel: ?usize = null;
        const m = @min(c.profiles.len, MAX_ITEMS);
        for (c.profiles[0..m], 0..) |p, i| {
            labels[i] = if (p.available) p.description else (std.fmt.bufPrint(&bufs[i], "{s} (unavailable)", .{p.description}) catch p.description);
            if (std.mem.eql(u8, p.name, c.active_profile)) sel = i;
        }
        setCombo(row, &sigs[k], labels[0..m], sel);
        if (bluetooth) renderBtSubtitle(row, c);
        k += 1;
    }
}

fn onProfileSelected(row: *anyopaque, _: ?*anyopaque, user_data: ?*anyopaque) callconv(.c) void {
    if (g_updating) return;
    var k = @intFromPtr(user_data) - 1;
    const bluetooth = k >= 1000;
    if (bluetooth) k -= 1000;
    const idx = if (bluetooth) g_bt_index[k] else g_card_index[k];
    const pos = comboSelected(row) orelse return;
    for (g_snap.cards) |c| {
        if (c.index != idx) continue;
        if (pos >= c.profiles.len) return;
        var ib: [16]u8 = undefined;
        var pb: [160]u8 = undefined;
        const argv = [_]?[*:0]const u8{ "pactl", "--", "set-card-profile", hp.fmtZ(&ib, "{d}", .{c.index}), zbuf(&pb, c.profiles[pos].name), null };
        _ = run(&argv, onActionDone);
        return;
    }
}

fn onDefaultSelected(row: *anyopaque, _: ?*anyopaque, user_data: ?*anyopaque) callconv(.c) void {
    if (g_updating) return;
    const input = user_data != null;
    const devs = if (input) g_snap.sources else g_snap.sinks;
    const pos = comboSelected(row) orelse return;
    if (pos >= devs.len or devs[pos].is_default) return;
    var nb: [256]u8 = undefined;
    const argv = [_]?[*:0]const u8{ "pactl", "--", if (input) "set-default-source" else "set-default-sink", zbuf(&nb, devs[pos].name), null };
    _ = run(&argv, onActionDone);
}

fn onOverAmpToggled(sw: *gtk.GtkSwitch, _: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    over_amp = gtk.gtk_switch_get_active(sw) != 0;
    if (on_over_amp) |f| f(over_amp);
    // Re-range every slider now.
    g_out_slider.touched_us = 0;
    g_in_slider.touched_us = 0;
    for (g_app_sliders[0..g_app_count]) |*s| s.touched_us = 0;
    render();
}

// Speaker test -------------------------------------------------------

const SOUND_LEFT = "/usr/share/sounds/freedesktop/stereo/audio-channel-front-left.oga";
const SOUND_RIGHT = "/usr/share/sounds/freedesktop/stereo/audio-channel-front-right.oga";
var g_testing = false;
var g_test_target: [256]u8 = undefined;
var g_test_target_len: usize = 0;

fn playSide(path: [*:0]const u8, done: Done) bool {
    var tb: [300]u8 = undefined;
    // One argument: --target=<node name>. The name is never seen by a shell.
    const target = hp.fmtZ(&tb, "--target={s}", .{g_test_target[0..g_test_target_len]});
    const argv = [_]?[*:0]const u8{ "pw-play", target, path, null };
    return run(&argv, done);
}

fn onTestClicked(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    const i = defaultPos(g_snap.sinks) orelse return;
    if (access(SOUND_LEFT, 4) != 0 or access(SOUND_RIGHT, 4) != 0) {
        setMessage("The test sounds are missing: install sound-theme-freedesktop.");
        return;
    }
    const name = g_snap.sinks[i].name;
    g_test_target_len = @min(name.len, g_test_target.len);
    @memcpy(g_test_target[0..g_test_target_len], name[0..g_test_target_len]);
    g_testing = true;
    if (g_test_btn) |b| gtk.gtk_widget_set_sensitive(@ptrCast(b), 0);
    if (g_test_row) |r| setRowSubtitle(r, "Front left\u{2026}");
    if (!playSide(SOUND_LEFT, onLeftDone)) testFinished("pw-play could not be started.");
}

fn onLeftDone(ok: bool, out: []const u8) void {
    if (!ok) return testFinished(out);
    if (g_test_row) |r| setRowSubtitle(r, "Front right\u{2026}");
    if (!playSide(SOUND_RIGHT, onRightDone)) testFinished("pw-play could not be started.");
}

fn onRightDone(ok: bool, out: []const u8) void {
    testFinished(if (ok) "" else out);
}

fn testFinished(err: []const u8) void {
    g_testing = false;
    if (g_test_btn) |b| gtk.gtk_widget_set_sensitive(@ptrCast(b), 1);
    if (g_test_row) |r| setRowSubtitle(r, "Plays a sound on the left, then on the right");
    const e = std.mem.trim(u8, err, " \t\r\n");
    if (e.len > 0) setMessage(e);
}

fn volumeRow(group: *gtk.AdwPreferencesGroup, title: [:0]const u8, s: *Slider) *gtk.AdwActionRow {
    const row = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(row), title);
    const box = gtk.gtk_box_new(gtk.ORIENTATION_HORIZONTAL, 6);
    gtk.gtk_widget_set_valign(@ptrCast(box), gtk.ALIGN_CENTER);
    buildSlider(s, box);
    gtk.adw_action_row_add_suffix(row, @ptrCast(box));
    gtk.adw_preferences_group_add(group, @ptrCast(row));
    return row;
}

fn buildDevicesTab() *gtk.GtkBox {
    const box = tabBox();

    const out = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(out, "Output");
    g_out_combo = comboRow(out, "Output device", null, @ptrCast(&onDefaultSelected), null);
    g_out_vol_row = volumeRow(out, "Volume", &g_out_slider);
    {
        const row = gtk.adw_action_row_new();
        gtk.adw_preferences_row_set_title(@ptrCast(row), "Speaker test");
        gtk.adw_action_row_set_subtitle(row, "Plays a sound on the left, then on the right");
        const btn = gtk.gtk_button_new_with_label("Test");
        gtk.gtk_widget_set_valign(@ptrCast(btn), gtk.ALIGN_CENTER);
        _ = gtk.g_signal_connect_data(@ptrCast(btn), "clicked", @ptrCast(&onTestClicked), null, null, 0);
        gtk.adw_action_row_add_suffix(row, @ptrCast(btn));
        gtk.adw_preferences_group_add(out, @ptrCast(row));
        g_test_row = row;
        g_test_btn = btn;
    }
    gtk.gtk_box_append(box, @ptrCast(out));

    const in = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(in, "Input");
    g_in_combo = comboRow(in, "Input device", null, @ptrCast(&onDefaultSelected), @ptrFromInt(1));
    g_in_vol_row = volumeRow(in, "Volume", &g_in_slider);
    gtk.gtk_box_append(box, @ptrCast(in));

    const vol = gtk.adw_preferences_group_new();
    {
        const row = gtk.adw_action_row_new();
        gtk.adw_preferences_row_set_title(@ptrCast(row), "Allow volume above 100%");
        gtk.adw_action_row_set_subtitle(row, "Volume sliders go up to 150%. Sound can distort, and very loud output can damage speakers and hearing.");
        const sw = gtk.gtk_switch_new();
        gtk.gtk_switch_set_active(sw, if (over_amp) 1 else 0);
        gtk.gtk_widget_set_valign(@ptrCast(sw), gtk.ALIGN_CENTER);
        _ = gtk.g_signal_connect_data(@ptrCast(sw), "notify::active", @ptrCast(&onOverAmpToggled), null, null, 0);
        gtk.adw_action_row_add_suffix(row, @ptrCast(sw));
        gtk.adw_action_row_set_activatable_widget(row, @ptrCast(sw));
        gtk.adw_preferences_group_add(vol, @ptrCast(row));
    }
    gtk.gtk_box_append(box, @ptrCast(vol));

    const prof = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(prof, "Sound cards");
    gtk.adw_preferences_group_set_description(prof, "Each card's profile decides which of its outputs and inputs exist. \u{201c}Off\u{201d} turns the card off.");
    g_profiles_list = hp.newListBox();
    gtk.gtk_list_box_set_selection_mode(g_profiles_list.?, 0);
    gtk.adw_preferences_group_add(prof, @ptrCast(g_profiles_list.?));
    g_no_devices_row = infoRow(prof, "No sound cards found", "PipeWire reports no ALSA cards.");
    g_profiles_group = prof;
    gtk.gtk_box_append(box, @ptrCast(prof));
    return box;
}

fn infoRow(group: *gtk.AdwPreferencesGroup, title: [:0]const u8, subtitle: [:0]const u8) *gtk.AdwActionRow {
    const row = gtk.adw_action_row_new();
    gtk.adw_preferences_row_set_title(@ptrCast(row), title);
    if (subtitle.len > 0) gtk.adw_action_row_set_subtitle(row, subtitle);
    gtk.adw_preferences_group_add(group, @ptrCast(row));
    return row;
}

fn tabBox() *gtk.GtkBox {
    const box = gtk.gtk_box_new(gtk.ORIENTATION_VERTICAL, 18);
    gtk.gtk_widget_set_margin_top(@ptrCast(box), 12);
    return box;
}

// ---------------------------------------------------------------------
// Bluetooth Audio tab
// ---------------------------------------------------------------------

var g_bt_list: ?*gtk.GtkListBox = null;
var g_bt_sig: u64 = 0;
var g_bt_rows: [MAX_CARDS]?*gtk.AdwComboRow = @splat(null);
var g_bt_index: [MAX_CARDS]u32 = @splat(0);
var g_bt_card_sig: [MAX_CARDS]u64 = @splat(0);
var g_bt_count: usize = 0;
var g_bt_none_row: ?*gtk.AdwActionRow = null;

/// Battery by Bluetooth address, from bluetoothctl (null: not reported).
const MAX_BT = 8;
var g_batt_addr: [MAX_BT][17]u8 = undefined;
var g_batt_val: [MAX_BT]?u8 = @splat(null);
var g_batt_n: usize = 0;
var g_batt_query: [17]u8 = undefined;
var g_batt_busy = false;
var g_batt_next: usize = 0;

fn batteryFor(addr: []const u8) ?u8 {
    for (0..g_batt_n) |i| if (std.ascii.eqlIgnoreCase(&g_batt_addr[i], addr)) return g_batt_val[i];
    return null;
}

fn renderBtSubtitle(row: *gtk.AdwComboRow, c: audio.Card) void {
    var b: [200]u8 = undefined;
    var codec: []const u8 = "";
    for (g_snap.sinks) |d| {
        if (d.bluetooth and std.mem.eql(u8, d.bt_address, c.bt_address) and d.codec.len > 0) codec = d.codec;
    }
    var cb: [16]u8 = undefined;
    const codec_up = std.ascii.upperString(&cb, codec[0..@min(codec.len, cb.len)]);
    const text = if (batteryFor(c.bt_address)) |pct|
        (if (codec.len > 0)
            std.fmt.bufPrint(&b, "Battery {d}% \u{00b7} {s}", .{ pct, codec_up })
        else
            std.fmt.bufPrint(&b, "Battery {d}%", .{pct})) catch ""
    else if (codec.len > 0)
        std.fmt.bufPrint(&b, "Codec {s}", .{codec_up}) catch ""
    else
        "";
    setRowSubtitle(@ptrCast(row), text);
}

/// One `bluetoothctl info` per connected headset, one at a time, only
/// while the Bluetooth Audio tab is shown.
fn refreshBatteries() void {
    g_batt_next = 0;
    nextBattery();
}

fn nextBattery() void {
    if (g_batt_busy or !btShown()) return;
    var seen: usize = 0;
    for (g_snap.cards) |c| {
        if (!c.bluetooth or !audio.validBtAddress(c.bt_address)) continue;
        if (seen < g_batt_next) {
            seen += 1;
            continue;
        }
        g_batt_next += 1;
        @memcpy(&g_batt_query, c.bt_address[0..17]);
        var ab: [18]u8 = undefined;
        const argv = [_]?[*:0]const u8{ "bluetoothctl", "--timeout", "2", "info", zbuf(&ab, &g_batt_query), null };
        g_batt_busy = run(&argv, onBatteryDone);
        return;
    }
}

fn onBatteryDone(_: bool, out: []const u8) void {
    g_batt_busy = false;
    const v = audio.parseBattery(out);
    var slot: ?usize = null;
    for (0..g_batt_n) |i| if (std.mem.eql(u8, &g_batt_addr[i], &g_batt_query)) {
        slot = i;
    };
    if (slot == null and g_batt_n < MAX_BT) {
        slot = g_batt_n;
        g_batt_n += 1;
    }
    if (slot) |i| {
        g_batt_addr[i] = g_batt_query;
        g_batt_val[i] = v;
    }
    renderProfiles(true);
    nextBattery();
}

fn onManageBluetooth(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    if (on_open_bluetooth) |f| f();
}

fn buildBluetoothTab() *gtk.GtkBox {
    const box = tabBox();
    const group = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(group, "Bluetooth audio devices");
    gtk.adw_preferences_group_set_description(group, "Headphones and speakers connected over Bluetooth, with their profile, codec and battery. Pairing, connecting and forgetting devices are on the Bluetooth page.");
    const manage = gtk.gtk_button_new_with_label("Manage in Bluetooth");
    gtk.gtk_widget_set_valign(@ptrCast(manage), gtk.ALIGN_CENTER);
    _ = gtk.g_signal_connect_data(@ptrCast(manage), "clicked", @ptrCast(&onManageBluetooth), null, null, 0);
    adw_preferences_group_set_header_suffix(@ptrCast(group), @ptrCast(manage));
    g_bt_list = hp.newListBox();
    gtk.gtk_list_box_set_selection_mode(g_bt_list.?, 0);
    gtk.adw_preferences_group_add(group, @ptrCast(g_bt_list.?));
    g_bt_none_row = infoRow(group, "No Bluetooth audio device is connected", "Pair or connect one on the Bluetooth page, or from the Control Center\u{2019}s Bluetooth tile.");
    gtk.gtk_box_append(box, @ptrCast(group));
    return box;
}

// ---------------------------------------------------------------------
// Apps tab
// ---------------------------------------------------------------------

const MAX_APPS = 48;
var g_app_sliders: [MAX_APPS]Slider = @splat(.{});
var g_app_drop: [MAX_APPS]?*anyopaque = @splat(null);
var g_app_drop_sig: [MAX_APPS]u64 = @splat(0);
var g_app_count: usize = 0;
var g_play_list: ?*gtk.GtkListBox = null;
var g_rec_list: ?*gtk.GtkListBox = null;
var g_play_sig: u64 = 1;
var g_rec_sig: u64 = 1;
var g_play_first: usize = 0;
var g_rec_first: usize = 0;
var g_play_n: usize = 0;
var g_rec_n: usize = 0;

fn streamSig(streams: []const audio.Stream) u64 {
    var h = std.hash.Wyhash.init(streams.len);
    for (streams) |s| {
        h.update(std.mem.asBytes(&s.index));
        h.update(s.app);
        h.update(s.detail);
    }
    return h.final();
}

fn buildStreamRow(list: *gtk.GtkListBox, slot: usize, st: audio.Stream, recording: bool) void {
    const outer = gtk.gtk_box_new(gtk.ORIENTATION_VERTICAL, 6);
    gtk.gtk_widget_set_margin_top(@ptrCast(outer), 10);
    gtk.gtk_widget_set_margin_bottom(@ptrCast(outer), 10);
    gtk.gtk_widget_set_margin_start(@ptrCast(outer), 12);
    gtk.gtk_widget_set_margin_end(@ptrCast(outer), 12);

    const top = gtk.gtk_box_new(gtk.ORIENTATION_HORIZONTAL, 12);
    const icon = gtk.gtk_image_new_from_icon_name(if (st.icon.len > 0) blk: {
        var ib: [128]u8 = undefined;
        break :blk zbuf(&ib, st.icon);
    } else if (recording) "audio-input-microphone-symbolic" else "applications-multimedia-symbolic");
    gtk.gtk_image_set_pixel_size(icon, 32);
    gtk.gtk_box_append(top, @ptrCast(icon));
    const names = gtk.gtk_box_new(gtk.ORIENTATION_VERTICAL, 2);
    gtk.gtk_widget_set_hexpand(@ptrCast(names), 1);
    gtk.gtk_widget_set_valign(@ptrCast(names), gtk.ALIGN_CENTER);
    var tb: [160]u8 = undefined;
    const title = gtk.gtk_label_new(zbuf(&tb, st.app));
    gtk.gtk_label_set_xalign(title, 0);
    gtk.gtk_box_append(names, @ptrCast(title));
    if (st.detail.len > 0 or st.corked) {
        var db: [200]u8 = undefined;
        const text = if (st.corked)
            (if (st.detail.len > 0) std.fmt.bufPrint(&db, "{s} \u{00b7} paused", .{st.detail}) catch st.detail else "Paused")
        else
            st.detail;
        var zb: [220]u8 = undefined;
        const sub = gtk.gtk_label_new(zbuf(&zb, text));
        gtk.gtk_label_set_xalign(sub, 0);
        gtk.gtk_widget_add_css_class(@ptrCast(sub), "dim-label");
        gtk.gtk_widget_add_css_class(@ptrCast(sub), "caption");
        gtk.gtk_box_append(names, @ptrCast(sub));
    }
    gtk.gtk_box_append(top, @ptrCast(names));
    const drop = gtk.gtk_drop_down_new_from_strings(null) orelse return;
    gtk.gtk_widget_set_valign(@ptrCast(drop), gtk.ALIGN_CENTER);
    gtk.gtk_widget_set_size_request(@ptrCast(drop), 200, -1);
    gtk_widget_set_tooltip_text(@ptrCast(drop), if (recording) "Record from" else "Play on");
    _ = gtk.g_signal_connect_data(@ptrCast(drop), "notify::selected", @ptrCast(&onMoveSelected), @ptrFromInt(slot + 1), null, 0);
    gtk.gtk_box_append(top, @ptrCast(drop));
    gtk.gtk_box_append(outer, @ptrCast(top));

    const bottom = gtk.gtk_box_new(gtk.ORIENTATION_HORIZONTAL, 6);
    gtk.gtk_widget_set_margin_start(@ptrCast(bottom), 38);
    g_app_sliders[slot] = .{ .kind = if (recording) .recording else .playback };
    buildSlider(&g_app_sliders[slot], bottom);
    gtk.gtk_box_append(outer, @ptrCast(bottom));

    const row = gtk.gtk_list_box_row_new();
    gtk.gtk_list_box_row_set_child(row, @ptrCast(outer));
    gtk.gtk_list_box_row_set_activatable(row, 0);
    gtk.gtk_list_box_append(list, @ptrCast(row));
    g_app_drop[slot] = @ptrCast(drop);
    g_app_drop_sig[slot] = 0;
}

fn emptyRow(list: *gtk.GtkListBox, text: [:0]const u8) void {
    const label = gtk.gtk_label_new(text);
    gtk.gtk_widget_add_css_class(@ptrCast(label), "dim-label");
    gtk.gtk_widget_set_margin_top(@ptrCast(label), 14);
    gtk.gtk_widget_set_margin_bottom(@ptrCast(label), 14);
    const row = gtk.gtk_list_box_row_new();
    gtk.gtk_list_box_row_set_child(row, @ptrCast(label));
    gtk.gtk_list_box_row_set_activatable(row, 0);
    gtk.gtk_list_box_append(list, @ptrCast(row));
}

fn renderApps() void {
    const play = g_snap.playback[0..@min(g_snap.playback.len, MAX_APPS / 2)];
    const rec = g_snap.recording[0..@min(g_snap.recording.len, MAX_APPS / 2)];
    const ps = streamSig(play);
    const rs = streamSig(rec);
    if (ps != g_play_sig or rs != g_rec_sig) {
        g_play_sig = ps;
        g_rec_sig = rs;
        g_play_first = 0;
        g_play_n = play.len;
        g_rec_first = play.len;
        g_rec_n = rec.len;
        g_app_count = play.len + rec.len;
        if (g_play_list) |l| {
            gtk.gtk_list_box_remove_all(l);
            if (play.len == 0) emptyRow(l, "No app is playing sound");
            for (play, 0..) |st, i| buildStreamRow(l, i, st, false);
        }
        if (g_rec_list) |l| {
            gtk.gtk_list_box_remove_all(l);
            if (rec.len == 0) emptyRow(l, "No app is recording");
            for (rec, 0..) |st, i| buildStreamRow(l, play.len + i, st, true);
        }
    }
    var bufs: [MAX_ITEMS][160]u8 = undefined;
    var labels: [MAX_ITEMS][]const u8 = undefined;
    const nsinks = deviceLabels(g_snap.sinks, &bufs, &labels);
    for (play, 0..) |st, i| {
        updateSlider(&g_app_sliders[i], .playback, st.index, st.volume, st.muted);
        if (g_app_drop[i]) |d| setDrop(d, &g_app_drop_sig[i], labels[0..nsinks], targetPos(g_snap.sinks, st.target));
    }
    var sbufs: [MAX_ITEMS][160]u8 = undefined;
    var slabels: [MAX_ITEMS][]const u8 = undefined;
    const nsrc = deviceLabels(g_snap.sources, &sbufs, &slabels);
    for (rec, 0..) |st, i| {
        const slot = play.len + i;
        updateSlider(&g_app_sliders[slot], .recording, st.index, st.volume, st.muted);
        if (g_app_drop[slot]) |d| setDrop(d, &g_app_drop_sig[slot], slabels[0..nsrc], targetPos(g_snap.sources, st.target));
    }
}

fn targetPos(devs: []const audio.Device, target: u32) ?usize {
    for (devs, 0..) |d, i| if (d.index == target) return i;
    return null;
}

fn setDrop(drop: *anyopaque, sig: *u64, labels: []const []const u8, selected: ?usize) void {
    var h = std.hash.Wyhash.init(labels.len);
    for (labels) |l| {
        h.update(l);
        h.update("\x00");
    }
    const new_sig = h.final();
    g_updating = true;
    defer g_updating = false;
    if (new_sig != sig.*) {
        sig.* = new_sig;
        gtk_drop_down_set_model(drop, stringList(labels));
    }
    const pos: c_uint = if (selected) |s| @intCast(s) else INVALID_POSITION;
    if (gtk.gtk_drop_down_get_selected(@ptrCast(drop)) != pos) gtk.gtk_drop_down_set_selected(@ptrCast(drop), pos);
}

fn onMoveSelected(drop: *anyopaque, _: ?*anyopaque, user_data: ?*anyopaque) callconv(.c) void {
    if (g_updating) return;
    const slot = @intFromPtr(user_data) - 1;
    if (slot >= g_app_count) return;
    const recording = slot >= g_rec_first and g_rec_n > 0 and slot - g_rec_first < g_rec_n;
    const s = &g_app_sliders[slot];
    if (s.index == audio.NO_TARGET) return;
    const sel = gtk.gtk_drop_down_get_selected(@ptrCast(drop));
    const devs = if (recording) g_snap.sources else g_snap.sinks;
    if (sel == INVALID_POSITION or sel >= devs.len) return;
    var ib: [16]u8 = undefined;
    var db: [16]u8 = undefined;
    const argv = [_]?[*:0]const u8{
        "pactl",                                                    "--",
        if (recording) "move-source-output" else "move-sink-input", hp.fmtZ(&ib, "{d}", .{s.index}),
        hp.fmtZ(&db, "{d}", .{devs[sel].index}),                    null,
    };
    _ = run(&argv, onActionDone);
}

fn buildAppsTab() *gtk.GtkBox {
    const box = tabBox();
    const play = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(play, "Playback");
    g_play_list = hp.newListBox();
    gtk.gtk_list_box_set_selection_mode(g_play_list.?, 0);
    gtk.adw_preferences_group_add(play, @ptrCast(g_play_list.?));
    gtk.gtk_box_append(box, @ptrCast(play));
    const rec = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(rec, "Recording");
    g_rec_list = hp.newListBox();
    gtk.gtk_list_box_set_selection_mode(g_rec_list.?, 0);
    gtk.adw_preferences_group_add(rec, @ptrCast(g_rec_list.?));
    gtk.gtk_box_append(box, @ptrCast(rec));
    return box;
}

// ---------------------------------------------------------------------
// Engine tab
// ---------------------------------------------------------------------

var g_rate_row: ?*gtk.AdwComboRow = null;
var g_rate_sig: u64 = 0;
var g_force_rate_row: ?*gtk.AdwComboRow = null;
var g_force_rate_sig: u64 = 0;
var g_allowed_row: ?*gtk.AdwComboRow = null;
var g_allowed_sig: u64 = 0;
var g_quantum_row: ?*gtk.AdwComboRow = null;
var g_quantum_sig: u64 = 0;
var g_force_quantum_row: ?*gtk.AdwComboRow = null;
var g_force_quantum_sig: u64 = 0;
var g_latency_row: ?*gtk.AdwActionRow = null;
var g_xrun_row: ?*gtk.AdwActionRow = null;
var g_dsp_row: ?*gtk.AdwActionRow = null;
var g_offset_node_row: ?*gtk.AdwComboRow = null;
var g_offset_node_sig: u64 = 0;
var g_offset_unit_row: ?*gtk.AdwComboRow = null;
var g_offset_spin: ?*gtk.GtkSpinButton = null;
var g_engine_group: ?*gtk.AdwPreferencesGroup = null;

/// The nodes the latency-offset row offers (PipeWire object ids).
var g_offset_ids: [MAX_ITEMS]u32 = undefined;
var g_offset_n: usize = 0;
var g_offset_query_id: u32 = 0;
var g_live_xruns_base: ?u64 = null;

const ENGINE_ARGV = [_]?[*:0]const u8{ "pw-metadata", "-n", "settings", null };

fn scheduleEngineRefresh() void {
    if (g_engine_timer != 0) return;
    g_engine_timer = gtk.g_timeout_add(150, &onEngineTimer, null);
}

fn onEngineTimer(_: ?*anyopaque) callconv(.c) c_int {
    g_engine_timer = 0;
    engineRefresh();
    return 0;
}

fn engineRefresh() void {
    if (g_engine_busy or !engineShown()) return;
    g_engine_busy = run(&ENGINE_ARGV, onEngineDone);
    if (!g_engine_busy) setMessage("pw-metadata could not be started (it comes with PipeWire's tools: pipewire, or pipewire-utils on Fedora).");
}

fn onEngineDone(_: bool, out: []const u8) void {
    g_engine_busy = false;
    g_engine = audio.parseSettings(out);
    renderEngine();
}

fn rateLabel(buf: []u8, r: u32) []const u8 {
    if (r % 1000 == 0) return std.fmt.bufPrint(buf, "{d} kHz", .{r / 1000}) catch "";
    return std.fmt.bufPrint(buf, "{d}.{d} kHz", .{ r / 1000, (r % 1000) / 100 }) catch "";
}

fn quantumLabel(buf: []u8, q: u32, rate: u32) []const u8 {
    const r: f64 = @floatFromInt(if (rate == 0) 48000 else rate);
    const ms = @as(f64, @floatFromInt(q)) * 1000.0 / r;
    return std.fmt.bufPrint(buf, "{d} ({d:.1} ms)", .{ q, ms }) catch "";
}

fn renderEngine() void {
    const e = g_engine;
    const ok = e.ok;
    for ([_]?*gtk.AdwComboRow{ g_rate_row, g_force_rate_row, g_allowed_row, g_quantum_row, g_force_quantum_row }) |r| {
        if (r) |row| gtk.gtk_widget_set_sensitive(@ptrCast(row), if (ok) 1 else 0);
    }
    if (!ok) return;
    var bufs: [MAX_ITEMS][160]u8 = undefined;
    var labels: [MAX_ITEMS][]const u8 = undefined;
    // Default rate: the list, plus the current rate if it isn't in it.
    var n: usize = 0;
    var sel: ?usize = null;
    for (audio.RATES) |r| {
        labels[n] = rateLabel(&bufs[n], r);
        if (r == e.rate) sel = n;
        n += 1;
    }
    if (sel == null and e.rate != 0) {
        labels[n] = rateLabel(&bufs[n], e.rate);
        sel = n;
        n += 1;
    }
    if (g_rate_row) |row| setCombo(row, &g_rate_sig, labels[0..n], sel);

    // Force rate: Off + the list.
    n = 0;
    labels[0] = "Off";
    n = 1;
    sel = if (e.force_rate == 0) 0 else null;
    for (audio.RATES) |r| {
        labels[n] = rateLabel(&bufs[n], r);
        if (r == e.force_rate) sel = n;
        n += 1;
    }
    if (g_force_rate_row) |row| setCombo(row, &g_force_rate_sig, labels[0..n], sel);

    // Allowed rates: presets, plus "Custom" when the list is none of them.
    n = 0;
    for (audio.RATE_PRESETS) |p| {
        labels[n] = p.label;
        n += 1;
    }
    sel = audio.presetFor(e.allowedRates());
    if (sel == null) {
        var w: std.Io.Writer = .fixed(&bufs[n]);
        w.writeAll("Custom:") catch {};
        for (e.allowedRates()) |r| w.print(" {d}", .{r}) catch break;
        labels[n] = w.buffered();
        sel = n;
        n += 1;
    }
    if (g_allowed_row) |row| setCombo(row, &g_allowed_sig, labels[0..n], sel);

    // Quantum and force quantum.
    n = 0;
    sel = null;
    for (audio.QUANTA) |q| {
        labels[n] = quantumLabel(&bufs[n], q, e.rate);
        if (q == e.quantum) sel = n;
        n += 1;
    }
    if (sel == null and e.quantum != 0) {
        labels[n] = quantumLabel(&bufs[n], e.quantum, e.rate);
        sel = n;
        n += 1;
    }
    if (g_quantum_row) |row| setCombo(row, &g_quantum_sig, labels[0..n], sel);
    labels[0] = "Off";
    n = 1;
    sel = if (e.force_quantum == 0) 0 else null;
    for (audio.QUANTA) |q| {
        labels[n] = quantumLabel(&bufs[n], q, e.rate);
        if (q == e.force_quantum) sel = n;
        n += 1;
    }
    if (g_force_quantum_row) |row| setCombo(row, &g_force_quantum_sig, labels[0..n], sel);
    renderOffsetNodes();
}

fn setMeta(key: [*:0]const u8, value: [*:0]const u8) void {
    const argv = [_]?[*:0]const u8{ "pw-metadata", "-n", "settings", "0", key, value, null };
    if (!run(&argv, onMetaDone)) setMessage("pw-metadata could not be started.");
}

fn onMetaDone(ok: bool, out: []const u8) void {
    if (!ok) {
        const t = std.mem.trim(u8, out, " \t\r\n");
        setMessage(if (t.len > 0) t else "PipeWire did not take that setting.");
    }
    scheduleEngineRefresh();
}

const EngineField = enum(usize) { rate = 1, force_rate, allowed, quantum, force_quantum };

fn onEngineSelected(row: *anyopaque, _: ?*anyopaque, user_data: ?*anyopaque) callconv(.c) void {
    if (g_updating) return;
    const f: EngineField = @fromBackingInt(@intCast(@intFromPtr(user_data)));
    const pos = comboSelected(row) orelse return;
    var vb: [128]u8 = undefined;
    switch (f) {
        .rate => if (pos < audio.RATES.len) setMeta("clock.rate", hp.fmtZ(&vb, "{d}", .{audio.RATES[pos]})),
        .force_rate => setMeta("clock.force-rate", if (pos == 0) "0" else if (pos - 1 < audio.RATES.len) hp.fmtZ(&vb, "{d}", .{audio.RATES[pos - 1]}) else return),
        .allowed => if (pos < audio.RATE_PRESETS.len) {
            const v = audio.rateListValue(&vb, audio.RATE_PRESETS[pos].rates) orelse return;
            setMeta("clock.allowed-rates", v.ptr);
        },
        .quantum => if (pos < audio.QUANTA.len) setMeta("clock.quantum", hp.fmtZ(&vb, "{d}", .{audio.QUANTA[pos]})),
        .force_quantum => setMeta("clock.force-quantum", if (pos == 0) "0" else if (pos - 1 < audio.QUANTA.len) hp.fmtZ(&vb, "{d}", .{audio.QUANTA[pos - 1]}) else return),
    }
}

// Live figures -------------------------------------------------------

const TOP_ARGV = [_]?[*:0]const u8{ "pw-top", "-b", "-n", "2", null };

fn onTopTimer(_: ?*anyopaque) callconv(.c) c_int {
    if (!engineShown()) {
        g_top_timer = 0;
        return 0;
    }
    sampleTop();
    return 1;
}

fn sampleTop() void {
    if (g_top_busy) return;
    g_top_busy = run(&TOP_ARGV, onTopDone);
}

fn onTopDone(_: bool, out: []const u8) void {
    g_top_busy = false;
    var focus: []const u8 = "";
    if (defaultPos(g_snap.sinks)) |i| focus = g_snap.sinks[i].name;
    const live = audio.parsePwTop(out, focus);
    var b: [256]u8 = undefined;
    if (!live.ok) {
        if (g_latency_row) |r| setRowSubtitle(r, "pw-top gave no reading");
        return;
    }
    if (g_latency_row) |r| {
        // The driver by its description when it is a device on this page.
        var driver = live.driverName();
        for ([_][]const audio.Device{ g_snap.sinks, g_snap.sources }) |devs| {
            for (devs) |d| if (std.mem.eql(u8, d.name, live.driverName())) {
                driver = d.description;
            };
        }
        // The format is the one the device really runs at, whatever a
        // config asked for.
        const fmt = live.formatName();
        const t = if (live.quantum > 0 and fmt.len > 0)
            std.fmt.bufPrint(&b, "{d:.1} ms ({d} samples at {d} Hz), driven by {s} in {s}", .{ live.latencyMs(), live.quantum, live.rate, driver, fmt }) catch ""
        else if (live.quantum > 0)
            std.fmt.bufPrint(&b, "{d:.1} ms ({d} samples at {d} Hz), driven by {s}", .{ live.latencyMs(), live.quantum, live.rate, driver }) catch ""
        else
            "Nothing is playing: every device is suspended";
        setRowSubtitle(r, t);
    }
    if (g_xrun_row) |r| {
        // pw-top's ERR is counted since each node started: show how many
        // happened while this tab has been open, too.
        const base = g_live_xruns_base orelse blk: {
            g_live_xruns_base = live.xruns;
            break :blk live.xruns;
        };
        const since = if (live.xruns >= base) live.xruns - base else 0;
        setRowSubtitle(r, std.fmt.bufPrint(&b, "{d} in total, {d} since this tab opened", .{ live.xruns, since }) catch "");
    }
    if (g_dsp_row) |r| {
        const t = if (live.quantum > 0) std.fmt.bufPrint(&b, "{d:.1} %", .{live.dsp_load}) catch "" else "\u{2014}";
        setRowSubtitle(r, t);
    }
}

// Latency offset -----------------------------------------------------

fn renderOffsetNodes() void {
    const row = g_offset_node_row orelse return;
    var bufs: [MAX_ITEMS][160]u8 = undefined;
    var labels: [MAX_ITEMS][]const u8 = undefined;
    var n: usize = 0;
    var prev_sel: ?usize = null;
    const old = comboSelected(@ptrCast(row));
    const old_id: u32 = if (old) |o| (if (o < g_offset_n) g_offset_ids[o] else 0) else 0;
    for ([_][]const audio.Device{ g_snap.sinks, g_snap.sources }, 0..) |devs, k| {
        for (devs) |d| {
            if (d.object_id == 0 or n == MAX_ITEMS) continue;
            labels[n] = std.fmt.bufPrint(&bufs[n], "{s}: {s}", .{ if (k == 0) "Output" else "Input", d.description }) catch d.description;
            g_offset_ids[n] = d.object_id;
            if (d.object_id == old_id) prev_sel = n;
            n += 1;
        }
    }
    g_offset_n = n;
    setCombo(row, &g_offset_node_sig, labels[0..n], prev_sel orelse (if (n > 0) @as(?usize, 0) else null));
    if (old == null and n > 0) queryOffset();
}

fn selectedOffsetNode() ?u32 {
    const row = g_offset_node_row orelse return null;
    const pos = comboSelected(@ptrCast(row)) orelse return null;
    if (pos >= g_offset_n) return null;
    return g_offset_ids[pos];
}

fn offsetUnit() audio.OffsetUnit {
    const row = g_offset_unit_row orelse return .frames;
    return if (gtk.adw_combo_row_get_selected(row) == 1) .ns else .frames;
}

fn queryOffset() void {
    const id = selectedOffsetNode() orelse return;
    g_offset_query_id = id;
    var ib: [16]u8 = undefined;
    const argv = [_]?[*:0]const u8{ "pw-cli", "e", hp.fmtZ(&ib, "{d}", .{id}), "ProcessLatency", null };
    _ = run(&argv, onOffsetRead);
}

fn onOffsetRead(_: bool, out: []const u8) void {
    if (selectedOffsetNode() != g_offset_query_id) return;
    const o = audio.parseProcessLatency(out);
    g_updating = true;
    defer g_updating = false;
    if (o.ns != 0) {
        if (g_offset_unit_row) |r| gtk.adw_combo_row_set_selected(r, 1);
        setOffsetRange(.ns);
        if (g_offset_spin) |s| gtk.gtk_spin_button_set_value(s, @floatFromInt(o.ns));
    } else {
        if (g_offset_unit_row) |r| gtk.adw_combo_row_set_selected(r, 0);
        setOffsetRange(.frames);
        if (g_offset_spin) |s| gtk.gtk_spin_button_set_value(s, @floatFromInt(o.frames));
    }
}

extern "c" fn gtk_spin_button_set_range(spin: *anyopaque, min: f64, max: f64) void;
extern "c" fn gtk_spin_button_set_increments(spin: *anyopaque, step: f64, page: f64) void;

fn setOffsetRange(unit: audio.OffsetUnit) void {
    const s = g_offset_spin orelse return;
    switch (unit) {
        // A second either way, at 192 kHz.
        .frames => {
            gtk_spin_button_set_range(@ptrCast(s), -192000, 192000);
            gtk_spin_button_set_increments(@ptrCast(s), 32, 256);
        },
        .ns => {
            gtk_spin_button_set_range(@ptrCast(s), -1_000_000_000, 1_000_000_000);
            gtk_spin_button_set_increments(@ptrCast(s), 100_000, 1_000_000);
        },
    }
}

fn onOffsetNodeSelected(_: *anyopaque, _: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    if (g_updating) return;
    queryOffset();
}

fn onOffsetUnitSelected(_: *anyopaque, _: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    if (g_updating) return;
    setOffsetRange(offsetUnit());
}

fn onOffsetApply(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    const id = selectedOffsetNode() orelse return;
    const spin = g_offset_spin orelse return;
    const v: i64 = @intFromFloat(@round(hg.gtk_spin_button_get_value(spin)));
    var ib: [16]u8 = undefined;
    var vb: [64]u8 = undefined;
    const value = audio.processLatencyValue(&vb, v, offsetUnit()) orelse return;
    const argv = [_]?[*:0]const u8{ "pw-cli", "s", hp.fmtZ(&ib, "{d}", .{id}), "ProcessLatency", value.ptr, null };
    if (!run(&argv, onOffsetSet)) setMessage("pw-cli could not be started.");
}

fn onOffsetSet(ok: bool, out: []const u8) void {
    // pw-cli prints errors but still exits 0 on some of them.
    const t = std.mem.trim(u8, out, " \t\r\n");
    if (!ok or std.mem.indexOf(u8, t, "error") != null) setMessage(if (t.len > 0) t else "PipeWire did not take the offset.");
    queryOffset();
}

var g_reset_pending: usize = 0;
var g_reset_failed: usize = 0;

fn onOffsetResetAll(_: *gtk.GtkButton, _: ?*anyopaque) callconv(.c) void {
    g_reset_pending = 0;
    g_reset_failed = 0;
    var ib: [16]u8 = undefined;
    var vb: [64]u8 = undefined;
    const value = audio.processLatencyValue(&vb, 0, .frames) orelse return;
    for (g_offset_ids[0..g_offset_n]) |id| {
        const argv = [_]?[*:0]const u8{ "pw-cli", "s", hp.fmtZ(&ib, "{d}", .{id}), "ProcessLatency", value.ptr, null };
        if (run(&argv, onResetOne)) g_reset_pending += 1;
    }
}

fn onResetOne(ok: bool, out: []const u8) void {
    if (!ok or std.mem.indexOf(u8, out, "error") != null) g_reset_failed += 1;
    if (g_reset_pending > 0) g_reset_pending -= 1;
    if (g_reset_pending == 0) {
        if (g_reset_failed > 0) {
            var b: [120]u8 = undefined;
            setMessage(std.fmt.bufPrint(&b, "{d} device(s) did not take the reset.", .{g_reset_failed}) catch "");
        } else setMessage("Every latency offset is back to 0.");
        queryOffset();
    }
}

// Restarts -----------------------------------------------------------

const RESTART_WP = [_]?[*:0]const u8{ "systemctl", "--user", "restart", "wireplumber.service", null };
const RESTART_PW = [_]?[*:0]const u8{ "systemctl", "--user", "restart", "pipewire.service", "pipewire-pulse.service", "wireplumber.service", null };

fn onRestartResponse(_: *anyopaque, response: [*:0]const u8, user_data: ?*anyopaque) callconv(.c) void {
    if (!std.mem.eql(u8, std.mem.span(response), "restart")) return;
    const pipewire = user_data != null;
    setMessage(if (pipewire) "Restarting PipeWire\u{2026}" else "Restarting WirePlumber\u{2026}");
    if (!run(if (pipewire) &RESTART_PW else &RESTART_WP, onRestartDone)) setMessage("systemctl could not be started.");
}

fn onRestartDone(ok: bool, out: []const u8) void {
    const t = std.mem.trim(u8, out, " \t\r\n");
    setMessage(if (ok) "Restarted." else if (t.len > 0) t else "The restart did not work.");
    g_live_xruns_base = null;
    scheduleRefresh();
    scheduleEngineRefresh();
}

fn onRestartClicked(_: *gtk.GtkButton, user_data: ?*anyopaque) callconv(.c) void {
    const pipewire = user_data != null;
    const dialog = adw_alert_dialog_new(
        if (pipewire) "Restart PipeWire?" else "Restart WirePlumber?",
        if (pipewire)
            "All sound stops for a moment, apps that are playing may need to be restarted, and the engine settings on this page go back to their defaults."
        else
            "Sound stops for a moment while devices and routing are set up again.",
    );
    adw_alert_dialog_add_response(dialog, "cancel", "Cancel");
    adw_alert_dialog_add_response(dialog, "restart", "Restart");
    adw_alert_dialog_set_response_appearance(dialog, "restart", ADW_RESPONSE_DESTRUCTIVE);
    adw_alert_dialog_set_default_response(dialog, "cancel");
    adw_alert_dialog_set_close_response(dialog, "cancel");
    _ = gtk.g_signal_connect_data(dialog, "response", @ptrCast(&onRestartResponse), user_data, null, 0);
    if (parent_window) |w| hg.adw_dialog_present(@ptrCast(dialog), w);
}

fn buildEngineTab() *gtk.GtkBox {
    const box = tabBox();

    const clock = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(clock, "Clock");
    gtk.adw_preferences_group_set_description(clock, "PipeWire's runtime settings. They apply at once and last until PipeWire restarts; nothing is written to its configuration.");
    g_rate_row = comboRow(clock, "Default rate", "The rate the graph runs at when nothing asks for another", @ptrCast(&onEngineSelected), @ptrFromInt(@backingInt(EngineField.rate)));
    g_allowed_row = comboRow(clock, "Allowed rates", "Rates the graph may switch to, to match what is playing", @ptrCast(&onEngineSelected), @ptrFromInt(@backingInt(EngineField.allowed)));
    g_force_rate_row = comboRow(clock, "Force graph rate", "Run at this rate whatever is playing", @ptrCast(&onEngineSelected), @ptrFromInt(@backingInt(EngineField.force_rate)));
    g_quantum_row = comboRow(clock, "Default quantum", "Samples per cycle: lower is less latency, higher is safer from crackles", @ptrCast(&onEngineSelected), @ptrFromInt(@backingInt(EngineField.quantum)));
    g_force_quantum_row = comboRow(clock, "Force quantum", "Use this quantum whatever apps ask for", @ptrCast(&onEngineSelected), @ptrFromInt(@backingInt(EngineField.force_quantum)));
    g_engine_group = clock;
    gtk.gtk_box_append(box, @ptrCast(clock));

    const live = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(live, "Live");
    gtk.adw_preferences_group_set_description(live, "Measured once a second with pw-top while this tab is open.");
    g_latency_row = infoRow(live, "Latency", "Measuring\u{2026}");
    g_xrun_row = infoRow(live, "Xruns", "Measuring\u{2026}");
    g_dsp_row = infoRow(live, "DSP load", "Measuring\u{2026}");
    gtk.gtk_box_append(box, @ptrCast(live));

    const offset = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(offset, "Latency offset");
    gtk.adw_preferences_group_set_description(offset, "Delays what PipeWire reports for one device, so apps can line up its sound with the picture (a Bluetooth speaker, for example). Runtime only.");
    g_offset_node_row = comboRow(offset, "Device", null, @ptrCast(&onOffsetNodeSelected), null);
    {
        const labels = [_][*:0]const u8{ "Frames", "Nanoseconds" };
        var arr: [3]?[*:0]const u8 = .{ labels[0], labels[1], null };
        const row = gtk.adw_combo_row_new();
        gtk.adw_preferences_row_set_title(@ptrCast(row), "Unit");
        gtk.adw_combo_row_set_model(row, @ptrCast(gtk.gtk_string_list_new(@ptrCast(&arr))));
        _ = gtk.g_signal_connect_data(@ptrCast(row), "notify::selected", @ptrCast(&onOffsetUnitSelected), null, null, 0);
        gtk.adw_preferences_group_add(offset, @ptrCast(row));
        g_offset_unit_row = row;
    }
    {
        const row = gtk.adw_action_row_new();
        gtk.adw_preferences_row_set_title(@ptrCast(row), "Offset");
        const spin = gtk.gtk_spin_button_new_with_range(-192000, 192000, 32);
        gtk.gtk_widget_set_valign(@ptrCast(spin), gtk.ALIGN_CENTER);
        gtk.gtk_spin_button_set_value(spin, 0);
        gtk.adw_action_row_add_suffix(row, @ptrCast(spin));
        const apply = gtk.gtk_button_new_with_label("Apply");
        gtk.gtk_widget_set_valign(@ptrCast(apply), gtk.ALIGN_CENTER);
        gtk.gtk_widget_add_css_class(@ptrCast(apply), "suggested-action");
        _ = gtk.g_signal_connect_data(@ptrCast(apply), "clicked", @ptrCast(&onOffsetApply), null, null, 0);
        gtk.adw_action_row_add_suffix(row, @ptrCast(apply));
        gtk.adw_preferences_group_add(offset, @ptrCast(row));
        g_offset_spin = spin;
    }
    {
        const row = gtk.adw_action_row_new();
        gtk.adw_preferences_row_set_title(@ptrCast(row), "Reset all");
        gtk.adw_action_row_set_subtitle(row, "Sets every device's offset back to 0");
        hp.addRowButton(row, "Reset", @ptrCast(&onOffsetResetAll), null);
        gtk.adw_preferences_group_add(offset, @ptrCast(row));
    }
    gtk.gtk_box_append(box, @ptrCast(offset));

    const svc = gtk.adw_preferences_group_new();
    gtk.adw_preferences_group_set_title(svc, "Services");
    {
        const row = gtk.adw_action_row_new();
        gtk.adw_preferences_row_set_title(@ptrCast(row), "Restart WirePlumber");
        gtk.adw_action_row_set_subtitle(row, "Sets up devices and routing again, e.g. after a device stopped appearing");
        const btn = gtk.gtk_button_new_with_label("Restart\u{2026}");
        gtk.gtk_widget_set_valign(@ptrCast(btn), gtk.ALIGN_CENTER);
        _ = gtk.g_signal_connect_data(@ptrCast(btn), "clicked", @ptrCast(&onRestartClicked), null, null, 0);
        gtk.adw_action_row_add_suffix(row, @ptrCast(btn));
        gtk.adw_preferences_group_add(svc, @ptrCast(row));
    }
    {
        const row = gtk.adw_action_row_new();
        gtk.adw_preferences_row_set_title(@ptrCast(row), "Restart PipeWire");
        gtk.adw_action_row_set_subtitle(row, "Restarts the whole sound server and resets the engine settings above");
        const btn = gtk.gtk_button_new_with_label("Restart\u{2026}");
        gtk.gtk_widget_set_valign(@ptrCast(btn), gtk.ALIGN_CENTER);
        gtk.gtk_widget_add_css_class(@ptrCast(btn), "destructive-action");
        _ = gtk.g_signal_connect_data(@ptrCast(btn), "clicked", @ptrCast(&onRestartClicked), @ptrFromInt(1), null, 0);
        gtk.adw_action_row_add_suffix(row, @ptrCast(btn));
        gtk.adw_preferences_group_add(svc, @ptrCast(row));
    }
    gtk.gtk_box_append(box, @ptrCast(svc));
    return box;
}

// ---------------------------------------------------------------------
// The page
// ---------------------------------------------------------------------

fn render() void {
    if (!g_built) return;
    renderDevices();
    renderProfiles(true);
    renderApps();
    if (engineShown()) renderOffsetNodes();
    if (btShown()) refreshBatteries();
}

/// The page's content, made on its first showing.
fn buildContent() void {
    const outer = g_page orelse return;
    g_built = true;

    const stack = adw_view_stack_new();
    _ = adw_view_stack_add_titled_with_icon(stack, @ptrCast(buildDevicesTab()), "devices", "Devices", "audio-speakers-symbolic");
    _ = adw_view_stack_add_titled_with_icon(stack, @ptrCast(buildBluetoothTab()), "bluetooth", "Bluetooth Audio", "bluetooth-symbolic");
    _ = adw_view_stack_add_titled_with_icon(stack, @ptrCast(buildAppsTab()), "apps", "Apps", "view-app-grid-symbolic");
    _ = adw_view_stack_add_titled_with_icon(stack, @ptrCast(buildEngineTab()), "engine", "Engine", "preferences-system-symbolic");
    for (TABS) |t| {
        if (std.ascii.eqlIgnoreCase(t, start_tab)) adw_view_stack_set_visible_child_name(stack, t);
    }
    _ = gtk.g_signal_connect_data(stack, "notify::visible-child-name", @ptrCast(&onStackChanged), null, null, 0);
    g_stack = stack;

    const switcher = adw_view_switcher_new();
    adw_view_switcher_set_policy(switcher, ADW_VIEW_SWITCHER_POLICY_WIDE);
    adw_view_switcher_set_stack(switcher, stack);
    gtk.gtk_widget_set_halign(switcher, gtk.ALIGN_CENTER);

    gtk.gtk_box_append(outer, switcher);
    gtk.gtk_box_append(outer, stack);

    const message = gtk.gtk_label_new("");
    gtk.gtk_label_set_wrap(message, 1);
    gtk.gtk_label_set_xalign(message, 0.5);
    gtk.gtk_widget_add_css_class(@ptrCast(message), "dim-label");
    gtk.gtk_box_append(outer, @ptrCast(message));
    g_message = message;
    setVisible(@ptrCast(message), false);
    setSliderEnabled(&g_out_slider, false);
    setSliderEnabled(&g_in_slider, false);
}

/// The (empty) page box for the Settings stack. Its content is made, and
/// PipeWire is asked, only once it is shown.
pub fn build() *gtk.GtkBox {
    const outer = hp.pageBox();
    g_page = outer;
    _ = gtk.g_signal_connect_data(@ptrCast(outer), "map", @ptrCast(&onMap), null, null, 0);
    _ = gtk.g_signal_connect_data(@ptrCast(outer), "unmap", @ptrCast(&onUnmap), null, null, 0);
    return outer;
}

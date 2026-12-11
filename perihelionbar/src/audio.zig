//! Settings > System > Sound: the pure half. Parses what the page's tools
//! print and builds the values it hands back to them; no processes, no GTK.
//!
//!   pactl -f json info / list sinks|sources|sink-inputs|source-outputs|cards
//!   pw-metadata -n settings          (the engine's runtime clock settings)
//!   pw-top -b -n 2                   (latency, xruns and DSP load)
//!   pw-cli e <id> ProcessLatency     (a node's latency offset)
//!   bluetoothctl info <address>      (a headset's battery)
//!
//! Every parse takes an allocator for the strings it keeps (the page hands
//! in an arena per refresh) and reads anything it doesn't understand as
//! "not there". Tests run against fixtures captured from a real PipeWire
//! 1.6 session (tests/fixtures/audio, capture.sh) plus hand-written ones
//! for hardware that wasn't plugged in (*-synthetic.*).
//! `zig build test-audio`.

const std = @import("std");

/// pactl's 100%: PA_VOLUME_NORM.
pub const VOLUME_NORM: u32 = 65536;
/// "Allow volume above 100%" raises the sliders' end to this.
pub const OVER_AMP_MAX: u16 = 150;
/// Most channels kept per device or stream (PipeWire allows 64; real
/// devices and streams here have 1 to 8).
pub const MAX_CHANNELS = 16;

pub const Device = struct {
    /// pactl's index (what pactl's set-* commands take).
    index: u32 = 0,
    /// PipeWire's object id (what pw-cli and pw-top use), 0 when unknown.
    object_id: u32 = 0,
    name: []const u8 = "",
    description: []const u8 = "",
    volume: Volume = .{},
    muted: bool = false,
    is_default: bool = false,
    /// A software device: Easy Effects, a loopback, a null sink.
    virtual: bool = false,
    bluetooth: bool = false,
    bt_address: []const u8 = "",
    /// Bluetooth codec ("aac", "sbc", "ldac"), "" otherwise.
    codec: []const u8 = "",
};

pub const Stream = struct {
    index: u32 = 0,
    object_id: u32 = 0,
    /// What the row is called: the application, else the stream's media
    /// name, else its node name.
    app: []const u8 = "",
    /// The stream's media name when it adds something to `app` (a tab's
    /// title, "Lo-fi radio"), else "".
    detail: []const u8 = "",
    icon: []const u8 = "",
    /// pactl index of the sink or source it plays to / records from;
    /// NO_TARGET when it isn't connected.
    target: u32 = NO_TARGET,
    volume: Volume = .{},
    muted: bool = false,
    corked: bool = false,
};

pub const NO_TARGET: u32 = std.math.maxInt(u32);

pub const Profile = struct {
    name: []const u8 = "",
    description: []const u8 = "",
    available: bool = true,
};

pub const Card = struct {
    index: u32 = 0,
    name: []const u8 = "",
    description: []const u8 = "",
    active_profile: []const u8 = "",
    profiles: []const Profile = &.{},
    bluetooth: bool = false,
    bt_address: []const u8 = "",
};

/// Per-channel raw volumes, kept so a slider move scales every channel by
/// the same factor (a 5.1 stream whose surround channels sit at 0 keeps
/// them at 0) instead of flattening them.
pub const Volume = struct {
    raw: [MAX_CHANNELS]u32 = @splat(0),
    n: u8 = 0,

    /// The loudest channel as a percentage, what pavucontrol shows.
    pub fn percent(self: Volume) u16 {
        var max: u32 = 0;
        for (self.raw[0..self.n]) |v| max = @max(max, v);
        return rawToPercent(max);
    }
};

pub fn rawToPercent(raw: u32) u16 {
    const p = (@as(u64, raw) * 100 + VOLUME_NORM / 2) / VOLUME_NORM;
    return @intCast(@min(p, std.math.maxInt(u16)));
}

pub fn percentToRaw(pct: u16) u32 {
    return @intCast((@as(u64, pct) * VOLUME_NORM + 50) / 100);
}

pub const Info = struct {
    default_sink: []const u8 = "",
    default_source: []const u8 = "",
    server: []const u8 = "",
};

/// Everything one refresh learned. Slices point into the allocator the
/// parse was given.
pub const Snapshot = struct {
    info: Info = .{},
    sinks: []const Device = &.{},
    sources: []const Device = &.{},
    playback: []const Stream = &.{},
    recording: []const Stream = &.{},
    cards: []const Card = &.{},
    /// False when pactl's output could not be read at all (no server).
    ok: bool = false,

    pub fn sinkByIndex(self: Snapshot, index: u32) ?Device {
        for (self.sinks) |d| if (d.index == index) return d;
        return null;
    }
    pub fn sourceByIndex(self: Snapshot, index: u32) ?Device {
        for (self.sources) |d| if (d.index == index) return d;
        return null;
    }
};

// ---------------------------------------------------------------------
// The refresh script's sections
// ---------------------------------------------------------------------

/// The page runs every pactl listing in one /bin/sh (a fixed script, no
/// names in it), each preceded by a "@@<what>" line.
pub const REFRESH_SCRIPT =
    \\for w in info sinks sources sink-inputs source-outputs cards; do
    \\  printf '\n@@%s\n' "$w"
    \\  if [ "$w" = info ]; then pactl -f json info; else pactl -f json list "$w"; fi
    \\done
;

pub const Section = enum { info, sinks, sources, @"sink-inputs", @"source-outputs", cards };

/// The text between "@@<section>" and the next "@@" line, or "".
pub fn section(text: []const u8, which: Section) []const u8 {
    var tag_buf: [32]u8 = undefined;
    const tag = std.fmt.bufPrint(&tag_buf, "\n@@{s}\n", .{@tagName(which)}) catch return "";
    const at = std.mem.indexOf(u8, text, tag) orelse return "";
    const start = at + tag.len;
    const end = std.mem.indexOfPos(u8, text, start, "\n@@") orelse text.len;
    return text[start..end];
}

/// Parses all of REFRESH_SCRIPT's output.
pub fn parseAll(alloc: std.mem.Allocator, text: []const u8) Snapshot {
    var snap: Snapshot = .{};
    snap.info = parseInfo(alloc, section(text, .info)) orelse return snap;
    snap.ok = true;
    snap.sinks = parseDevices(alloc, section(text, .sinks), .sink, snap.info.default_sink);
    snap.sources = parseDevices(alloc, section(text, .sources), .source, snap.info.default_source);
    snap.playback = parseStreams(alloc, section(text, .@"sink-inputs"), .playback);
    snap.recording = parseStreams(alloc, section(text, .@"source-outputs"), .recording);
    snap.cards = parseCards(alloc, section(text, .cards));
    return snap;
}

// ---------------------------------------------------------------------
// pactl -f json
// ---------------------------------------------------------------------

const Value = std.json.Value;

fn parseJson(alloc: std.mem.Allocator, text: []const u8) ?Value {
    const t = std.mem.trim(u8, text, " \t\r\n");
    if (t.len == 0) return null;
    return std.json.parseFromSliceLeaky(Value, alloc, t, .{}) catch null;
}

fn field(v: Value, key: []const u8) ?Value {
    return switch (v) {
        .object => |o| o.get(key),
        else => null,
    };
}

fn str(v: ?Value) []const u8 {
    const x = v orelse return "";
    return switch (x) {
        .string => |s| s,
        else => "",
    };
}

fn int(v: ?Value) ?i64 {
    const x = v orelse return null;
    return switch (x) {
        .integer => |i| i,
        .float => |f| if (std.math.isFinite(f)) @intFromFloat(f) else null,
        .string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}

fn boolean(v: ?Value) bool {
    const x = v orelse return false;
    return switch (x) {
        .bool => |b| b,
        .string => |s| std.mem.eql(u8, s, "true") or std.mem.eql(u8, s, "yes") or std.mem.eql(u8, s, "1"),
        else => false,
    };
}

fn indexOf(v: ?Value) u32 {
    const i = int(v) orelse return NO_TARGET;
    if (i < 0 or i >= NO_TARGET) return NO_TARGET;
    return @intCast(i);
}

fn prop(item: Value, key: []const u8) ?Value {
    const props = field(item, "properties") orelse return null;
    return field(props, key);
}

fn propStr(item: Value, key: []const u8) []const u8 {
    return str(prop(item, key));
}

fn dupe(alloc: std.mem.Allocator, s: []const u8) []const u8 {
    return alloc.dupe(u8, s) catch "";
}

fn parseVolume(v: ?Value) Volume {
    var out: Volume = .{};
    const obj = switch (v orelse return out) {
        .object => |o| o,
        else => return out,
    };
    var it = obj.iterator();
    while (it.next()) |e| {
        if (out.n == MAX_CHANNELS) break;
        const raw = int(field(e.value_ptr.*, "value")) orelse continue;
        out.raw[out.n] = @intCast(std.math.clamp(raw, 0, std.math.maxInt(u32)));
        out.n += 1;
    }
    return out;
}

pub fn parseInfo(alloc: std.mem.Allocator, text: []const u8) ?Info {
    const v = parseJson(alloc, text) orelse return null;
    if (v != .object) return null;
    return .{
        .default_sink = dupe(alloc, str(field(v, "default_sink_name"))),
        .default_source = dupe(alloc, str(field(v, "default_source_name"))),
        .server = dupe(alloc, str(field(v, "server_name"))),
    };
}

pub const DeviceKind = enum { sink, source };

/// Sinks or sources, in pactl's order. Monitors ("Monitor of …") are left
/// out of the sources: they are recordings of an output, not inputs.
/// Virtual devices (Easy Effects, loopbacks, null sinks) stay in.
pub fn parseDevices(alloc: std.mem.Allocator, text: []const u8, kind: DeviceKind, default_name: []const u8) []const Device {
    const v = parseJson(alloc, text) orelse return &.{};
    const items = switch (v) {
        .array => |a| a.items,
        else => return &.{},
    };
    const out = alloc.alloc(Device, items.len) catch return &.{};
    var n: usize = 0;
    for (items) |item| {
        if (item != .object) continue;
        const name = str(field(item, "name"));
        if (name.len == 0) continue;
        if (kind == .source and isMonitor(item, name)) continue;
        const api = propStr(item, "device.api");
        const bt = std.mem.eql(u8, api, "bluez5") or std.mem.startsWith(u8, name, "bluez_");
        var desc = str(field(item, "description"));
        if (desc.len == 0) desc = propStr(item, "node.description");
        if (desc.len == 0) desc = name;
        out[n] = .{
            .index = indexOf(field(item, "index")),
            .object_id = @intCast(@max(0, @min(int(prop(item, "object.id")) orelse 0, std.math.maxInt(u32)))),
            .name = dupe(alloc, name),
            .description = dupe(alloc, desc),
            .volume = parseVolume(field(item, "volume")),
            .muted = boolean(field(item, "mute")),
            .is_default = std.mem.eql(u8, name, default_name),
            .virtual = isVirtual(item, api),
            .bluetooth = bt,
            .bt_address = dupe(alloc, propStr(item, "api.bluez5.address")),
            .codec = dupe(alloc, propStr(item, "api.bluez5.codec")),
        };
        n += 1;
    }
    return out[0..n];
}

fn isMonitor(item: Value, name: []const u8) bool {
    if (std.mem.eql(u8, propStr(item, "device.class"), "monitor")) return true;
    // In `list sources`, pactl's JSON calls the monitored sink
    // "monitor_source" (set only on monitors).
    if (str(field(item, "monitor_source")).len > 0) return true;
    return std.mem.endsWith(u8, name, ".monitor");
}

fn isVirtual(item: Value, api: []const u8) bool {
    if (boolean(prop(item, "node.virtual"))) return true;
    if (std.mem.indexOf(u8, propStr(item, "factory.name"), "null-audio-sink") != null) return true;
    if (std.mem.endsWith(u8, propStr(item, "media.class"), "/Virtual")) return true;
    return api.len == 0 and prop(item, "device.id") == null;
}

pub const StreamKind = enum { playback, recording };

/// Application streams. Streams that belong to a filter or loopback
/// (node.virtual, as Easy Effects' own and the UR-RT2 mic loopback's
/// capture side are) are left out: they are plumbing, not apps, and
/// moving them would break the filter.
pub fn parseStreams(alloc: std.mem.Allocator, text: []const u8, kind: StreamKind) []const Stream {
    const v = parseJson(alloc, text) orelse return &.{};
    const items = switch (v) {
        .array => |a| a.items,
        else => return &.{},
    };
    const out = alloc.alloc(Stream, items.len) catch return &.{};
    var n: usize = 0;
    for (items) |item| {
        if (item != .object) continue;
        if (boolean(prop(item, "node.virtual"))) continue;
        if (std.mem.eql(u8, propStr(item, "stream.monitor"), "true")) continue;
        const media = propStr(item, "media.name");
        var app = propStr(item, "application.name");
        var detail = media;
        if (app.len == 0) {
            app = if (media.len > 0) media else propStr(item, "node.name");
            detail = "";
        }
        if (app.len == 0) continue;
        if (std.mem.eql(u8, detail, app) or isGenericMediaName(detail)) detail = "";
        out[n] = .{
            .index = indexOf(field(item, "index")),
            .object_id = @intCast(@max(0, @min(int(prop(item, "object.id")) orelse 0, std.math.maxInt(u32)))),
            .app = dupe(alloc, app),
            .detail = dupe(alloc, detail),
            .icon = dupe(alloc, propStr(item, "application.icon_name")),
            .target = indexOf(field(item, if (kind == .playback) "sink" else "source")),
            .volume = parseVolume(field(item, "volume")),
            .muted = boolean(field(item, "mute")),
            .corked = boolean(field(item, "corked")),
        };
        n += 1;
    }
    return out[0..n];
}

/// Media names that say nothing about the stream ("Playback", "audio
/// stream #3", "RecordStream").
fn isGenericMediaName(s: []const u8) bool {
    const generic = [_][]const u8{ "Playback", "playback", "Playback Stream", "RecordStream", "Record Stream", "Capture", "capture", "Audio", "audio-volume-change" };
    for (generic) |g| if (std.mem.eql(u8, s, g)) return true;
    return std.mem.startsWith(u8, s, "audio stream #") or std.mem.startsWith(u8, s, "ALSA Playback") or std.mem.startsWith(u8, s, "ALSA Capture");
}

pub fn parseCards(alloc: std.mem.Allocator, text: []const u8) []const Card {
    const v = parseJson(alloc, text) orelse return &.{};
    const items = switch (v) {
        .array => |a| a.items,
        else => return &.{},
    };
    const out = alloc.alloc(Card, items.len) catch return &.{};
    var n: usize = 0;
    for (items) |item| {
        if (item != .object) continue;
        const name = str(field(item, "name"));
        if (name.len == 0) continue;
        var profiles: []Profile = &.{};
        if (field(item, "profiles")) |pv| if (pv == .object) {
            profiles = alloc.alloc(Profile, pv.object.count()) catch &.{};
            var it = pv.object.iterator();
            var i: usize = 0;
            while (it.next()) |e| : (i += 1) {
                if (i == profiles.len) break;
                var d = str(field(e.value_ptr.*, "description"));
                if (d.len == 0) d = e.key_ptr.*;
                const avail = field(e.value_ptr.*, "available");
                profiles[i] = .{
                    .name = dupe(alloc, e.key_ptr.*),
                    .description = dupe(alloc, d),
                    .available = if (avail) |a| boolean(a) else true,
                };
            }
        };
        var desc = propStr(item, "device.description");
        if (desc.len == 0) desc = name;
        const api = propStr(item, "device.api");
        out[n] = .{
            .index = indexOf(field(item, "index")),
            .name = dupe(alloc, name),
            .description = dupe(alloc, desc),
            .active_profile = dupe(alloc, str(field(item, "active_profile"))),
            .profiles = profiles,
            .bluetooth = std.mem.eql(u8, api, "bluez5") or std.mem.startsWith(u8, name, "bluez_card"),
            .bt_address = dupe(alloc, propStr(item, "api.bluez5.address")),
        };
        n += 1;
    }
    return out[0..n];
}

// ---------------------------------------------------------------------
// pw-metadata -n settings
// ---------------------------------------------------------------------

pub const MAX_RATES = 16;

pub const Engine = struct {
    rate: u32 = 0,
    allowed: [MAX_RATES]u32 = @splat(0),
    n_allowed: u8 = 0,
    quantum: u32 = 0,
    min_quantum: u32 = 0,
    max_quantum: u32 = 0,
    force_quantum: u32 = 0,
    force_rate: u32 = 0,
    /// False when no "settings" metadata was found.
    ok: bool = false,

    pub fn allowedRates(self: *const Engine) []const u32 {
        return self.allowed[0..self.n_allowed];
    }
};

/// `pw-metadata -n settings` lines:
///   update: id:0 key:'clock.rate' value:'48000' type:''
pub fn parseSettings(text: []const u8) Engine {
    var e: Engine = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const key = quoted(line, "key:'") orelse continue;
        const value = quoted(line, "value:'") orelse continue;
        e.ok = true;
        if (std.mem.eql(u8, key, "clock.rate")) {
            e.rate = parseU32(value);
        } else if (std.mem.eql(u8, key, "clock.quantum")) {
            e.quantum = parseU32(value);
        } else if (std.mem.eql(u8, key, "clock.min-quantum")) {
            e.min_quantum = parseU32(value);
        } else if (std.mem.eql(u8, key, "clock.max-quantum")) {
            e.max_quantum = parseU32(value);
        } else if (std.mem.eql(u8, key, "clock.force-quantum")) {
            e.force_quantum = parseU32(value);
        } else if (std.mem.eql(u8, key, "clock.force-rate")) {
            e.force_rate = parseU32(value);
        } else if (std.mem.eql(u8, key, "clock.allowed-rates")) {
            e.n_allowed = 0;
            var it = std.mem.tokenizeAny(u8, value, "[], ");
            while (it.next()) |tok| {
                if (e.n_allowed == MAX_RATES) break;
                const r = parseU32(tok);
                if (r == 0) continue;
                e.allowed[e.n_allowed] = r;
                e.n_allowed += 1;
            }
        }
    }
    return e;
}

fn quoted(line: []const u8, prefix: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, line, prefix) orelse return null;
    const start = at + prefix.len;
    const end = std.mem.indexOfScalarPos(u8, line, start, '\'') orelse return null;
    return line[start..end];
}

fn parseU32(s: []const u8) u32 {
    return std.fmt.parseInt(u32, std.mem.trim(u8, s, " \t\""), 10) catch 0;
}

/// The engine choices the page offers. Rates are what ALSA hardware
/// commonly runs at; quanta are PipeWire's powers of two.
pub const RATES = [_]u32{ 44100, 48000, 88200, 96000, 176400, 192000 };
pub const QUANTA = [_]u32{ 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192 };

pub const RatePreset = struct { label: [:0]const u8, rates: []const u32 };
pub const RATE_PRESETS = [_]RatePreset{
    .{ .label = "48 kHz only", .rates = &.{48000} },
    .{ .label = "44.1 and 48 kHz", .rates = &.{ 44100, 48000 } },
    .{ .label = "44.1 to 96 kHz", .rates = &.{ 44100, 48000, 88200, 96000 } },
    .{ .label = "44.1 to 192 kHz", .rates = &RATES },
};

/// The preset whose rate list equals `rates`, or null (a custom list).
pub fn presetFor(rates: []const u32) ?usize {
    for (RATE_PRESETS, 0..) |p, i| {
        if (std.mem.eql(u32, p.rates, rates)) return i;
    }
    return null;
}

/// pw-metadata's list syntax: "[ 44100 48000 ]".
pub fn rateListValue(buf: []u8, rates: []const u32) ?[:0]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.writeAll("[") catch return null;
    for (rates) |r| w.print(" {d}", .{r}) catch return null;
    w.writeAll(" ]") catch return null;
    w.writeByte(0) catch return null;
    const out = w.buffered();
    return out[0 .. out.len - 1 :0];
}

// ---------------------------------------------------------------------
// pw-top -b
// ---------------------------------------------------------------------

pub const Live = struct {
    /// The driver the figures are about (the default output when it is
    /// driving, else the busiest driver).
    driver: [128]u8 = undefined,
    driver_len: usize = 0,
    quantum: u32 = 0,
    rate: u32 = 0,
    /// The driver's sample format as pw-top shows it ("S24LE", "F32P"),
    /// what the device really runs at; "" when pw-top shows none.
    format: [16]u8 = undefined,
    format_len: usize = 0,
    /// The driver's B/Q as a percentage: how much of each cycle the graph
    /// spent processing.
    dsp_load: f64 = 0,
    /// The ERR column summed over every node.
    xruns: u64 = 0,
    ok: bool = false,

    pub fn latencyMs(self: Live) f64 {
        if (self.rate == 0) return 0;
        return @as(f64, @floatFromInt(self.quantum)) * 1000.0 / @as(f64, @floatFromInt(self.rate));
    }
    pub fn driverName(self: *const Live) []const u8 {
        return self.driver[0..self.driver_len];
    }
    pub fn formatName(self: *const Live) []const u8 {
        return self.format[0..self.format_len];
    }
};

/// The last complete block of `pw-top -b` (the first one shows totals
/// since start; later ones the last second). `focus` is the default
/// output's node name.
pub fn parsePwTop(text: []const u8, focus: []const u8) Live {
    var live: Live = .{};
    // The last header line starts the block wanted.
    const hdr = "S   ID  QUANT";
    const last = std.mem.lastIndexOf(u8, text, hdr) orelse return live;
    var lines = std.mem.splitScalar(u8, text[last..], '\n');
    const header = lines.next() orelse return live;
    const name_col = std.mem.indexOf(u8, header, "NAME") orelse return live;
    live.ok = true;
    var best_quant: u32 = 0;
    var have_focus = false;
    while (lines.next()) |line| {
        if (line.len <= name_col) continue;
        var toks = std.mem.tokenizeAny(u8, line[0..name_col], " \t");
        var cols: [9][]const u8 = undefined;
        var nc: usize = 0;
        while (nc < cols.len) : (nc += 1) cols[nc] = toks.next() orelse break;
        if (nc < cols.len) continue;
        const errs = std.fmt.parseInt(u64, cols[8], 10) catch 0;
        live.xruns += errs;
        var name = std.mem.trim(u8, line[name_col..], " \t\r");
        const follower = std.mem.startsWith(u8, name, "+ ") or std.mem.startsWith(u8, name, "= ");
        if (follower) continue;
        name = std.mem.trim(u8, name, " ");
        if (cols[0].len != 1 or cols[0][0] != 'R') continue;
        const quant = std.fmt.parseInt(u32, cols[2], 10) catch 0;
        const rate = std.fmt.parseInt(u32, cols[3], 10) catch 0;
        if (quant == 0 or rate == 0) continue;
        const is_focus = focus.len > 0 and std.mem.eql(u8, name, focus);
        if (have_focus and !is_focus) continue;
        if (!is_focus and quant <= best_quant) continue;
        have_focus = have_focus or is_focus;
        best_quant = quant;
        live.quantum = quant;
        live.rate = rate;
        live.dsp_load = (std.fmt.parseFloat(f64, cols[7]) catch 0) * 100.0;
        // FORMAT's first word ("S24LE 2 48000"), when there is one.
        const fmt = toks.next() orelse "";
        live.format_len = @min(fmt.len, live.format.len);
        @memcpy(live.format[0..live.format_len], fmt[0..live.format_len]);
        live.driver_len = @min(name.len, live.driver.len);
        @memcpy(live.driver[0..live.driver_len], name[0..live.driver_len]);
    }
    return live;
}

// ---------------------------------------------------------------------
// Latency offset (pw-cli ProcessLatency)
// ---------------------------------------------------------------------

pub const Offset = struct {
    frames: i64 = 0,
    ns: i64 = 0,
};

/// `pw-cli e <id> ProcessLatency`. Nothing printed (a node that never had
/// one set) reads as zero.
pub fn parseProcessLatency(text: []const u8) Offset {
    var o: Offset = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    var want: enum { none, rate, ns } = .none;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.indexOf(u8, line, "ProcessLatency:rate") != null) {
            want = .rate;
            continue;
        }
        if (std.mem.indexOf(u8, line, "ProcessLatency:ns") != null) {
            want = .ns;
            continue;
        }
        if (std.mem.indexOf(u8, line, "ProcessLatency:") != null) {
            want = .none;
            continue;
        }
        if (want == .none) continue;
        const sp = std.mem.lastIndexOfScalar(u8, line, ' ') orelse continue;
        const v = std.fmt.parseInt(i64, line[sp + 1 ..], 10) catch continue;
        switch (want) {
            .rate => o.frames = v,
            .ns => o.ns = v,
            .none => {},
        }
        want = .none;
    }
    return o;
}

pub const OffsetUnit = enum { frames, ns };

/// The SPA-JSON pw-cli takes for `pw-cli s <id> ProcessLatency <value>`.
/// The other unit is zeroed, so the node ends up with exactly this offset.
pub fn processLatencyValue(buf: []u8, value: i64, unit: OffsetUnit) ?[:0]const u8 {
    return switch (unit) {
        .frames => std.fmt.bufPrintSentinel(buf, "{{ rate = {d}, ns = 0 }}", .{value}, 0) catch null,
        .ns => std.fmt.bufPrintSentinel(buf, "{{ rate = 0, ns = {d} }}", .{value}, 0) catch null,
    };
}

// ---------------------------------------------------------------------
// Volume arguments
// ---------------------------------------------------------------------

/// pactl's volume arguments for setting `vol` to `pct`, one raw value per
/// channel, every channel scaled by the same factor. Written into `buf` as
/// NUL-separated strings; returns how many.
pub fn volumeArgs(vol: Volume, pct: u16, buf: []u8, out: [][*:0]const u8) usize {
    const target = percentToRaw(pct);
    var max: u32 = 0;
    for (vol.raw[0..vol.n]) |v| max = @max(max, v);
    const n = @min(@as(usize, if (vol.n == 0) 1 else vol.n), out.len);
    var used: usize = 0;
    for (0..n) |i| {
        const raw: u32 = if (vol.n == 0 or max == 0)
            target
        else
            @intCast((@as(u64, vol.raw[i]) * target + max / 2) / max);
        const s = std.fmt.bufPrintSentinel(buf[used..], "{d}", .{raw}, 0) catch return i;
        out[i] = s.ptr;
        used += s.len + 1;
    }
    return n;
}

/// Volume after a slider moved to `pct`, the same scaling as volumeArgs,
/// so the page can show it before pactl reports back.
pub fn scaled(vol: Volume, pct: u16) Volume {
    var out = vol;
    const target = percentToRaw(pct);
    var max: u32 = 0;
    for (vol.raw[0..vol.n]) |v| max = @max(max, v);
    if (vol.n == 0) {
        out.raw[0] = target;
        out.n = 1;
        return out;
    }
    for (0..vol.n) |i| out.raw[i] = if (max == 0) target else @intCast((@as(u64, vol.raw[i]) * target + max / 2) / max);
    return out;
}

/// The slider's end: 100, or OVER_AMP_MAX when over-amplification is on,
/// and never below a volume something else already set.
pub fn sliderMax(over_amp: bool, current: u16) u16 {
    const base: u16 = if (over_amp) OVER_AMP_MAX else 100;
    return @max(base, @min(current, 1000));
}

// ---------------------------------------------------------------------
// bluetoothctl info
// ---------------------------------------------------------------------

/// "Battery Percentage: 0x5a (90)" -> 90; null when it isn't reported.
pub fn parseBattery(text: []const u8) ?u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, "Battery Percentage:")) continue;
        const open = std.mem.indexOfScalar(u8, line, '(') orelse continue;
        const close = std.mem.indexOfScalarPos(u8, line, open, ')') orelse continue;
        const v = std.fmt.parseInt(u8, line[open + 1 .. close], 10) catch continue;
        return @min(v, 100);
    }
    return null;
}

/// A Bluetooth address as bluetoothctl takes it ("AA:BB:CC:DD:EE:FF").
pub fn validBtAddress(s: []const u8) bool {
    if (s.len != 17) return false;
    for (s, 0..) |c, i| {
        if (i % 3 == 2) {
            if (c != ':') return false;
        } else if (!std.ascii.isHex(c)) return false;
    }
    return true;
}

// ---------------------------------------------------------------------
// pactl subscribe
// ---------------------------------------------------------------------

/// Whether a `pactl subscribe` line is about something the page shows.
/// Client events are ignored: every pactl the page runs is a client, so
/// reacting to them would refresh forever.
pub fn subscribeLineMatters(line: []const u8) bool {
    if (!std.mem.startsWith(u8, line, "Event '")) return false;
    const on = std.mem.indexOf(u8, line, " on ") orelse return false;
    const what = line[on + 4 ..];
    const watched = [_][]const u8{ "sink", "source", "sink-input", "source-output", "card", "server" };
    for (watched) |w| {
        if (std.mem.startsWith(u8, what, w) and what.len > w.len and (what[w.len] == ' ' or what[w.len] == '\n')) return true;
        if (std.mem.eql(u8, what, w)) return true;
    }
    return false;
}

// ---------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------

const testing = std.testing;
/// tests/fixtures/audio, wired in by build.zig's test-audio step.
const fx = struct {
    const info = @embedFile("fx/info.json");
    const sinks = @embedFile("fx/sinks.json");
    const sources = @embedFile("fx/sources.json");
    const sink_inputs = @embedFile("fx/sink-inputs.json");
    const source_outputs = @embedFile("fx/source-outputs.json");
    const cards = @embedFile("fx/cards.json");
    const settings = @embedFile("fx/settings.txt");
    const pw_top = @embedFile("fx/pw-top.txt");
    const info_synthetic = @embedFile("fx/info-synthetic.json");
    const sinks_synthetic = @embedFile("fx/sinks-synthetic.json");
    const sources_synthetic = @embedFile("fx/sources-synthetic.json");
    const sink_inputs_synthetic = @embedFile("fx/sink-inputs-synthetic.json");
    const source_outputs_synthetic = @embedFile("fx/source-outputs-synthetic.json");
    const cards_synthetic = @embedFile("fx/cards-synthetic.json");
    const pw_top_synthetic = @embedFile("fx/pw-top-synthetic.txt");
    const process_latency_synthetic = @embedFile("fx/process-latency-synthetic.txt");
    const bt_info_synthetic = @embedFile("fx/bt-info-synthetic.txt");
    /// The same machine with the UR-RT2 plugged in, on its Pro Audio
    /// profile, and every node suspended (nothing playing).
    const urrt2 = struct {
        const info = @embedFile("fx/urrt2/info.json");
        const sinks = @embedFile("fx/urrt2/sinks.json");
        const sources = @embedFile("fx/urrt2/sources.json");
        const cards = @embedFile("fx/urrt2/cards.json");
        const settings = @embedFile("fx/urrt2/settings.txt");
        const pw_top = @embedFile("fx/urrt2/pw-top.txt");
    };
};

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(testing.allocator);
}

test "real session: Dummy Output is the default sink, UR-RT2 Mic the default source" {
    var a = arena();
    defer a.deinit();
    const info = parseInfo(a.allocator(), fx.info).?;
    try testing.expectEqualStrings("auto_null", info.default_sink);
    try testing.expectEqualStrings("ur_rt2_mic", info.default_source);
    const sinks = parseDevices(a.allocator(), fx.sinks, .sink, info.default_sink);
    try testing.expectEqual(@as(usize, 1), sinks.len);
    try testing.expectEqualStrings("Dummy Output", sinks[0].description);
    try testing.expect(sinks[0].is_default);
    try testing.expect(sinks[0].virtual);
    try testing.expectEqual(@as(u16, 100), sinks[0].volume.percent());
    // The monitor of Dummy Output is not an input.
    const sources = parseDevices(a.allocator(), fx.sources, .source, info.default_source);
    try testing.expectEqual(@as(usize, 1), sources.len);
    try testing.expectEqualStrings("UR-RT2 Mic", sources[0].description);
    try testing.expect(sources[0].is_default);
    try testing.expect(sources[0].virtual);
    try testing.expectEqual(@as(u32, 35), sources[0].object_id);
}

test "real session with the UR-RT2: Pro Audio output, loopback mic as the default input" {
    var a = arena();
    defer a.deinit();
    const u = fx.urrt2;
    const info = parseInfo(a.allocator(), u.info).?;
    const out_name = "alsa_output.usb-Yamaha_Corporation_Steinberg_UR-RT2-00.pro-output-0";
    try testing.expectEqualStrings(out_name, info.default_sink);
    try testing.expectEqualStrings("ur_rt2_mic", info.default_source);
    const sinks = parseDevices(a.allocator(), u.sinks, .sink, info.default_sink);
    try testing.expectEqual(@as(usize, 1), sinks.len);
    try testing.expectEqualStrings("Steinberg UR-RT2 Pro", sinks[0].description);
    try testing.expect(sinks[0].is_default);
    try testing.expect(!sinks[0].virtual);
    // Its own input and the loopback filter fed from it; no monitors.
    const sources = parseDevices(a.allocator(), u.sources, .source, info.default_source);
    try testing.expectEqual(@as(usize, 2), sources.len);
    try testing.expectEqualStrings("ur_rt2_mic", sources[0].name);
    try testing.expect(sources[0].is_default and sources[0].virtual);
    try testing.expectEqualStrings("Steinberg UR-RT2 Pro", sources[1].description);
    try testing.expect(!sources[1].is_default and !sources[1].virtual);

    const cards = parseCards(a.allocator(), u.cards);
    try testing.expectEqual(@as(usize, 3), cards.len);
    var seen: u8 = 0;
    for (cards) |c| {
        if (std.mem.indexOf(u8, c.description, "UR-RT2") != null) {
            try testing.expectEqualStrings("pro-audio", c.active_profile);
            seen += 1;
        } else {
            try testing.expectEqualStrings("off", c.active_profile);
            seen += 10;
        }
    }
    try testing.expectEqual(@as(u8, 21), seen);

    const e = parseSettings(u.settings);
    try testing.expectEqual(@as(u32, 48000), e.rate);
    try testing.expectEqual(@as(u32, 1024), e.quantum);
    try testing.expectEqual(@as(?usize, 0), presetFor(e.allowedRates()));
    // Everything suspended: pw-top reads, but no driver is running.
    const live = parsePwTop(u.pw_top, out_name);
    try testing.expect(live.ok);
    try testing.expectEqual(@as(u32, 0), live.quantum);
    try testing.expectEqualStrings("", live.formatName());
}

test "real session: game streams and the loopback's capture stream" {
    var a = arena();
    defer a.deinit();
    const play = parseStreams(a.allocator(), fx.sink_inputs, .playback);
    try testing.expectEqual(@as(usize, 3), play.len);
    for (play) |s| {
        try testing.expectEqualStrings("Star Rail", s.app);
        try testing.expectEqualStrings("", s.detail); // "audio stream #1" says nothing
        try testing.expectEqual(@as(u16, 100), s.volume.percent());
    }
    // The 8-channel stream keeps its silent channels.
    try testing.expectEqual(@as(u8, 8), play[1].volume.n);
    // The only recording stream is the UR-RT2 loopback's own: plumbing.
    try testing.expectEqual(@as(usize, 0), parseStreams(a.allocator(), fx.source_outputs, .recording).len);
}

test "real session: both cards are off, with their profiles" {
    var a = arena();
    defer a.deinit();
    const cards = parseCards(a.allocator(), fx.cards);
    try testing.expectEqual(@as(usize, 2), cards.len);
    for (cards) |c| {
        try testing.expectEqualStrings("off", c.active_profile);
        try testing.expect(!c.bluetooth);
        try testing.expect(c.profiles.len >= 9);
    }
    try testing.expectEqualStrings("Ryzen HD Audio Controller", cards[1].description);
    var saw_unavailable = false;
    for (cards[1].profiles) |p| {
        if (std.mem.eql(u8, p.name, "output:analog-stereo+input:analog-stereo")) {
            try testing.expectEqualStrings("Analog Stereo Duplex", p.description);
            saw_unavailable = !p.available;
        }
    }
    try testing.expect(saw_unavailable);
}

test "full setup: Easy Effects is listed and default, monitors are not inputs" {
    var a = arena();
    defer a.deinit();
    const info = parseInfo(a.allocator(), fx.info_synthetic).?;
    const sinks = parseDevices(a.allocator(), fx.sinks_synthetic, .sink, info.default_sink);
    try testing.expectEqual(@as(usize, 3), sinks.len);
    try testing.expectEqualStrings("Easy Effects Sink", sinks[0].description);
    try testing.expect(sinks[0].is_default and sinks[0].virtual);
    try testing.expect(!sinks[1].virtual); // the UR-RT2's ALSA sink
    try testing.expectEqual(@as(u16, 80), sinks[1].volume.percent());
    try testing.expect(sinks[2].bluetooth and sinks[2].muted);
    try testing.expectEqualStrings("aac", sinks[2].codec);
    try testing.expectEqualStrings("00:11:22:33:44:55", sinks[2].bt_address);
    try testing.expectEqual(@as(u16, 150), sinks[2].volume.percent());
    const sources = parseDevices(a.allocator(), fx.sources_synthetic, .source, info.default_source);
    try testing.expectEqual(@as(usize, 3), sources.len);
    try testing.expectEqualStrings("Easy Effects Source", sources[0].description);
    try testing.expect(sources[0].virtual);
    try testing.expect(sources[1].is_default);
    try testing.expectEqual(@as(u16, 70), sources[1].volume.percent());
}

test "full setup: app streams, filter streams left out" {
    var a = arena();
    defer a.deinit();
    const play = parseStreams(a.allocator(), fx.sink_inputs_synthetic, .playback);
    try testing.expectEqual(@as(usize, 2), play.len);
    try testing.expectEqualStrings("Brave", play[0].app);
    try testing.expectEqualStrings("Lo-fi radio", play[0].detail);
    try testing.expectEqualStrings("brave-browser", play[0].icon);
    try testing.expectEqual(@as(u32, 41), play[0].target);
    try testing.expectEqualStrings("notification", play[1].app); // no application.name
    try testing.expect(play[1].muted and play[1].corked);
    const rec = parseStreams(a.allocator(), fx.source_outputs_synthetic, .recording);
    try testing.expectEqual(@as(usize, 1), rec.len);
    try testing.expectEqualStrings("Discord", rec[0].app);
    try testing.expectEqual(@as(u32, 42), rec[0].target);
}

test "full setup: Bluetooth card with codec profiles" {
    var a = arena();
    defer a.deinit();
    const cards = parseCards(a.allocator(), fx.cards_synthetic);
    try testing.expectEqual(@as(usize, 2), cards.len);
    try testing.expectEqualStrings("pro-audio", cards[0].active_profile);
    try testing.expect(!cards[0].bluetooth);
    try testing.expect(cards[1].bluetooth);
    try testing.expectEqualStrings("Nothing Headphone (1)", cards[1].description);
    try testing.expectEqualStrings("a2dp-sink-aac", cards[1].active_profile);
    try testing.expectEqual(@as(usize, 4), cards[1].profiles.len);
}

test "parseAll splits the refresh script's sections" {
    var a = arena();
    defer a.deinit();
    const text = try std.mem.concat(a.allocator(), u8, &.{
        "\n@@info\n",           fx.info_synthetic,
        "\n@@sinks\n",          fx.sinks_synthetic,
        "\n@@sources\n",        fx.sources_synthetic,
        "\n@@sink-inputs\n",    fx.sink_inputs_synthetic,
        "\n@@source-outputs\n", fx.source_outputs_synthetic,
        "\n@@cards\n",          fx.cards_synthetic,
    });
    const snap = parseAll(a.allocator(), text);
    try testing.expect(snap.ok);
    try testing.expectEqual(@as(usize, 3), snap.sinks.len);
    try testing.expectEqual(@as(usize, 3), snap.sources.len);
    try testing.expectEqual(@as(usize, 2), snap.playback.len);
    try testing.expectEqual(@as(usize, 1), snap.recording.len);
    try testing.expectEqual(@as(usize, 2), snap.cards.len);
    try testing.expectEqualStrings("Easy Effects Sink", snap.sinkByIndex(41).?.description);
    // No server: pactl prints an error instead of JSON.
    const none = parseAll(a.allocator(), "\n@@info\nConnection failure: Connection refused\n@@sinks\n");
    try testing.expect(!none.ok);
    try testing.expectEqual(@as(usize, 0), none.sinks.len);
}

test "garbage and empty pactl output read as nothing" {
    var a = arena();
    defer a.deinit();
    try testing.expectEqual(@as(usize, 0), parseDevices(a.allocator(), "", .sink, "").len);
    try testing.expectEqual(@as(usize, 0), parseDevices(a.allocator(), "{\"not\":\"a list\"}", .sink, "").len);
    try testing.expectEqual(@as(usize, 0), parseStreams(a.allocator(), "[1, \"x\", null]", .playback).len);
    try testing.expectEqual(@as(usize, 0), parseCards(
        a.allocator(),
        "[{",
    ).len);
    try testing.expect(parseInfo(a.allocator(), "[]") == null);
}

test "engine settings from pw-metadata" {
    const e = parseSettings(fx.settings);
    try testing.expect(e.ok);
    try testing.expectEqual(@as(u32, 48000), e.rate);
    try testing.expectEqualSlices(u32, &.{48000}, e.allowedRates());
    try testing.expectEqual(@as(u32, 1024), e.quantum);
    try testing.expectEqual(@as(u32, 32), e.min_quantum);
    try testing.expectEqual(@as(u32, 2048), e.max_quantum);
    try testing.expectEqual(@as(u32, 0), e.force_quantum);
    try testing.expectEqual(@as(u32, 0), e.force_rate);
    try testing.expectEqual(@as(?usize, 0), presetFor(e.allowedRates()));
    try testing.expect(!parseSettings("Found \"settings\" metadata 32\n").ok);
}

test "rate list value for pw-metadata" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("[ 44100 48000 ]", rateListValue(&buf, &.{ 44100, 48000 }).?);
    try testing.expectEqualStrings("[ ]", rateListValue(&buf, &.{}).?);
    var tiny: [4]u8 = undefined;
    try testing.expect(rateListValue(&tiny, &.{48000}) == null);
    try testing.expectEqual(@as(?usize, 3), presetFor(&RATES));
    try testing.expect(presetFor(&.{ 48000, 96000 }) == null);
}

test "pw-top on the real session: Dummy Output drives at 256/48000" {
    const live = parsePwTop(fx.pw_top, "auto_null");
    try testing.expect(live.ok);
    try testing.expectEqualStrings("auto_null", live.driverName());
    try testing.expectEqualStrings("F32P", live.formatName());
    try testing.expectEqual(@as(u32, 256), live.quantum);
    try testing.expectEqual(@as(u32, 48000), live.rate);
    try testing.expectEqual(@as(u64, 0), live.xruns);
    try testing.expect(@abs(live.latencyMs() - 5.333) < 0.01);
}

test "pw-top with xruns: second block only, focus on the default output" {
    const focus = "alsa_output.usb-Yamaha_Corporation_Steinberg_UR-RT2-00.pro-output-0";
    const live = parsePwTop(fx.pw_top_synthetic, focus);
    try testing.expectEqualStrings(focus, live.driverName());
    try testing.expectEqualStrings("S32LE", live.formatName());
    try testing.expectEqual(@as(u32, 1024), live.quantum);
    try testing.expectEqual(@as(u64, 7), live.xruns); // 4 + 1 + 2, not the first block's 3
    try testing.expect(@abs(live.dsp_load - 5.0) < 0.001);
    try testing.expect(@abs(live.latencyMs() - 21.333) < 0.01);
    // Without a focus the busiest driver wins.
    const any = parsePwTop(fx.pw_top_synthetic, "");
    try testing.expectEqual(@as(u32, 1024), any.quantum);
    try testing.expect(!parsePwTop("", "x").ok);
}

test "latency offset from pw-cli, and the value to set one" {
    const o = parseProcessLatency(fx.process_latency_synthetic);
    try testing.expectEqual(@as(i64, 256), o.frames);
    try testing.expectEqual(@as(i64, 0), o.ns);
    const none = parseProcessLatency("");
    try testing.expectEqual(@as(i64, 0), none.frames);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("{ rate = 512, ns = 0 }", processLatencyValue(&buf, 512, .frames).?);
    try testing.expectEqualStrings("{ rate = 0, ns = -2000000 }", processLatencyValue(&buf, -2000000, .ns).?);
}

test "volume: percent, scaling every channel, slider end" {
    var a = arena();
    defer a.deinit();
    const play = parseStreams(a.allocator(), fx.sink_inputs_synthetic, .playback);
    const v = play[0].volume; // 100, 100, 0, 0, 50, 50
    try testing.expectEqual(@as(u16, 100), v.percent());
    var buf: [256]u8 = undefined;
    var args: [MAX_CHANNELS][*:0]const u8 = undefined;
    const n = volumeArgs(v, 50, &buf, &args);
    try testing.expectEqual(@as(usize, 6), n);
    try testing.expectEqualStrings("32768", std.mem.span(args[0]));
    try testing.expectEqualStrings("0", std.mem.span(args[2]));
    try testing.expectEqualStrings("16384", std.mem.span(args[4]));
    try testing.expectEqual(@as(u16, 50), scaled(v, 50).percent());
    // All channels at 0: the slider sets them all.
    var silent: Volume = .{ .n = 2 };
    const m = volumeArgs(silent, 30, &buf, &args);
    try testing.expectEqual(@as(usize, 2), m);
    try testing.expectEqualStrings("19661", std.mem.span(args[1]));
    silent = scaled(silent, 30);
    try testing.expectEqual(@as(u16, 30), silent.percent());
    try testing.expectEqual(@as(u16, 100), sliderMax(false, 80));
    try testing.expectEqual(@as(u16, 150), sliderMax(true, 80));
    try testing.expectEqual(@as(u16, 130), sliderMax(false, 130)); // set elsewhere: not cut
    try testing.expectEqual(@as(u32, 65536), percentToRaw(100));
    try testing.expectEqual(@as(u16, 150), rawToPercent(98304));
}

test "battery and Bluetooth addresses" {
    try testing.expectEqual(@as(?u8, 90), parseBattery(fx.bt_info_synthetic));
    try testing.expect(parseBattery("Device 00:11:22:33:44:55\n\tConnected: yes\n") == null);
    try testing.expect(validBtAddress("00:11:22:33:44:55"));
    try testing.expect(validBtAddress("aa:BB:cc:DD:ee:FF"));
    try testing.expect(!validBtAddress("00:11:22:33:44"));
    try testing.expect(!validBtAddress("--help:11:22:33:44"));
    try testing.expect(!validBtAddress("00-11-22-33-44-55"));
}

test "pactl subscribe: devices and streams matter, clients do not" {
    try testing.expect(subscribeLineMatters("Event 'change' on sink #895"));
    try testing.expect(subscribeLineMatters("Event 'new' on sink-input #1300"));
    try testing.expect(subscribeLineMatters("Event 'remove' on source-output #36"));
    try testing.expect(subscribeLineMatters("Event 'change' on card #901"));
    try testing.expect(subscribeLineMatters("Event 'change' on server"));
    try testing.expect(!subscribeLineMatters("Event 'new' on client #1299"));
    try testing.expect(!subscribeLineMatters("Event 'change' on module #4"));
    try testing.expect(!subscribeLineMatters("Got SIGINT, exiting."));
}

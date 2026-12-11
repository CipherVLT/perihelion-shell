//! What Perihelion Settings > System > Bluetooth reads from bluetoothctl,
//! parsed: the adapter (`show`), the known devices (`devices`, `info`),
//! the rfkill switches (sysfs), the event monitor's lines and the outcome
//! of pair / connect / trust / remove runs. Pure: text in, values out,
//! no allocation (fixed buffers). `zig build test-bluez`.

const std = @import("std");

pub const ADDR_LEN = 17;
pub const MAX_DEVICES = 48;

/// A short fixed-size string (names, icons, error reasons).
pub fn Str(comptime n: usize) type {
    return struct {
        buf: [n]u8 = undefined,
        len: usize = 0,

        const Self = @This();
        pub fn set(self: *Self, s: []const u8) void {
            self.len = @min(s.len, n);
            @memcpy(self.buf[0..self.len], s[0..self.len]);
        }
        pub fn get(self: *const Self) []const u8 {
            return self.buf[0..self.len];
        }
    };
}

/// "AA:BB:CC:DD:EE:FF", upper or lower case hex. Every address the page
/// hands to bluetoothctl is checked with this first.
pub fn validAddress(s: []const u8) bool {
    if (s.len != ADDR_LEN) return false;
    for (s, 0..) |c, i| {
        if (i % 3 == 2) {
            if (c != ':') return false;
        } else if (!std.ascii.isHex(c)) return false;
    }
    return true;
}

// ---------------------------------------------------------------------
// rfkill
// ---------------------------------------------------------------------

pub const Rfkill = struct {
    /// A Bluetooth rfkill switch exists.
    present: bool = false,
    /// Turned off in software (`rfkill block bluetooth`, airplane mode):
    /// `rfkill unblock bluetooth` undoes it.
    soft: bool = false,
    /// Turned off by a hardware switch or the firmware.
    hard: bool = false,
};

/// The refresh script prints "SOFT HARD" (0 or 1) for every Bluetooth
/// rfkill switch in /sys/class/rfkill.
pub fn parseRfkill(text: []const u8) Rfkill {
    var r: Rfkill = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        var toks = std.mem.tokenizeAny(u8, raw, " \t\r");
        const soft = toks.next() orelse continue;
        const hard = toks.next() orelse continue;
        if (soft.len != 1 or hard.len != 1) continue;
        r.present = true;
        if (soft[0] == '1') r.soft = true;
        if (hard[0] == '1') r.hard = true;
    }
    return r;
}

// ---------------------------------------------------------------------
// The adapter: bluetoothctl show
// ---------------------------------------------------------------------

pub const PowerState = enum { on, off, off_blocked, turning_on, turning_off, unknown };

pub const Adapter = struct {
    present: bool = false,
    address: Str(ADDR_LEN) = .{},
    alias: Str(64) = .{},
    powered: bool = false,
    power_state: PowerState = .unknown,
    discovering: bool = false,
    pairable: bool = false,
};

/// "\tKey: value" -> value when the line's key is `key`.
fn keyValue(line: []const u8, key: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, line, " \t\r");
    if (t.len <= key.len + 1 or !std.mem.startsWith(u8, t, key) or t[key.len] != ':') return null;
    return std.mem.trim(u8, t[key.len + 1 ..], " \t");
}

fn yes(v: []const u8) bool {
    return std.mem.eql(u8, v, "yes");
}

pub fn parseShow(text: []const u8) Adapter {
    var a: Adapter = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const t = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, t, "Controller ")) {
            const rest = t["Controller ".len..];
            if (rest.len >= ADDR_LEN and validAddress(rest[0..ADDR_LEN])) {
                a.present = true;
                a.address.set(rest[0..ADDR_LEN]);
            }
            continue;
        }
        // "Advertising Features:" and what follows belong to advertising.
        if (std.mem.startsWith(u8, t, "Advertising")) break;
        if (keyValue(line, "Alias")) |v| a.alias.set(v);
        if (keyValue(line, "Powered")) |v| a.powered = yes(v);
        if (keyValue(line, "Discovering")) |v| a.discovering = yes(v);
        if (keyValue(line, "Pairable")) |v| a.pairable = yes(v);
        if (keyValue(line, "PowerState")) |v| {
            a.power_state = if (std.mem.eql(u8, v, "on"))
                .on
            else if (std.mem.eql(u8, v, "off"))
                .off
            else if (std.mem.eql(u8, v, "off-blocked"))
                .off_blocked
            else if (std.mem.eql(u8, v, "off-enabling"))
                .turning_on
            else if (std.mem.eql(u8, v, "on-disabling"))
                .turning_off
            else
                .unknown;
        }
    }
    return a;
}

// ---------------------------------------------------------------------
// Devices: bluetoothctl devices / info
// ---------------------------------------------------------------------

pub const Device = struct {
    address: Str(ADDR_LEN) = .{},
    name: Str(96) = .{},
    icon: Str(40) = .{},
    class: u32 = 0,
    paired: bool = false,
    bonded: bool = false,
    trusted: bool = false,
    blocked: bool = false,
    connected: bool = false,
    /// Percent, when BlueZ reports one (usually only while connected).
    battery: ?u8 = null,
    /// `info` was read for it (paired and connected devices).
    has_info: bool = false,

    /// Headphones, speakers, headsets: by BlueZ's icon, else the class of
    /// device's major class (0x04, audio/video).
    pub fn isAudio(self: *const Device) bool {
        if (std.mem.startsWith(u8, self.icon.get(), "audio-")) return true;
        return (self.class >> 8) & 0x1f == 0x04;
    }

    /// The name to show, or "" for a device that announced none (BlueZ
    /// then names it after its address, "00-11-22-33-44-0A").
    pub fn displayName(self: *const Device) []const u8 {
        const n = self.name.get();
        if (n.len == ADDR_LEN and n[2] == '-' and n[5] == '-') return "";
        return n;
    }
};

/// "Device ADDR NAME" lines into `out`; returns how many. Lines that are
/// not device lines (errors, "No default controller available") are
/// skipped.
pub fn parseDeviceList(text: []const u8, out: []Device) usize {
    var n: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const t = std.mem.trim(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, t, "Device ")) continue;
        const rest = t["Device ".len..];
        if (rest.len < ADDR_LEN or !validAddress(rest[0..ADDR_LEN])) continue;
        if (n == out.len) break;
        out[n] = .{};
        out[n].address.set(rest[0..ADDR_LEN]);
        out[n].name.set(std.mem.trim(u8, rest[ADDR_LEN..], " \t"));
        n += 1;
    }
    return n;
}

/// "Battery Percentage: 0x50 (80)" -> 80.
fn batteryValue(v: []const u8) ?u8 {
    const open = std.mem.indexOfScalar(u8, v, '(') orelse return null;
    const close = std.mem.indexOfScalarPos(u8, v, open, ')') orelse return null;
    const pct = std.fmt.parseInt(u8, v[open + 1 .. close], 10) catch return null;
    return if (pct <= 100) pct else null;
}

/// `bluetoothctl info ADDR` into `d`. False when BlueZ doesn't know the
/// device ("Device ... not available").
pub fn parseInfo(text: []const u8, d: *Device) bool {
    var found = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const t = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, t, "Device ")) {
            const rest = t["Device ".len..];
            if (rest.len >= ADDR_LEN and validAddress(rest[0..ADDR_LEN]) and
                std.mem.indexOf(u8, rest, "not available") == null)
            {
                found = true;
                d.address.set(rest[0..ADDR_LEN]);
            }
            continue;
        }
        if (!found) continue;
        // Only the device's own lines start with a tab ("DBG: ..." noise
        // and per-transport "BREDR.Paired" lines are not wanted).
        if (line.len == 0 or line[0] != '\t') continue;
        if (keyValue(line, "Alias")) |v| d.name.set(v);
        if (keyValue(line, "Name")) |v| if (d.name.len == 0) d.name.set(v);
        if (keyValue(line, "Icon")) |v| d.icon.set(v);
        if (keyValue(line, "Paired")) |v| d.paired = yes(v);
        if (keyValue(line, "Bonded")) |v| d.bonded = yes(v);
        if (keyValue(line, "Trusted")) |v| d.trusted = yes(v);
        if (keyValue(line, "Blocked")) |v| d.blocked = yes(v);
        if (keyValue(line, "Connected")) |v| d.connected = yes(v);
        if (keyValue(line, "Battery Percentage")) |v| d.battery = batteryValue(v);
        if (keyValue(line, "Class")) |v| {
            const hex = std.mem.sliceTo(v, ' ');
            if (std.mem.startsWith(u8, hex, "0x")) d.class = std.fmt.parseInt(u32, hex[2..], 16) catch 0;
        }
    }
    d.has_info = found;
    return found;
}

// ---------------------------------------------------------------------
// One refresh: the script and its sections
// ---------------------------------------------------------------------

/// The page's refresh: a fixed script (no name or address from outside is
/// in it). Addresses read from bluetoothctl's own output are checked for
/// shape before they are passed back to it, quoted.
pub const REFRESH_SCRIPT =
    \\printf '@@rfkill\n'
    \\for r in /sys/class/rfkill/rfkill*; do
    \\  [ "$(cat "$r/type" 2>/dev/null)" = bluetooth ] && echo "$(cat "$r/soft") $(cat "$r/hard")"
    \\done
    \\printf '\n@@show\n'; bluetoothctl show
    \\printf '\n@@devices\n'; bluetoothctl devices
    \\for a in $( { bluetoothctl devices Paired; bluetoothctl devices Connected; } | cut -d' ' -f2 | sort -u); do
    \\  case "$a" in ??:??:??:??:??:??) ;; *) continue ;; esac
    \\  printf '\n@@info %s\n' "$a"; bluetoothctl info "$a"
    \\done
    \\exit 0
;

/// The text after "@@<tag>\n" up to the next "\n@@", or "".
pub fn section(text: []const u8, tag: []const u8) []const u8 {
    var buf: [48]u8 = undefined;
    const marker = std.fmt.bufPrint(&buf, "@@{s}\n", .{tag}) catch return "";
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, text, from, marker)) |at| {
        if (at == 0 or text[at - 1] == '\n') {
            const start = at + marker.len;
            const end = std.mem.indexOfPos(u8, text, start, "\n@@") orelse text.len;
            return text[start..end];
        }
        from = at + 1;
    }
    return "";
}

pub const Snapshot = struct {
    rfkill: Rfkill = .{},
    adapter: Adapter = .{},
    devices: [MAX_DEVICES]Device = undefined,
    n: usize = 0,
    /// The output had a "@@show" section at all (the script ran).
    ok: bool = false,

    pub fn list(self: *const Snapshot) []const Device {
        return self.devices[0..self.n];
    }
    pub fn find(self: *const Snapshot, addr: []const u8) ?*const Device {
        for (self.devices[0..self.n]) |*d| if (std.ascii.eqlIgnoreCase(d.address.get(), addr)) return d;
        return null;
    }
};

pub fn parseAll(text: []const u8, snap: *Snapshot) void {
    snap.* = .{};
    snap.ok = std.mem.indexOf(u8, text, "@@show\n") != null;
    snap.rfkill = parseRfkill(section(text, "rfkill"));
    snap.adapter = parseShow(section(text, "show"));
    snap.n = parseDeviceList(section(text, "devices"), &snap.devices);
    for (snap.devices[0..snap.n]) |*d| {
        var tag: [48]u8 = undefined;
        const t = std.fmt.bufPrint(&tag, "info {s}", .{d.address.get()}) catch continue;
        const info = section(text, t);
        if (info.len == 0) continue;
        const keep_name = d.name;
        _ = parseInfo(info, d);
        if (d.name.len == 0) d.name = keep_name;
    }
}

/// Display order: paired devices (connected first, then by name), then
/// the nearby ones (named first). Indices into `snap.devices`.
pub fn order(snap: *const Snapshot, out: []usize) usize {
    const n = @min(snap.n, out.len);
    for (0..n) |i| out[i] = i;
    const Ctx = struct {
        s: *const Snapshot,
        fn rank(d: *const Device) u8 {
            if (d.paired and d.connected) return 0;
            if (d.paired) return 1;
            if (d.displayName().len > 0) return 2;
            return 3;
        }
        fn less(c: @This(), a: usize, b: usize) bool {
            const da = &c.s.devices[a];
            const db = &c.s.devices[b];
            const ra = rank(da);
            const rb = rank(db);
            if (ra != rb) return ra < rb;
            return std.ascii.lessThanIgnoreCase(da.name.get(), db.name.get());
        }
    };
    std.sort.pdq(usize, out[0..n], Ctx{ .s = snap }, Ctx.less);
    return n;
}

// ---------------------------------------------------------------------
// The event monitor (bluetoothctl in interactive mode, stdin held open)
// ---------------------------------------------------------------------

/// The text of one monitor line: terminal codes removed, the part after
/// the last carriage return (the prompt redraws itself with "\r"), and
/// any "[bluetoothctl]> " prompt in front taken off. Written to `buf`.
pub fn cleanLine(raw: []const u8, buf: []u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const c = raw[i];
        if (c == 0x1b) {
            // ESC [ params final-byte, or ESC + one byte.
            if (i + 1 < raw.len and raw[i + 1] == '[') {
                i += 2;
                while (i < raw.len and !(raw[i] >= 0x40 and raw[i] <= 0x7e)) : (i += 1) {}
            } else i += 1;
            continue;
        }
        if (c == '\r') {
            // Keep only what follows, unless nothing does.
            if (std.mem.trim(u8, raw[i + 1 ..], " \t\r\n").len > 0) n = 0;
            continue;
        }
        if (n < buf.len) {
            buf[n] = c;
            n += 1;
        }
    }
    var s = std.mem.trim(u8, buf[0..n], " \t\n");
    // A prompt: "[anything]> " (the adapter or the connected device).
    while (s.len > 0 and s[0] == '[') {
        const close = std.mem.indexOf(u8, s, "]> ") orelse break;
        s = std.mem.trimStart(u8, s[close + 3 ..], " ");
    }
    return s;
}

pub const EventKind = enum { device_new, device_del, device_chg, controller_chg };

pub const Event = struct {
    kind: EventKind,
    address: Str(ADDR_LEN) = .{},
    /// What changed, for device_chg / controller_chg ("Connected: yes").
    what: Str(64) = .{},
};

/// The monitor line's event, or null for the rest (media endpoints,
/// UUID lists, the agent's complaint, prompts).
pub fn parseEvent(raw: []const u8) ?Event {
    var buf: [256]u8 = undefined;
    const s = cleanLine(raw, &buf);
    const kinds = [_]struct { p: []const u8, k: EventKind }{
        .{ .p = "[NEW] Device ", .k = .device_new },
        .{ .p = "[DEL] Device ", .k = .device_del },
        .{ .p = "[CHG] Device ", .k = .device_chg },
        .{ .p = "[CHG] Controller ", .k = .controller_chg },
    };
    for (kinds) |k| {
        if (!std.mem.startsWith(u8, s, k.p)) continue;
        const rest = s[k.p.len..];
        if (rest.len < ADDR_LEN or !validAddress(rest[0..ADDR_LEN])) return null;
        var e: Event = .{ .kind = k.k };
        e.address.set(rest[0..ADDR_LEN]);
        e.what.set(std.mem.trim(u8, rest[ADDR_LEN..], " "));
        return e;
    }
    return null;
}

// ---------------------------------------------------------------------
// Results of pair / connect / disconnect / trust / remove / power
// ---------------------------------------------------------------------

pub const Result = struct {
    ok: bool = false,
    /// Pairing a device that already is: as good as success.
    already: bool = false,
    /// BlueZ's reason without its "org.bluez.Error." prefix
    /// ("AuthenticationFailed", "Failed br-connection-key-missing").
    reason: Str(96) = .{},
};

/// bluetoothctl's output for one command. `exit_ok` is its exit status
/// (5.6x and later exit 1 on failure).
pub fn parseResult(text: []const u8, exit_ok: bool) Result {
    var r: Result = .{};
    var buf: [256]u8 = undefined;
    var saw_failure = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const t = cleanLine(raw, &buf);
        if (std.mem.startsWith(u8, t, "Failed to ")) {
            saw_failure = true;
            const colon = std.mem.indexOf(u8, t, ": ") orelse {
                r.reason.set(t);
                continue;
            };
            var why = t[colon + 2 ..];
            if (std.mem.startsWith(u8, why, "org.bluez.Error.")) why = why["org.bluez.Error.".len..];
            r.reason.set(why);
            if (std.mem.startsWith(u8, why, "AlreadyExists")) r.already = true;
        } else if (std.mem.indexOf(u8, t, "not available") != null and std.mem.startsWith(u8, t, "Device ")) {
            saw_failure = true;
            r.reason.set("NotAvailable");
        } else if (std.mem.startsWith(u8, t, "Pairing successful") or
            std.mem.startsWith(u8, t, "Connection successful") or
            std.mem.startsWith(u8, t, "Successful disconnected") or
            std.mem.startsWith(u8, t, "Device has been removed") or
            (std.mem.startsWith(u8, t, "Changing ") and std.mem.endsWith(u8, t, " succeeded")))
        {
            r.ok = true;
        }
    }
    if (saw_failure) r.ok = false;
    if (!r.ok and !saw_failure and exit_ok and text.len > 0) r.ok = true;
    if (!r.ok and !r.already and r.reason.len == 0) r.reason.set(if (text.len == 0) "NoAnswer" else "Failed");
    return r;
}

/// What a failure means, in words for the page.
pub fn reasonText(reason: []const u8) []const u8 {
    const has = struct {
        fn f(s: []const u8, part: []const u8) bool {
            return std.mem.indexOf(u8, s, part) != null;
        }
    }.f;
    if (has(reason, "AuthenticationFailed") or has(reason, "key-missing"))
        return "The device did not accept this computer's pairing keys. It may have been reset or paired with another computer: forget it and pair again, with the device in pairing mode.";
    if (has(reason, "AuthenticationRejected") or has(reason, "AuthenticationCanceled"))
        return "The device turned the pairing down. Put it in pairing mode and try again.";
    if (has(reason, "AuthenticationTimeout") or has(reason, "ConnectionAttemptFailed") or has(reason, "page-timeout") or has(reason, "NoAnswer"))
        return "The device did not answer. Check that it is on, close by and in pairing mode.";
    if (has(reason, "NotAvailable") or has(reason, "DoesNotExist") or has(reason, "Does Not Exist"))
        return "The device is no longer in range. Put it in pairing mode and press Scan.";
    if (has(reason, "InProgress"))
        return "This device is already being paired or connected.";
    if (has(reason, "profile-unavailable"))
        return "This computer has no way to use the device yet. For headphones and speakers, PipeWire's Bluetooth support (libspa-bluetooth) must be installed.";
    if (has(reason, "NotReady") or has(reason, "rfkill") or has(reason, "Blocked"))
        return "Bluetooth is off or blocked.";
    return "";
}

// ---------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------

const testing = std.testing;
/// tests/fixtures/bluez, wired in by build.zig's test-bluez step.
const fx = struct {
    const show = @embedFile("fx/show.txt");
    const devices = @embedFile("fx/devices.txt");
    const devices_paired = @embedFile("fx/devices-paired.txt");
    const devices_connected = @embedFile("fx/devices-connected.txt");
    const info1 = @embedFile("fx/info-1.txt");
    const info2 = @embedFile("fx/info-2.txt");
    const monitor = @embedFile("fx/monitor.txt");
    const info_connected = @embedFile("fx/info-connected-synthetic.txt");
    const info_keyboard = @embedFile("fx/info-keyboard-synthetic.txt");
    const devices_nearby = @embedFile("fx/devices-nearby-synthetic.txt");
    const show_blocked = @embedFile("fx/show-blocked-synthetic.txt");
    const show_none = @embedFile("fx/show-none-synthetic.txt");
    const monitor_events = @embedFile("fx/monitor-events-synthetic.txt");
    const pair_ok = @embedFile("fx/pair-ok-synthetic.txt");
    const pair_failed = @embedFile("fx/pair-failed-synthetic.txt");
    const pair_exists = @embedFile("fx/pair-exists-synthetic.txt");
    const connect_failed = @embedFile("fx/connect-failed-synthetic.txt");
    const connect_ok = @embedFile("fx/connect-ok-synthetic.txt");
};

test "addresses" {
    try testing.expect(validAddress("00:11:22:33:44:0A"));
    try testing.expect(validAddress("aa:bb:cc:dd:ee:ff"));
    try testing.expect(!validAddress("00:11:22:33:44:0"));
    try testing.expect(!validAddress("00-11-22-33-44-0A"));
    try testing.expect(!validAddress("00:11:22:33:44:0G"));
    try testing.expect(!validAddress("00:11:22:33:44:0A; rm"));
}

test "real adapter: powered, not discovering, not pairable without an agent" {
    const a = parseShow(fx.show);
    try testing.expect(a.present);
    try testing.expectEqualStrings("00:11:22:33:44:00", a.address.get());
    try testing.expectEqualStrings("host", a.alias.get());
    try testing.expect(a.powered);
    try testing.expectEqual(PowerState.on, a.power_state);
    try testing.expect(!a.discovering);
    try testing.expect(!a.pairable);
}

test "adapter blocked, and none at all" {
    const b = parseShow(fx.show_blocked);
    try testing.expect(b.present and !b.powered);
    try testing.expectEqual(PowerState.off_blocked, b.power_state);
    try testing.expect(!parseShow(fx.show_none).present);
    try testing.expect(!parseShow("").present);
}

test "rfkill lines" {
    const none = parseRfkill("");
    try testing.expect(!none.present);
    const ok = parseRfkill("0 0\n");
    try testing.expect(ok.present and !ok.soft and !ok.hard);
    const soft = parseRfkill("1 0\n");
    try testing.expect(soft.soft and !soft.hard);
    const hard = parseRfkill("0 0\n0 1\n");
    try testing.expect(!hard.soft and hard.hard);
}

test "real devices: two paired headphones, neither trusted nor connected" {
    var devs: [8]Device = undefined;
    try testing.expectEqual(@as(usize, 2), parseDeviceList(fx.devices, &devs));
    try testing.expectEqual(@as(usize, 2), parseDeviceList(fx.devices_paired, &devs));
    try testing.expectEqual(@as(usize, 0), parseDeviceList(fx.devices_connected, &devs));
    var d: Device = .{};
    try testing.expect(parseInfo(fx.info2, &d));
    try testing.expectEqualStrings("00:11:22:33:44:02", d.address.get());
    try testing.expectEqualStrings("Nothing Headphone (1)", d.name.get());
    try testing.expectEqualStrings("audio-headset", d.icon.get());
    try testing.expect(d.paired and d.bonded and !d.trusted and !d.connected and !d.blocked);
    try testing.expect(d.battery == null);
    try testing.expect(d.isAudio());
    try testing.expectEqual(@as(u32, 0x240404), d.class);
    var e: Device = .{};
    try testing.expect(parseInfo(fx.info1, &e));
    try testing.expectEqualStrings("Nothing Ear", e.name.get());
    // "DBG:" noise and the BREDR./LE. transport lines change nothing.
    try testing.expect(e.paired and !e.connected);
}

test "connected device with a battery; a keyboard is not audio" {
    var d: Device = .{};
    try testing.expect(parseInfo(fx.info_connected, &d));
    try testing.expect(d.connected and d.trusted);
    try testing.expectEqual(@as(?u8, 80), d.battery);
    var k: Device = .{};
    try testing.expect(parseInfo(fx.info_keyboard, &k));
    try testing.expect(!k.isAudio() and !k.paired);
    var gone: Device = .{};
    try testing.expect(!parseInfo("Device 00:11:22:33:44:55 not available\nDeviceSet 00:11:22:33:44:55 not available\n", &gone));
}

test "a whole refresh, ordered: connected, paired, named nearby, unnamed" {
    var text: [8192]u8 = undefined;
    const t = try std.fmt.bufPrint(&text, "@@rfkill\n0 0\n\n@@show\n{s}\n@@devices\n{s}\n@@info 00:11:22:33:44:01\n{s}\n@@info 00:11:22:33:44:02\n{s}", .{ fx.show, fx.devices_nearby, fx.info1, fx.info_connected });
    var snap: Snapshot = .{};
    parseAll(t, &snap);
    try testing.expect(snap.ok and snap.adapter.present and snap.rfkill.present);
    try testing.expectEqual(@as(usize, 5), snap.n);
    var idx: [MAX_DEVICES]usize = undefined;
    const n = order(&snap, &idx);
    try testing.expectEqual(@as(usize, 5), n);
    try testing.expectEqualStrings("Nothing Headphone (1)", snap.devices[idx[0]].name.get());
    try testing.expect(snap.devices[idx[0]].connected);
    try testing.expectEqualStrings("Nothing Ear", snap.devices[idx[1]].name.get());
    // Nearby: named ones first; the unnamed one last, shown without a name.
    try testing.expect(!snap.devices[idx[2]].paired);
    try testing.expectEqualStrings("", snap.devices[idx[4]].displayName());
    // A name with markup characters is kept as it is (the page escapes it).
    try testing.expect(snap.find("00:11:22:33:44:0C").?.name.get()[0] == '<');
    try testing.expect(snap.find("00:11:22:33:44:99") == null);
    var empty: Snapshot = .{};
    parseAll("", &empty);
    try testing.expect(!empty.ok);
}

test "monitor: terminal codes and prompts removed; device and controller events" {
    var buf: [256]u8 = undefined;
    var lines = std.mem.splitScalar(u8, fx.monitor_events, '\n');
    var kinds: [8]EventKind = undefined;
    var n: usize = 0;
    while (lines.next()) |l| {
        if (parseEvent(l)) |e| {
            kinds[n] = e.kind;
            n += 1;
        }
    }
    try testing.expectEqual(@as(usize, 5), n);
    try testing.expectEqual(EventKind.device_chg, kinds[0]);
    try testing.expectEqual(EventKind.device_new, kinds[2]);
    try testing.expectEqual(EventKind.controller_chg, kinds[3]);
    try testing.expectEqual(EventKind.device_del, kinds[4]);
    const e = parseEvent("\x1b[0;94m[Nothing Headphone (1)]> \x1b[0m\r\x1b[K\r[\x1b[0;93mCHG\x1b[0m] Device 00:11:22:33:44:02 Battery Percentage: 0x4b (75)").?;
    try testing.expectEqualStrings("00:11:22:33:44:02", e.address.get());
    try testing.expectEqualStrings("Battery Percentage: 0x4b (75)", e.what.get());
    try testing.expectEqualStrings("Failed to register agent: org.bluez.Error.InvalidArguments", cleanLine("\x1b[0;94m[bluetoothctl]> \x1b[0m\r\x1b[K\rFailed to register agent: org.bluez.Error.InvalidArguments", &buf));
    // The real monitor's first seconds: no device events, nothing breaks.
    var real = std.mem.splitScalar(u8, fx.monitor, '\n');
    while (real.next()) |l| try testing.expect(parseEvent(l) == null or parseEvent(l).?.kind == .controller_chg);
}

test "results: pairing, already paired, failures in words" {
    const ok = parseResult(fx.pair_ok, true);
    try testing.expect(ok.ok);
    const failed = parseResult(fx.pair_failed, false);
    try testing.expect(!failed.ok and !failed.already);
    try testing.expectEqualStrings("AuthenticationFailed", failed.reason.get());
    try testing.expect(std.mem.indexOf(u8, reasonText(failed.reason.get()), "forget it and pair again") != null);
    const exists = parseResult(fx.pair_exists, false);
    try testing.expect(exists.already and !exists.ok);
    const cf = parseResult(fx.connect_failed, false);
    try testing.expectEqualStrings("Failed br-connection-key-missing", cf.reason.get());
    try testing.expect(reasonText(cf.reason.get()).len > 0);
    try testing.expect(parseResult(fx.connect_ok, true).ok);
    try testing.expect(parseResult("Changing 00:11:22:33:44:02 trust succeeded\n", true).ok);
    try testing.expect(parseResult("[CHG] Device 00:11:22:33:44:02 Trusted: yes\nChanging 00:11:22:33:44:02 trust succeeded\n", true).ok);
    try testing.expect(parseResult("[DEL] Device 00:11:22:33:44:02 Nothing Ear\nDevice has been removed\n", true).ok);
    const gone = parseResult("Device 00:11:22:33:44:55 not available\n", false);
    try testing.expectEqualStrings("NotAvailable", gone.reason.get());
    const silent = parseResult("", false);
    try testing.expectEqualStrings("NoAnswer", silent.reason.get());
    try testing.expectEqualStrings("", reasonText("SomethingNew"));
}

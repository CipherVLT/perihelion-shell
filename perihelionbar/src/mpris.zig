//! Media players over D-Bus (MPRIS), event-driven.
//!
//! The bar used to run a `sh` with up to five `playerctl` calls every 2 s,
//! with or without a player. Here one connection listens: players announce
//! track and status changes themselves (PropertiesChanged, Seeked), and the
//! bus announces players that come and go (NameOwnerChanged). With no player,
//! or a paused one, nothing wakes the bar.
//!
//! Nothing blocks: requests are sent and their answers are handled when the
//! main loop sees the socket readable. The position is not announced, so a
//! playing player's is counted from the last known value and asked for again
//! every RESYNC_MS, which also catches players that forget to announce.
const std = @import("std");
const dbus = @import("dbus.zig");

const PREFIX = "org.mpris.MediaPlayer2.";
const OBJECT = "/org/mpris/MediaPlayer2";
const PLAYER_IFACE = "org.mpris.MediaPlayer2.Player";
const PROPS_IFACE = "org.freedesktop.DBus.Properties";
const BUS = "org.freedesktop.DBus";
const MAX_PLAYERS = 12;
const RESYNC_MS: i64 = 10_000;

const Status = enum { stopped, paused, playing };

fn Str(comptime max: usize) type {
    return struct {
        buf: [max]u8 = undefined,
        len: usize = 0,

        fn get(self: *const @This()) []const u8 {
            return self.buf[0..self.len];
        }
        /// Cuts on a UTF-8 boundary; control characters (the text below is
        /// split on line breaks) become spaces.
        fn set(self: *@This(), s: []const u8) void {
            var n = @min(s.len, max);
            if (n < s.len) while (n > 0 and s[n] & 0xC0 == 0x80) : (n -= 1) {};
            for (s[0..n], self.buf[0..n]) |c, *d| d.* = if (c < 0x20) ' ' else c;
            self.len = n;
        }
    };
}

const Player = struct {
    name: Str(128) = .{}, // without PREFIX, as playerctl names it
    owner: Str(64) = .{}, // the unique name its signals come from
    status: Status = .stopped,
    title: Str(256) = .{},
    artist: Str(128) = .{},
    length_us: i64 = -1,
    pos_us: i64 = -1,
    pos_ms: i64 = 0, // when pos_us was true
    rate: f64 = 1,
    request: u32 = 0, // serial of the GetAll under way
    asked_ms: i64 = 0,

    fn position(self: *const Player, now_ms: i64) i64 {
        if (self.pos_us < 0 or self.status != .playing) return self.pos_us;
        const gone: f64 = @floatFromInt(@max(0, now_ms - self.pos_ms) * 1000);
        const at = self.pos_us + std.math.lossyCast(i64, gone * self.rate);
        return if (self.length_us > 0) @min(at, self.length_us) else at;
    }

    /// Applies one a{sv} of Player properties; true when the track or the
    /// status is among them.
    fn apply(self: *Player, r: *dbus.Reader, now_ms: i64) !bool {
        // What was counted so far, before a new status changes the counting.
        const at = self.position(now_ms);
        var known = false;
        var pos: ?i64 = null;
        const bytes = try r.readU32();
        try r.alignTo(8);
        const end = r.pos + bytes;
        if (end > r.bytes.len) return error.Truncated;
        while (r.pos < end) {
            try r.alignTo(8);
            const key = try r.readStringLike();
            const sig = try r.readSignature();
            if (std.mem.eql(u8, key, "PlaybackStatus") and std.mem.eql(u8, sig, "s")) {
                const s = try r.readStringLike();
                self.status = if (std.mem.eql(u8, s, "Playing")) .playing else if (std.mem.eql(u8, s, "Paused")) .paused else .stopped;
                known = true;
            } else if (std.mem.eql(u8, key, "Metadata") and std.mem.eql(u8, sig, "a{sv}")) {
                try self.applyMetadata(r);
                known = true;
            } else if (std.mem.eql(u8, key, "Position") and std.mem.eql(u8, sig, "x")) {
                pos = @bitCast(try r.readU64());
            } else if (std.mem.eql(u8, key, "Rate") and std.mem.eql(u8, sig, "d")) {
                const v: f64 = @bitCast(try r.readU64());
                self.rate = if (v > 0 and v < 100) v else 1;
            } else try r.skip(sig);
        }
        self.pos_us = pos orelse at;
        self.pos_ms = now_ms;
        return known;
    }

    fn applyMetadata(self: *Player, r: *dbus.Reader) !void {
        self.title.len = 0;
        self.artist.len = 0;
        self.length_us = -1;
        const bytes = try r.readU32();
        try r.alignTo(8);
        const end = r.pos + bytes;
        if (end > r.bytes.len) return error.Truncated;
        while (r.pos < end) {
            try r.alignTo(8);
            const key = try r.readStringLike();
            const sig = try r.readSignature();
            if (std.mem.eql(u8, key, "xesam:title") and std.mem.eql(u8, sig, "s")) {
                self.title.set(try r.readStringLike());
            } else if (std.mem.eql(u8, key, "xesam:artist") and std.mem.eql(u8, sig, "as")) {
                // Several artists are joined, as playerctl does.
                var joined: [256]u8 = undefined;
                var w: std.Io.Writer = .fixed(&joined);
                const list_bytes = try r.readU32();
                const list_end = r.pos + list_bytes;
                if (list_end > r.bytes.len) return error.Truncated;
                var first = true;
                while (r.pos < list_end) {
                    const one = try r.readStringLike();
                    if (!first) w.writeAll(", ") catch {};
                    w.writeAll(one) catch {};
                    first = false;
                }
                self.artist.set(w.buffered());
            } else if (std.mem.eql(u8, key, "mpris:length") and (std.mem.eql(u8, sig, "x") or std.mem.eql(u8, sig, "t"))) {
                self.length_us = @bitCast(try r.readU64());
            } else try r.skip(sig);
        }
    }

    fn write(self: *const Player, w: *std.Io.Writer, now_ms: i64) !void {
        const status = switch (self.status) {
            .stopped => "Stopped",
            .paused => "Paused",
            .playing => "Playing",
        };
        try w.print("{s}|{s}|{s} - {s}\n", .{ self.name.get(), status, self.artist.get(), self.title.get() });
        const pos = self.position(now_ms);
        if (pos >= 0) try w.print("{d}.{d:0>6}", .{ @as(u64, @intCast(@divTrunc(pos, 1_000_000))), @as(u64, @intCast(@mod(pos, 1_000_000))) });
        try w.writeAll("|");
        if (self.length_us >= 0) try w.print("{d}", .{self.length_us});
    }

    fn shown(self: *const Player) bool {
        return self.status != .stopped and (self.title.len > 0 or self.artist.len > 0);
    }
};

pub const Players = struct {
    conn: ?dbus.Connection = null,
    list: [MAX_PLAYERS]Player = undefined,
    len: usize = 0,
    names_request: u32 = 0,
    text_buf: [1024]u8 = undefined,
    text_len: usize = 0,

    /// Connects and asks who is there. Without a session bus there is simply
    /// no media, as before without playerctl.
    pub fn init() Players {
        var self = Players{};
        self.conn = dbus.Connection.connect() catch return self;
        self.subscribe() catch self.drop();
        return self;
    }

    pub fn deinit(self: *Players) void {
        self.drop();
    }

    pub fn fd(self: *const Players) std.posix.fd_t {
        return if (self.conn) |c| c.fd else -1;
    }

    /// "PLAYER|STATUS|ARTIST - TITLE\nPOSITION_SECONDS|LENGTH_US", plus a
    /// line "playing" when the one shown is paused and another one plays;
    /// empty without a player. What the bar's drawing code reads.
    pub fn text(self: *const Players) []const u8 {
        return self.text_buf[0..self.text_len];
    }

    fn drop(self: *Players) void {
        if (self.conn) |*c| c.close();
        self.conn = null;
        self.len = 0;
    }

    fn subscribe(self: *Players) !void {
        try self.match("type='signal',path='" ++ OBJECT ++ "',interface='" ++ PROPS_IFACE ++ "',member='PropertiesChanged',arg0='" ++ PLAYER_IFACE ++ "'");
        try self.match("type='signal',path='" ++ OBJECT ++ "',interface='" ++ PLAYER_IFACE ++ "',member='Seeked'");
        try self.match("type='signal',sender='" ++ BUS ++ "',member='NameOwnerChanged',arg0namespace='org.mpris.MediaPlayer2'");
        self.names_request = try self.conn.?.request(.{
            .destination = BUS,
            .path = "/org/freedesktop/DBus",
            .interface = BUS,
            .member = "ListNames",
        }, .{});
    }

    fn match(self: *Players, rule: []const u8) !void {
        try self.conn.?.addMatch(rule);
    }

    fn find(self: *Players, name: []const u8) ?usize {
        for (self.list[0..self.len], 0..) |*p, i| if (std.mem.eql(u8, p.name.get(), name)) return i;
        return null;
    }

    fn ask(self: *Players, p: *Player, now_ms: i64) !void {
        var name_buf: [PREFIX.len + 128]u8 = undefined;
        const gpa = std.heap.c_allocator;
        var body: std.ArrayList(u8) = .empty;
        defer body.deinit(gpa);
        try dbus.appendStringLike(&body, gpa, PLAYER_IFACE);
        p.request = try self.conn.?.request(.{
            .destination = std.fmt.bufPrint(&name_buf, PREFIX ++ "{s}", .{p.name.get()}) catch unreachable,
            .path = OBJECT,
            .interface = PROPS_IFACE,
            .member = "GetAll",
        }, .{ .bytes = body.items, .signature = "s" });
        p.asked_ms = now_ms;
    }

    fn appeared(self: *Players, bus_name: []const u8, owner: []const u8, now_ms: i64) !void {
        if (!std.mem.startsWith(u8, bus_name, PREFIX)) return;
        const name = bus_name[PREFIX.len..];
        // playerctld only repeats another player (playerctl hides it too).
        if (name.len == 0 or name.len > 128 or std.mem.eql(u8, name, "playerctld")) return;
        const i = self.find(name) orelse blk: {
            if (self.len == MAX_PLAYERS) return;
            self.len += 1;
            break :blk self.len - 1;
        };
        self.list[i] = .{};
        self.list[i].name.set(name);
        self.list[i].owner.set(owner);
        try self.ask(&self.list[i], now_ms);
    }

    fn vanished(self: *Players, bus_name: []const u8) void {
        if (!std.mem.startsWith(u8, bus_name, PREFIX)) return;
        const i = self.find(bus_name[PREFIX.len..]) orelse return;
        std.mem.copyForwards(Player, self.list[i .. self.len - 1], self.list[i + 1 .. self.len]);
        self.len -= 1;
    }

    /// Handles one message. True when text() changed.
    pub fn onReadable(self: *Players, now_ms: i64) bool {
        const c = if (self.conn) |*conn| conn else return false;
        const msg = c.readMessage(std.heap.c_allocator) catch {
            self.drop();
            return self.compose(now_ms);
        };
        defer msg.deinit();
        // A malformed message is one player's problem: skip it.
        self.handle(&msg, now_ms) catch {};
        return self.compose(now_ms);
    }

    fn handle(self: *Players, msg: *const dbus.Message, now_ms: i64) !void {
        var r = msg.bodyReader();
        const sig = msg.signature orelse "";
        switch (msg.msg_type) {
            .method_return => {
                const serial = msg.reply_serial orelse return;
                if (serial == self.names_request and std.mem.eql(u8, sig, "as")) {
                    const end = try r.readU32() + r.pos;
                    while (r.pos < end) try self.appeared(try r.readStringLike(), "", now_ms);
                    return;
                }
                if (!std.mem.eql(u8, sig, "a{sv}")) return;
                for (self.list[0..self.len]) |*p| {
                    if (p.request != serial) continue;
                    p.request = 0;
                    p.owner.set(msg.sender orelse "");
                    _ = try p.apply(&r, now_ms);
                    return;
                }
            },
            .signal => {
                const member = msg.member orelse return;
                const sender = msg.sender orelse return;
                if (std.mem.eql(u8, member, "NameOwnerChanged") and std.mem.eql(u8, sig, "sss")) {
                    const name = try r.readStringLike();
                    _ = try r.readStringLike();
                    const owner = try r.readStringLike();
                    if (owner.len == 0) self.vanished(name) else try self.appeared(name, owner, now_ms);
                } else if (std.mem.eql(u8, member, "PropertiesChanged") and std.mem.eql(u8, sig, "sa{sv}as")) {
                    if (!std.mem.eql(u8, try r.readStringLike(), PLAYER_IFACE)) return;
                    const start = r;
                    for (self.list[0..self.len]) |*p| {
                        if (!std.mem.eql(u8, p.owner.get(), sender)) continue;
                        r = start;
                        const known = try p.apply(&r, now_ms);
                        // Named but without its value: ask. A new track or
                        // status also moves the position, which is never
                        // announced.
                        const named = try r.readU32() > 0;
                        if (known or named) try self.ask(p, now_ms);
                    }
                } else if (std.mem.eql(u8, member, "Seeked") and std.mem.eql(u8, sig, "x")) {
                    const pos: i64 = @bitCast(try r.readU64());
                    for (self.list[0..self.len]) |*p| {
                        if (!std.mem.eql(u8, p.owner.get(), sender)) continue;
                        p.pos_us = pos;
                        p.pos_ms = now_ms;
                    }
                }
            },
            else => {},
        }
    }

    /// Moves the position on (call every 2 s or so, on a tick that runs
    /// anyway). True when text() changed.
    pub fn tick(self: *Players, now_ms: i64) bool {
        if (self.conn == null) return false;
        for (self.list[0..self.len]) |*p| {
            if (p.status == .playing and now_ms - p.asked_ms >= RESYNC_MS) self.ask(p, now_ms) catch {};
        }
        return self.compose(now_ms);
    }

    fn compose(self: *Players, now_ms: i64) bool {
        var new: [1024]u8 = undefined;
        var w: std.Io.Writer = .fixed(&new);
        for (self.list[0..self.len]) |*p| {
            if (!p.shown()) continue;
            p.write(&w, now_ms) catch {};
            if (p.status != .playing) for (self.list[0..self.len]) |*other| {
                if (other.status != .playing) continue;
                w.writeAll("\nplaying") catch {};
                break;
            };
            break;
        }
        if (std.mem.eql(u8, w.buffered(), self.text())) return false;
        self.text_len = w.buffered().len;
        @memcpy(self.text_buf[0..self.text_len], w.buffered());
        return true;
    }
};

// --- tests -----------------------------------------------------------------

const t = std.testing;

/// Builds message bodies the way a player would send them.
const Body = struct {
    list: std.ArrayList(u8) = .empty,

    fn key(b: *Body, name: []const u8, sig: []const u8) !void {
        try dbus.alignTo(&b.list, t.allocator, 8);
        try dbus.appendStringLike(&b.list, t.allocator, name);
        try dbus.appendSignature(&b.list, t.allocator, sig);
    }
    fn str(b: *Body, s: []const u8) !void {
        try dbus.appendStringLike(&b.list, t.allocator, s);
    }
    fn int(b: *Body, v: u64) !void {
        try dbus.alignTo(&b.list, t.allocator, 8);
        var raw: [8]u8 = undefined;
        std.mem.writeInt(u64, &raw, v, .little);
        try b.list.appendSlice(t.allocator, &raw);
    }
    /// Starts an array; `endArray` writes its length.
    fn array(b: *Body, alignment: usize) ![2]usize {
        try dbus.appendU32(&b.list, t.allocator, 0);
        const len_at = b.list.items.len - 4;
        try dbus.alignTo(&b.list, t.allocator, alignment);
        return .{ len_at, b.list.items.len };
    }
    fn endArray(b: *Body, a: [2]usize) void {
        std.mem.writeInt(u32, b.list.items[a[0]..][0..4], @intCast(b.list.items.len - a[1]), .little);
    }
    fn props(b: *Body, status: []const u8, title: []const u8, pos: ?u64) !void {
        const all = try b.array(8);
        try b.key("Volume", "d"); // something to skip
        try b.int(0);
        try b.key("PlaybackStatus", "s");
        try b.str(status);
        try b.key("Metadata", "a{sv}");
        const meta = try b.array(8);
        try b.key("mpris:length", "x");
        try b.int(200_000_000);
        try b.key("xesam:contributor", "a(sas)"); // nested, to skip
        const odd = try b.array(8);
        try dbus.alignTo(&b.list, t.allocator, 8);
        try b.str("role");
        const who = try b.array(4);
        try b.str("x");
        b.endArray(who);
        b.endArray(odd);
        try b.key("xesam:artist", "as");
        const artists = try b.array(4);
        try b.str("A");
        try b.str("B");
        b.endArray(artists);
        try b.key("xesam:title", "s");
        try b.str(title);
        b.endArray(meta);
        if (pos) |p| {
            try b.key("Position", "x");
            try b.int(p);
        }
        b.endArray(all);
    }
    fn msg(b: *const Body, kind: dbus.MessageType, member: ?[]const u8, sender: []const u8, sig: []const u8, reply: ?u32) dbus.Message {
        return .{ .gpa = t.allocator, .header_buf = &.{}, .body = b.list.items, .msg_type = kind, .serial = 1, .path = null, .interface = null, .member = member, .error_name = null, .destination = null, .sender = sender, .signature = sig, .reply_serial = reply };
    }
    fn deinit(b: *Body) void {
        b.list.deinit(t.allocator);
    }
};

fn testPlayer(name: []const u8, owner: []const u8, request: u32) Player {
    var p = Player{ .request = request };
    p.name.set(name);
    p.owner.set(owner);
    return p;
}

test "a player's answer becomes the bar's text, and its position moves on" {
    var ps = Players{};
    ps.list[0] = testPlayer("spotify", "", 7);
    ps.len = 1;
    var b = Body{};
    defer b.deinit();
    try b.props("Playing", "Song", 1_500_000);
    const m = b.msg(.method_return, null, ":1.5", "a{sv}", 7);
    try ps.handle(&m, 1000);
    try t.expectEqualStrings(":1.5", ps.list[0].owner.get());
    try t.expect(ps.compose(1000));
    try t.expectEqualStrings("spotify|Playing|A, B - Song\n1.500000|200000000", ps.text());
    try t.expect(!ps.compose(1000)); // nothing new
    try t.expect(ps.compose(3000));
    try t.expectEqualStrings("spotify|Playing|A, B - Song\n3.500000|200000000", ps.text());
    try t.expect(ps.compose(900_000)); // never past the end
    try t.expectEqualStrings("spotify|Playing|A, B - Song\n200.000000|200000000", ps.text());
}

test "stopped players are skipped; a paused one first still reports the other playing" {
    var ps = Players{};
    ps.list[0] = testPlayer("firefox.instance_1", ":1.1", 0);
    ps.list[0].title.set("old tab"); // stopped
    ps.list[1] = testPlayer("mpv", ":1.2", 0);
    ps.list[1].title.set("Film\nname");
    ps.list[1].status = .paused;
    ps.list[2] = testPlayer("spotify", ":1.3", 0);
    ps.list[2].title.set("S");
    ps.list[2].status = .playing;
    ps.len = 3;
    _ = ps.compose(0);
    try t.expectEqualStrings("mpv|Paused| - Film name\n|\nplaying", ps.text());
    ps.vanished(PREFIX ++ "mpv");
    _ = ps.compose(0);
    try t.expectEqualStrings("spotify|Playing| - S\n|", ps.text());
    ps.vanished(PREFIX ++ "spotify");
    _ = ps.compose(0);
    try t.expectEqualStrings("", ps.text());
}

test "long text is cut between characters" {
    var s = Str(4){};
    s.set("abc\u{e9}");
    try t.expectEqualStrings("abc", s.get());
    s.set("ab\u{e9}");
    try t.expectEqualStrings("ab\u{e9}", s.get());
}

test "a truncated message is an error, not a read past the end" {
    var b = Body{};
    defer b.deinit();
    try b.props("Playing", "Song", 1);
    for (0..b.list.items.len) |n| {
        var r = dbus.Reader{ .bytes = b.list.items[0..n] };
        var p = Player{};
        try t.expectError(error.Truncated, p.apply(&r, 0));
    }
}

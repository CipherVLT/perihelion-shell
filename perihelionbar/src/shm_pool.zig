//! Reused wl_shm buffers for one surface.
//!
//! A surface owns one Pool with a fixed number of slots (2 or 3). Drawing a
//! frame asks the pool for a free slot (`acquire`), paints into its pixels,
//! attaches its buffer and hands it back with `present`, which marks it busy
//! until the compositor sends wl_buffer.release. A busy slot is never painted.
//! Buffers are created once per size and reused; a new size, `reset` or
//! `deinit` destroys every buffer (wl_buffer.destroy + munmap), and the
//! counters in `stats` let tests check that creates and destroys balance.
//!
//! Each slot also keeps `stale`: the area painted into other slots since this
//! one was last current. A caller that repaints only what changed paints
//! `stale` plus its own new damage; a caller that repaints the whole frame
//! can ignore it.
//!
//! This file needs nothing but std: the Wayland side comes in through
//! `WlBackend(wl)`, given the generated `wl` namespace of the build that uses
//! it, and the tests use a fake backend.

const std = @import("std");
const posix = std.posix;

pub const MAX_SLOTS: usize = 3;
/// Pool.trimIdle: a spare buffer unused this long is dropped; each time the
/// pool has to make one again the wait doubles, up to TRIM_AFTER_MAX_MS.
pub const TRIM_AFTER_MS: i64 = 10_000;
pub const TRIM_AFTER_MAX_MS: i64 = 300_000;

pub const Rect = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,

    pub fn isEmpty(r: Rect) bool {
        return r.w <= 0 or r.h <= 0;
    }

    pub fn unite(a: Rect, b: Rect) Rect {
        if (a.isEmpty()) return b;
        if (b.isEmpty()) return a;
        const x0 = @min(a.x, b.x);
        const y0 = @min(a.y, b.y);
        const x1 = @max(a.x + a.w, b.x + b.w);
        const y1 = @max(a.y + a.h, b.y + b.h);
        return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
    }

    fn overlapsOrTouches(a: Rect, b: Rect) bool {
        return a.x <= b.x + b.w and b.x <= a.x + a.w and a.y <= b.y + b.h and b.y <= a.y + a.h;
    }
};

/// A small damage region: up to MAX_RECTS rectangles, or the whole surface.
/// Touching or overlapping rects merge; one more than fits collapses the
/// region to its bounding box, so it never grows.
pub const Region = struct {
    pub const MAX_RECTS: usize = 4;

    full: bool = false,
    len: u8 = 0,
    rects: [MAX_RECTS]Rect = undefined,

    pub const empty: Region = .{};
    pub const whole: Region = .{ .full = true };

    pub fn isEmpty(self: *const Region) bool {
        return !self.full and self.len == 0;
    }

    pub fn items(self: *const Region) []const Rect {
        return self.rects[0..self.len];
    }

    pub fn add(self: *Region, r: Rect) void {
        if (self.full or r.isEmpty()) return;
        var cur = r;
        // Absorb every rect cur touches (repeat: a merge can reach more).
        var merged = true;
        while (merged) {
            merged = false;
            var i: usize = 0;
            while (i < self.len) {
                if (self.rects[i].overlapsOrTouches(cur)) {
                    cur = cur.unite(self.rects[i]);
                    self.rects[i] = self.rects[self.len - 1];
                    self.len -= 1;
                    merged = true;
                } else i += 1;
            }
        }
        if (self.len < MAX_RECTS) {
            self.rects[self.len] = cur;
            self.len += 1;
            return;
        }
        var box = cur;
        for (self.items()) |x| box = box.unite(x);
        self.rects[0] = box;
        self.len = 1;
    }

    pub fn addRegion(self: *Region, other: *const Region) void {
        if (other.full) {
            self.* = whole;
            return;
        }
        for (other.items()) |r| self.add(r);
    }

    /// Every part of the region lies inside `r` (an empty region does).
    pub fn within(self: *const Region, r: Rect) bool {
        if (self.full) return false;
        for (self.items()) |x| {
            if (x.x < r.x or x.y < r.y or x.x + x.w > r.x + r.w or x.y + x.h > r.y + r.h) return false;
        }
        return true;
    }

    pub fn bbox(self: *const Region, w: u32, h: u32) Rect {
        if (self.full) return .{ .x = 0, .y = 0, .w = @intCast(w), .h = @intCast(h) };
        var box = Rect{ .x = 0, .y = 0, .w = 0, .h = 0 };
        for (self.items()) |r| box = box.unite(r);
        return box;
    }
};

/// Whether two pixel rows are identical. Four 16-lane compares are OR-ed
/// before one branch: on a 2560x32 bar this checks an unchanged frame in
/// about 2 us, where std.mem.eql (one branch per 64 bytes) took 224 us.
pub fn rowsEqual(a: []const u32, b: []const u32) bool {
    std.debug.assert(a.len == b.len);
    const L = 16;
    const V = @Vector(L, u32);
    var i: usize = 0;
    while (i + 4 * L <= a.len) : (i += 4 * L) {
        var d: @Vector(L, bool) = @splat(false);
        inline for (0..4) |j| {
            const va: V = a[i + j * L ..][0..L].*;
            const vb: V = b[i + j * L ..][0..L].*;
            d = d | (va != vb);
        }
        if (@reduce(.Or, d)) return false;
    }
    while (i < a.len) : (i += 1) if (a[i] != b[i]) return false;
    return true;
}

/// The smallest rectangle holding every pixel that differs between two
/// frames of the same size, or null when they are identical.
pub fn diffBox(prev: []const u32, cur: []const u32, w: u32, h: u32) ?Rect {
    const width: usize = w;
    std.debug.assert(prev.len >= width * h and cur.len >= width * h);
    var top: ?usize = null;
    var bottom: usize = 0;
    var left: usize = width;
    var right: usize = 0;
    var y: usize = 0;
    while (y < h) : (y += 1) {
        const a = prev[y * width ..][0..width];
        const b = cur[y * width ..][0..width];
        if (rowsEqual(a, b)) continue;
        if (top == null) top = y;
        bottom = y;
        var x0: usize = 0;
        while (a[x0] == b[x0]) x0 += 1;
        var x1: usize = width - 1;
        while (a[x1] == b[x1]) x1 -= 1;
        left = @min(left, x0);
        right = @max(right, x1);
    }
    const t = top orelse return null;
    return .{
        .x = @intCast(left),
        .y = @intCast(t),
        .w = @intCast(right - left + 1),
        .h = @intCast(bottom - t + 1),
    };
}

/// One buffer. `buffer` and the mapping belong to the backend; `busy` is set
/// by `present` and cleared by the compositor's release.
pub const Slot = struct {
    buffer: ?*anyopaque = null,
    map: []align(std.heap.page_size_min) u8 = &.{},
    pixels: []u32 = &.{},
    width: u32 = 0,
    height: u32 = 0,
    busy: bool = false,
    stale: Region = Region.whole,
    /// Called (with `owner`) when the compositor releases this buffer, so an
    /// owner that found every slot busy can draw the frame it skipped.
    owner: ?*anyopaque = null,
    on_release: ?*const fn (*anyopaque) void = null,
    /// For Pool.trimIdle: the pool's present count when this slot was last
    /// presented, the count trimIdle last saw, and when it saw it change.
    presented_seq: u64 = 0,
    seen_seq: u64 = UNSEEN,
    used_ms: i64 = 0,

    /// seen_seq before trimIdle first looked at this slot.
    pub const UNSEEN: u64 = std.math.maxInt(u64);

    pub fn released(self: *Slot) void {
        self.busy = false;
        if (self.on_release) |cb| if (self.owner) |o| cb(o);
    }
};

pub const Stats = struct {
    created: u32 = 0,
    destroyed: u32 = 0,

    pub fn live(s: Stats) u32 {
        return s.created - s.destroyed;
    }
};

/// Backend: a type with
///   fn create(self: *B, slot: *Slot, w: u32, h: u32) !void  (fills buffer/map/pixels)
///   fn destroy(self: *B, slot: *Slot) void                  (frees what create made)
pub fn Pool(comptime B: type) type {
    return struct {
        const Self = @This();

        backend: *B,
        n_slots: u8,
        slots: [MAX_SLOTS]Slot = @splat(.{}),
        width: u32 = 0,
        height: u32 = 0,
        stats: Stats = .{},
        /// Presents so far (each slot keeps the number of its last one).
        seq: u64 = 0,
        /// How long a spare buffer may sit unused before trimIdle drops it,
        /// and whether one was dropped since the pool last had to make a
        /// second buffer (which then doubles trim_after_ms).
        trim_after_ms: i64 = TRIM_AFTER_MS,
        trimmed: bool = false,

        pub fn init(backend: *B, n_slots: u8) Self {
            std.debug.assert(n_slots >= 1 and n_slots <= MAX_SLOTS);
            return .{ .backend = backend, .n_slots = n_slots };
        }

        /// Where the compositor's release should report (set once, before
        /// the first acquire; slots keep it across re-creation).
        pub fn setReleaseHook(self: *Self, owner: *anyopaque, cb: *const fn (*anyopaque) void) void {
            for (&self.slots) |*s| {
                s.owner = owner;
                s.on_release = cb;
            }
        }

        /// A free slot of this size, created if needed; null while every slot
        /// is busy (draw again when one is released). A size change destroys
        /// every buffer first.
        pub fn acquire(self: *Self, w: u32, h: u32) !?*Slot {
            if (w == 0 or h == 0) return null;
            if (w != self.width or h != self.height) {
                self.reset();
                self.width = w;
                self.height = h;
            }
            // A free slot that already has a buffer first, then an empty one.
            for (self.slots[0..self.n_slots]) |*s| {
                if (s.buffer != null and !s.busy) return s;
            }
            for (self.slots[0..self.n_slots]) |*s| {
                if (s.buffer == null) {
                    // Making a second buffer again after trimIdle dropped
                    // one: this surface does need two, so wait longer
                    // before dropping it next time (no 14 MB churn).
                    if (self.trimmed and self.live() > 0) {
                        self.trim_after_ms = @min(self.trim_after_ms * 2, TRIM_AFTER_MAX_MS);
                        self.trimmed = false;
                    }
                    try self.backend.create(s, w, h);
                    s.width = w;
                    s.height = h;
                    s.busy = false;
                    s.stale = Region.whole;
                    self.stats.created += 1;
                    return s;
                }
            }
            return null;
        }

        /// `slot` was attached and committed with `damage`: it is busy until
        /// released, current (nothing stale), and every other slot now lags
        /// behind by `damage`.
        pub fn present(self: *Self, slot: *Slot, damage: *const Region) void {
            for (self.slots[0..self.n_slots]) |*s| {
                if (s == slot or s.buffer == null) continue;
                s.stale.addRegion(damage);
            }
            slot.busy = true;
            slot.stale = Region.empty;
            self.seq += 1;
            slot.presented_seq = self.seq;
        }

        fn live(self: *const Self) usize {
            var n: usize = 0;
            for (self.slots[0..self.n_slots]) |*s| {
                if (s.buffer != null) n += 1;
            }
            return n;
        }

        /// Drops spare buffers: every slot that is not the one presented
        /// last, not held by the compositor (released), and not presented
        /// for trim_after_ms. The buffer on screen always stays, and a busy
        /// one is never touched, so wl_buffer release rules hold. A slot
        /// made again later starts wholly stale (painted whole once, with
        /// only the real change damaged). Call it as often as convenient:
        /// time is taken from the calls. Returns how many were dropped.
        pub fn trimIdle(self: *Self, now_ms: i64) usize {
            var current: ?*Slot = null;
            for (self.slots[0..self.n_slots]) |*s| {
                if (s.buffer == null) continue;
                if (s.presented_seq != s.seen_seq) {
                    s.seen_seq = s.presented_seq;
                    s.used_ms = now_ms;
                }
                if (s.presented_seq > 0 and (current == null or s.presented_seq > current.?.presented_seq)) current = s;
            }
            var dropped: usize = 0;
            for (self.slots[0..self.n_slots]) |*s| {
                if (s.buffer == null or s == current or s.busy) continue;
                if (now_ms - s.used_ms < self.trim_after_ms) continue;
                self.backend.destroy(s);
                s.buffer = null;
                s.map = &.{};
                s.pixels = &.{};
                s.stale = Region.whole;
                s.presented_seq = 0;
                s.seen_seq = Slot.UNSEEN;
                s.used_ms = 0;
                self.stats.destroyed += 1;
                self.trimmed = true;
                dropped += 1;
            }
            return dropped;
        }

        /// Destroys every buffer (resize, output gone, surface hidden).
        pub fn reset(self: *Self) void {
            for (&self.slots) |*s| {
                if (s.buffer == null) continue;
                self.backend.destroy(s);
                s.buffer = null;
                s.map = &.{};
                s.pixels = &.{};
                s.busy = false;
                s.stale = Region.whole;
                s.presented_seq = 0;
                s.seen_seq = Slot.UNSEEN;
                s.used_ms = 0;
                self.stats.destroyed += 1;
            }
            self.width = 0;
            self.height = 0;
        }

        pub fn deinit(self: *Self) void {
            self.reset();
        }
    };
}

/// One frame on `pool`: take a free slot, let `ctx.paint(slot)` fill it and
/// say what changed (null: nothing, so nothing is committed and the slot
/// stays free), then `ctx.commit(slot, &damage)` and mark it presented.
/// Returns false when every slot is still held by the compositor; the caller
/// draws again from its release hook.
pub fn drawFrame(pool: anytype, w: u32, h: u32, ctx: anytype) !bool {
    const slot = (try pool.acquire(w, h)) orelse return false;
    const damage: Region = ctx.paint(slot) orelse return true;
    ctx.commit(slot, &damage);
    pool.present(slot, &damage);
    return true;
}

/// The last frame a surface committed, kept in ordinary memory so the next
/// frame can be compared with it: an identical frame is not committed at
/// all (no buffer, no damage, no work for the compositor). `update` returns
/// what to damage, or null when nothing changed; `force` commits anyway
/// (a configure must be answered with a commit).
pub const LastFrame = struct {
    gpa: std.mem.Allocator,
    pixels: []u32 = &.{},

    pub fn deinit(self: *LastFrame) void {
        self.gpa.free(self.pixels);
        self.pixels = &.{};
    }

    /// Unchanged pixels this far apart (or closer) are damaged together:
    /// fewer, wider rects are cheaper for the compositor than many slivers.
    pub const DAMAGE_GAP: usize = 32;

    /// Compares `cur` (w x h) with the frame on screen and keeps it as the new
    /// one. Returns what changed (null: nothing), or the whole surface when
    /// forced, on a new size, or with no copy to compare against. Unchanged
    /// rows are skipped with one SIMD compare; changed rows are split into
    /// runs of changed pixels, so a clock at one end and a ring at the other
    /// damage two small boxes rather than the whole bar.
    pub fn update(self: *LastFrame, cur: []const u32, w: u32, h: u32, force: bool) ?Region {
        const width: usize = w;
        std.debug.assert(cur.len >= width * h);
        if (force or self.pixels.len != cur.len) {
            if (self.pixels.len != cur.len) {
                self.gpa.free(self.pixels);
                self.pixels = self.gpa.alloc(u32, cur.len) catch {
                    self.pixels = &.{};
                    return Region.whole; // no copy to compare with next time: commit it all
                };
            }
            @memcpy(self.pixels, cur);
            return Region.whole;
        }
        var reg = Region.empty;
        var y: usize = 0;
        while (y < h) : (y += 1) {
            const a = self.pixels[y * width ..][0..width];
            const b = cur[y * width ..][0..width];
            if (rowsEqual(a, b)) continue;
            var x: usize = 0;
            while (x < width) {
                while (x < width and a[x] == b[x]) x += 1;
                if (x == width) break;
                const start = x;
                var end = x;
                var gap: usize = 0;
                while (x < width) : (x += 1) {
                    if (a[x] != b[x]) {
                        end = x;
                        gap = 0;
                    } else {
                        gap += 1;
                        if (gap > DAMAGE_GAP) break;
                    }
                }
                reg.add(.{ .x = @intCast(start), .y = @intCast(y), .w = @intCast(end - start + 1), .h = 1 });
            }
            @memcpy(a, b);
        }
        if (reg.isEmpty()) return null;
        return reg;
    }
};

/// One draw per compositor frame for a surface. `request` marks the surface
/// dirty and says whether to draw now (no frame callback outstanding); a
/// committed draw asks for a frame callback (`drew`); `done` clears it and
/// says whether something became dirty meanwhile. A clean surface requests
/// nothing, so an idle or hidden surface costs nothing: a callback that
/// never comes (output asleep, surface covered) just leaves it waiting.
/// `stuck` lets the owner give up on such a callback after WATCHDOG_MS so a
/// change still reaches the screen once the output is back, at most once per
/// WATCHDOG_MS while dirty and never as a loop.
pub const FramePacer = struct {
    /// No callback this long after a commit: nobody sees the surface (the
    /// session is locked, the output off, a fullscreen window above it).
    pub const UNSEEN_MS: i64 = 2000;
    /// The callback normally comes as soon as the surface is visible again.
    /// Should it ever get lost, the pending change is drawn after this long.
    pub const WATCHDOG_MS: i64 = 30_000;

    pending: bool = false,
    dirty: bool = false,
    since_ms: i64 = 0,

    pub fn request(self: *FramePacer) bool {
        self.dirty = true;
        return !self.pending;
    }

    /// After a draw attempt: `committed` when a frame went to the compositor
    /// (it asked for a frame callback), false when nothing changed.
    pub fn drew(self: *FramePacer, committed: bool, now_ms: i64) void {
        self.dirty = false;
        if (committed) {
            self.pending = true;
            self.since_ms = now_ms;
        }
    }

    /// frame.done: true when the owner should draw again now.
    pub fn done(self: *FramePacer) bool {
        self.pending = false;
        return self.dirty;
    }

    pub fn unseen(self: *const FramePacer, now_ms: i64) bool {
        return self.pending and now_ms - self.since_ms >= UNSEEN_MS;
    }

    pub fn stuck(self: *const FramePacer, now_ms: i64) bool {
        return self.pending and self.dirty and now_ms - self.since_ms >= WATCHDOG_MS;
    }
};

/// Whether anybody can see a surface that commits on its own schedule (the
/// desktop cards). At most once a second a commit asks for a frame callback;
/// one that stays away means locked, output off, or covered by a fullscreen
/// window, and the callback comes as soon as that ends.
pub const SeenProbe = struct {
    pub const EVERY_MS: i64 = 1000;

    waiting: bool = false,
    sent_ms: i64 = 0,
    done_ms: ?i64 = null,

    /// The commit being made now should ask for a callback.
    pub fn due(self: *const SeenProbe, now_ms: i64) bool {
        return !self.waiting and (self.done_ms == null or now_ms - self.done_ms.? >= EVERY_MS);
    }

    pub fn sent(self: *SeenProbe, now_ms: i64) void {
        self.waiting = true;
        self.sent_ms = now_ms;
    }

    pub fn done(self: *SeenProbe, now_ms: i64) void {
        self.waiting = false;
        self.done_ms = now_ms;
    }

    pub fn unseen(self: *const SeenProbe, now_ms: i64) bool {
        return self.waiting and now_ms - self.sent_ms >= FramePacer.UNSEEN_MS;
    }

    /// So late that it may have been lost: commit once more and ask again.
    pub fn lost(self: *const SeenProbe, now_ms: i64) bool {
        return self.waiting and now_ms - self.sent_ms >= FramePacer.WATCHDOG_MS;
    }
};

/// Pacing for a surface that animates (Glance, the overview): after each
/// committed animation frame, the next step waits for the compositor's
/// frame callback instead of a 16 ms timer, so frames follow the output's
/// refresh and none is drawn that the compositor would not show. If no
/// callback comes within FALLBACK_MS (output asleep, surface not shown yet:
/// the first frames are fully transparent), the next step runs anyway, so
/// an open or close animation always ends. Not animating: no deadline.
pub const AnimPacer = struct {
    pub const FALLBACK_MS: i64 = 100;

    waiting: bool = false,
    sent_ms: i64 = 0,

    /// A frame was committed with a frame callback requested.
    pub fn sent(self: *AnimPacer, now_ms: i64) void {
        self.waiting = true;
        self.sent_ms = now_ms;
    }

    /// The frame callback arrived.
    pub fn done(self: *AnimPacer) void {
        self.waiting = false;
    }

    /// Whether the next animation step may run now.
    pub fn ready(self: *const AnimPacer, now_ms: i64) bool {
        return !self.waiting or now_ms - self.sent_ms >= FALLBACK_MS;
    }

    /// When the host loop must wake for the next step (only while animating).
    pub fn deadline(self: *const AnimPacer, now_ms: i64) i64 {
        return if (self.waiting) self.sent_ms + FALLBACK_MS else now_ms;
    }

    pub fn reset(self: *AnimPacer) void {
        self.* = .{};
    }
};

/// A repeating timerfd that runs only while wanted: `sync(true)` arms it at
/// `interval_ms`, `sync(false)` stops it; the syscall happens only when the
/// state changes.
pub const AnimClock = struct {
    fd: posix.fd_t,
    interval_ms: i64,
    armed: bool = false,
    settimes: u32 = 0, // for tests: how often the timer was really changed

    pub fn sync(self: *AnimClock, want: bool) void {
        if (want == self.armed) return;
        const ns: isize = @intCast(@mod(self.interval_ms, 1000) * std.time.ns_per_ms);
        const s: isize = @intCast(@divTrunc(self.interval_ms, 1000));
        const on = std.os.linux.timespec{ .sec = s, .nsec = ns };
        const off = std.os.linux.timespec{ .sec = 0, .nsec = 0 };
        const spec = std.os.linux.itimerspec{
            .it_interval = if (want) on else off,
            .it_value = if (want) on else off,
        };
        _ = std.os.linux.timerfd_settime(self.fd, .{}, &spec, null);
        self.armed = want;
        self.settimes += 1;
    }
};

/// The real backend over a build's generated `wl` namespace: one memfd per
/// buffer, mapped once; the wl_shm_pool is destroyed right after the buffer
/// is made (the buffer keeps the memory) and the fd closed (the compositor
/// holds its own).
pub fn WlBackend(comptime wl: type) type {
    return struct {
        const Self = @This();

        shm: *wl.Shm,

        pub fn create(self: *Self, slot: *Slot, w: u32, h: u32) !void {
            const stride: usize = @as(usize, w) * 4;
            const size: usize = stride * h;
            const fd = try posix.memfd_create("perihelion-buffer", std.os.linux.MFD.CLOEXEC);
            defer _ = posix.system.close(fd);
            switch (posix.errno(posix.system.ftruncate(fd, @intCast(size)))) {
                .SUCCESS => {},
                else => return error.FTruncateFailed,
            }
            const map = try posix.mmap(null, size, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
            errdefer posix.munmap(map);
            const pool = try self.shm.createPool(fd, @intCast(size));
            defer pool.destroy();
            const buffer = try pool.createBuffer(0, @intCast(w), @intCast(h), @intCast(stride), .argb8888);
            buffer.setListener(*Slot, listener, slot);
            slot.buffer = buffer;
            slot.map = map;
            const words: [*]u32 = @ptrCast(@alignCast(map.ptr));
            slot.pixels = words[0 .. @as(usize, w) * h];
        }

        pub fn destroy(_: *Self, slot: *Slot) void {
            if (slot.buffer) |b| {
                const buffer: *wl.Buffer = @ptrCast(@alignCast(b));
                buffer.destroy();
            }
            if (slot.map.len > 0) posix.munmap(slot.map);
        }

        pub fn wlBuffer(slot: *const Slot) *wl.Buffer {
            return @ptrCast(@alignCast(slot.buffer.?));
        }

        fn listener(_: *wl.Buffer, event: wl.Buffer.Event, slot: *Slot) void {
            switch (event) {
                .release => slot.released(),
            }
        }
    };
}

// ---------------------------------------------------------------------------
// Tests: a fake backend that counts and hands out heap pixels.

const Fake = struct {
    created: u32 = 0,
    destroyed: u32 = 0,
    fail_next: bool = false,
    store: [MAX_SLOTS * 4][]u32 = undefined,
    n: usize = 0,

    fn create(self: *Fake, slot: *Slot, w: u32, h: u32) !void {
        if (self.fail_next) {
            self.fail_next = false;
            return error.OutOfMemory;
        }
        const px = try std.testing.allocator.alloc(u32, @as(usize, w) * h);
        @memset(px, 0);
        slot.pixels = px;
        slot.buffer = @ptrCast(px.ptr);
        self.created += 1;
    }

    fn destroy(self: *Fake, slot: *Slot) void {
        std.testing.allocator.free(slot.pixels);
        self.destroyed += 1;
    }
};

const tt = std.testing;

test "buffers are created once and reused" {
    var fake = Fake{};
    var pool = Pool(Fake).init(&fake, 3);
    defer pool.deinit();
    var frame: u32 = 0;
    while (frame < 100) : (frame += 1) {
        const s = (try pool.acquire(64, 8)).?;
        pool.present(s, &Region.whole);
        s.released(); // compositor done with it before the next frame
    }
    try tt.expectEqual(@as(u32, 1), fake.created);
    try tt.expectEqual(@as(u32, 1), pool.stats.live());
}

test "a busy slot is never handed out; all busy gives null" {
    var fake = Fake{};
    var pool = Pool(Fake).init(&fake, 2);
    defer pool.deinit();
    const a = (try pool.acquire(10, 10)).?;
    pool.present(a, &Region.whole);
    const b = (try pool.acquire(10, 10)).?;
    try tt.expect(a != b);
    pool.present(b, &Region.whole);
    try tt.expectEqual(@as(?*Slot, null), try pool.acquire(10, 10));
    a.released();
    try tt.expectEqual(a, (try pool.acquire(10, 10)).?);
    try tt.expectEqual(@as(u32, 2), fake.created);
}

test "a new size destroys every buffer, busy ones included" {
    var fake = Fake{};
    var pool = Pool(Fake).init(&fake, 3);
    const a = (try pool.acquire(10, 10)).?;
    pool.present(a, &Region.whole);
    _ = (try pool.acquire(10, 10)).?;
    try tt.expectEqual(@as(u32, 2), pool.stats.live());
    const c = (try pool.acquire(20, 5)).?;
    try tt.expectEqual(@as(u32, 2), fake.destroyed);
    try tt.expectEqual(@as(usize, 100), c.pixels.len);
    pool.deinit();
    try tt.expectEqual(fake.created, fake.destroyed);
    try tt.expectEqual(@as(u32, 0), pool.stats.live());
}

test "a failed create leaves the slot empty and nothing counted" {
    var fake = Fake{ .fail_next = true };
    var pool = Pool(Fake).init(&fake, 2);
    defer pool.deinit();
    try tt.expectError(error.OutOfMemory, pool.acquire(4, 4));
    try tt.expectEqual(@as(u32, 0), pool.stats.created);
    _ = (try pool.acquire(4, 4)).?;
    try tt.expectEqual(@as(u32, 1), pool.stats.live());
}

test "stale tracks what other slots painted since" {
    var fake = Fake{};
    var pool = Pool(Fake).init(&fake, 2);
    defer pool.deinit();
    const a = (try pool.acquire(100, 100)).?;
    try tt.expect(a.stale.full); // a new buffer has nothing valid
    pool.present(a, &Region.whole);
    const b = (try pool.acquire(100, 100)).?;
    pool.present(b, &Region.whole);
    a.released();
    b.released();
    // a is current up to its own frame; b's full frame came after.
    try tt.expect(a.stale.full);
    const a2 = (try pool.acquire(100, 100)).?;
    var d = Region.empty;
    d.add(.{ .x = 5, .y = 5, .w = 10, .h = 10 });
    pool.present(a2, &d);
    a2.released();
    // b now lags by exactly the clock-sized rect a2 painted.
    try tt.expect(!b.stale.full);
    try tt.expectEqual(@as(usize, 1), b.stale.len);
    try tt.expectEqual(Rect{ .x = 5, .y = 5, .w = 10, .h = 10 }, b.stale.rects[0]);
    try tt.expect(a2.stale.isEmpty());
}

test "release hook reaches the owner" {
    const Owner = struct {
        n: u32 = 0,
        fn hook(p: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(p));
            self.n += 1;
        }
    };
    var fake = Fake{};
    var owner = Owner{};
    var pool = Pool(Fake).init(&fake, 2);
    defer pool.deinit();
    pool.setReleaseHook(&owner, Owner.hook);
    const s = (try pool.acquire(4, 4)).?;
    pool.present(s, &Region.whole);
    s.released();
    try tt.expectEqual(@as(u32, 1), owner.n);
    try tt.expect(!s.busy);
}

const FakeFrame = struct {
    commits: u32 = 0,
    held: [MAX_SLOTS]?*Slot = @splat(null),
    lag: usize = 0, // how many presented buffers the compositor still holds
    unchanged: bool = false,

    fn paint(self: *FakeFrame, slot: *Slot) ?Region {
        if (self.unchanged) return null;
        @memset(slot.pixels, 0xff000000 | self.commits);
        return Region.whole;
    }
    fn commit(self: *FakeFrame, slot: *Slot, _: *const Region) void {
        self.commits += 1;
        if (self.lag == 0) return;
        // Release the oldest once more than `lag` are held.
        var i: usize = self.lag;
        if (self.held[i - 1]) |old| old.released();
        while (i > 1) : (i -= 1) self.held[i - 1] = self.held[i - 2];
        self.held[0] = slot;
    }
};

test "drawFrame: 100 frames make at most 3 buffers, even with a slow compositor" {
    inline for (.{ 0, 1, 2 }) |lag| {
        var fake = Fake{};
        var pool = Pool(Fake).init(&fake, 3);
        var ctx = FakeFrame{ .lag = lag };
        var drawn: u32 = 0;
        var i: u32 = 0;
        while (i < 100) : (i += 1) {
            if (try drawFrame(&pool, 32, 4, &ctx)) drawn += 1;
            if (lag == 0) for (&pool.slots) |*s| if (s.busy) s.released();
        }
        try tt.expectEqual(@as(u32, 100), drawn);
        try tt.expect(fake.created <= 3);
        try tt.expectEqual(@as(u32, lag + 1), fake.created);
        pool.deinit();
        try tt.expectEqual(fake.created, fake.destroyed);
    }
}

test "drawFrame: an unchanged frame commits nothing and keeps the slot free" {
    var fake = Fake{};
    var pool = Pool(Fake).init(&fake, 2);
    defer pool.deinit();
    var ctx = FakeFrame{ .unchanged = true };
    try tt.expect(try drawFrame(&pool, 8, 8, &ctx));
    try tt.expectEqual(@as(u32, 0), ctx.commits);
    for (pool.slots) |s| try tt.expect(!s.busy);
}

test "drawFrame: every slot held gives false, nothing drawn" {
    var fake = Fake{};
    var pool = Pool(Fake).init(&fake, 2);
    defer pool.deinit();
    var ctx = FakeFrame{};
    try tt.expect(try drawFrame(&pool, 8, 8, &ctx));
    try tt.expect(try drawFrame(&pool, 8, 8, &ctx));
    try tt.expect(!try drawFrame(&pool, 8, 8, &ctx));
    try tt.expectEqual(@as(u32, 2), ctx.commits);
}

test "last frame: identical frames are not committed" {
    var last = LastFrame{ .gpa = tt.allocator };
    defer last.deinit();
    var a: [16]u32 = @splat(1);
    try tt.expect(last.update(&a, 4, 4, false) != null); // first frame
    try tt.expectEqual(@as(?Region, null), last.update(&a, 4, 4, false));
    try tt.expect(last.update(&a, 4, 4, true).?.full); // forced (configure)
    a[3] = 2;
    try tt.expect(last.update(&a, 4, 4, false) != null);
    try tt.expectEqual(@as(?Region, null), last.update(&a, 4, 4, false));
    var b: [8]u32 = @splat(2); // new size
    try tt.expect(last.update(&b, 4, 2, false).?.full);
    try tt.expectEqual(@as(?Region, null), last.update(&b, 4, 2, false));
}

test "rowsEqual matches std.mem.eql at every length and position" {
    var a: [200]u32 = undefined;
    var b: [200]u32 = undefined;
    for (&a, 0..) |*p, i| p.* = @intCast(i * 2654435761 % 977);
    var len: usize = 0;
    while (len <= a.len) : (len += 1) {
        b = a;
        try tt.expect(rowsEqual(a[0..len], b[0..len]));
        var k: usize = 0;
        while (k < len) : (k += 1) {
            b = a;
            b[k] +%= 1;
            try tt.expect(!rowsEqual(a[0..len], b[0..len]));
        }
    }
}

test "last frame: damage covers only what changed" {
    const W = 400;
    const H = 30;
    var last = LastFrame{ .gpa = tt.allocator };
    defer last.deinit();
    const px = try tt.allocator.alloc(u32, W * H);
    defer tt.allocator.free(px);
    @memset(px, 0xFF101010);
    _ = last.update(px, W, H, false);

    // A ring (pill) at the left and a clock at the right change: two boxes,
    // each exactly its area, not one spanning the bar.
    var y: usize = 4;
    while (y < 26) : (y += 1) {
        var x: usize = 10;
        while (x < 50) : (x += 1) px[y * W + x] = 0xFFAA00AA; // pill 10..49 x 4..25
        x = 350;
        while (x < 380) : (x += 1) px[y * W + x] = 0xFFFFFFFF; // clock 350..379
    }
    const r = last.update(px, W, H, false).?;
    try tt.expect(!r.full);
    try tt.expectEqual(@as(usize, 2), r.items().len);
    var saw_pill = false;
    var saw_clock = false;
    for (r.items()) |rc| {
        // Region.add stores touching rows as one rect; its bottom edge is
        // inclusive of the touch row, so allow h of 22 or 23.
        if (rc.x == 10 and rc.w == 40 and rc.y == 4 and rc.h >= 22 and rc.h <= 23) saw_pill = true;
        if (rc.x == 350 and rc.w == 30 and rc.y == 4 and rc.h >= 22 and rc.h <= 23) saw_clock = true;
    }
    try tt.expect(saw_pill and saw_clock);
    // The copy now matches: the same frame again damages nothing.
    try tt.expectEqual(@as(?Region, null), last.update(px, W, H, false));

    // Two changes closer than DAMAGE_GAP join into one rect.
    px[10 * W + 100] = 1;
    px[10 * W + 100 + LastFrame.DAMAGE_GAP] = 1;
    const j = last.update(px, W, H, false).?;
    try tt.expectEqual(@as(usize, 1), j.items().len);
    try tt.expectEqual(@as(i32, 100), j.items()[0].x);
    try tt.expectEqual(@as(i32, @intCast(LastFrame.DAMAGE_GAP + 1)), j.items()[0].w);
}

test "pacer: one draw per frame, nothing when clean" {
    var p = FramePacer{};
    try tt.expect(p.request()); // idle: draw at once
    p.drew(true, 0);
    try tt.expect(!p.request()); // callback outstanding: only marked dirty
    try tt.expect(!p.request());
    try tt.expect(p.done()); // frame.done: the coalesced change is drawn
    p.drew(true, 16);
    try tt.expect(!p.done()); // nothing changed: no draw, no new callback
    try tt.expect(!p.pending);
    try tt.expect(p.request()); // and the next change draws at once
}

test "pacer: an unchanged frame asks for no callback" {
    var p = FramePacer{};
    try tt.expect(p.request());
    p.drew(false, 0);
    try tt.expect(!p.pending and !p.dirty);
}

test "pacer: a callback that never comes is given up after the watchdog only while dirty" {
    var p = FramePacer{};
    _ = p.request();
    p.drew(true, 1000);
    try tt.expect(!p.stuck(1000 + FramePacer.WATCHDOG_MS)); // clean: nothing to show
    _ = p.request();
    try tt.expect(!p.stuck(1000 + FramePacer.WATCHDOG_MS - 1));
    try tt.expect(p.stuck(1000 + FramePacer.WATCHDOG_MS));
}

test "probe: asks once a second, unseen while the answer is overdue" {
    var p = SeenProbe{};
    try tt.expect(p.due(0) and !p.unseen(99_999));
    p.sent(1000);
    try tt.expect(!p.due(9000)); // one at a time
    try tt.expect(!p.unseen(1000 + FramePacer.UNSEEN_MS - 1));
    try tt.expect(p.unseen(1000 + FramePacer.UNSEEN_MS) and !p.lost(1000 + FramePacer.UNSEEN_MS));
    try tt.expect(p.lost(1000 + FramePacer.WATCHDOG_MS));
    p.done(5000);
    try tt.expect(!p.unseen(99_999) and !p.lost(99_999));
    try tt.expect(!p.due(5999) and p.due(6000));
}

test "pacer: unseen while a committed frame's callback is overdue" {
    var p = FramePacer{};
    try tt.expect(!p.unseen(99_999)); // nothing sent: can't tell
    _ = p.request();
    p.drew(true, 1000);
    try tt.expect(!p.unseen(1000 + FramePacer.UNSEEN_MS - 1));
    try tt.expect(p.unseen(1000 + FramePacer.UNSEEN_MS));
    _ = p.done();
    try tt.expect(!p.unseen(99_999));
}

test "anim clock ticks only while wanted" {
    const linux = std.os.linux;
    const rc = linux.timerfd_create(.MONOTONIC, .{ .CLOEXEC = true, .NONBLOCK = true });
    try tt.expect(posix.errno(rc) == .SUCCESS);
    const fd: posix.fd_t = @intCast(rc);
    defer _ = posix.system.close(fd);
    var clock = AnimClock{ .fd = fd, .interval_ms = 5 };
    clock.sync(false); // already off: no syscall
    try tt.expectEqual(@as(u32, 0), clock.settimes);
    clock.sync(true);
    clock.sync(true);
    try tt.expectEqual(@as(u32, 1), clock.settimes);
    var pfd = [_]posix.pollfd{.{ .fd = fd, .events = posix.POLL.IN, .revents = 0 }};
    try tt.expectEqual(@as(usize, 1), try posix.poll(&pfd, 200));
    var n: u64 = 0;
    _ = try posix.read(fd, std.mem.asBytes(&n));
    try tt.expect(n >= 1);
    clock.sync(false);
    try tt.expectEqual(@as(u32, 2), clock.settimes);
    _ = posix.read(fd, std.mem.asBytes(&n)) catch {}; // drain a tick that raced the stop
    pfd[0].revents = 0;
    try tt.expectEqual(@as(usize, 0), try posix.poll(&pfd, 50)); // stopped: no wakeup
}

test "region merges touching rects and collapses past its capacity" {
    var r = Region.empty;
    r.add(.{ .x = 0, .y = 0, .w = 10, .h = 10 });
    r.add(.{ .x = 10, .y = 0, .w = 10, .h = 10 }); // touches: merged
    try tt.expectEqual(@as(usize, 1), r.len);
    try tt.expectEqual(Rect{ .x = 0, .y = 0, .w = 20, .h = 10 }, r.rects[0]);
    r.add(.{ .x = 100, .y = 0, .w = 1, .h = 1 });
    r.add(.{ .x = 200, .y = 0, .w = 1, .h = 1 });
    r.add(.{ .x = 300, .y = 0, .w = 1, .h = 1 });
    try tt.expectEqual(@as(usize, 4), r.len);
    r.add(.{ .x = 400, .y = 50, .w = 1, .h = 1 }); // fifth: bounding box
    try tt.expectEqual(@as(usize, 1), r.len);
    try tt.expectEqual(Rect{ .x = 0, .y = 0, .w = 401, .h = 51 }, r.rects[0]);
    r.add(.{ .x = 0, .y = 0, .w = 0, .h = 5 }); // empty: ignored
    try tt.expectEqual(@as(usize, 1), r.len);
    var w = Region.whole;
    w.add(.{ .x = 1, .y = 1, .w = 1, .h = 1 });
    try tt.expect(w.full);
}

test "diffBox finds the changed area, null when identical" {
    var a: [8 * 4]u32 = @splat(0);
    var b = a;
    try tt.expectEqual(@as(?Rect, null), diffBox(&a, &b, 8, 4));
    b[1 * 8 + 2] = 7;
    b[2 * 8 + 5] = 7;
    try tt.expectEqual(Rect{ .x = 2, .y = 1, .w = 4, .h = 2 }, diffBox(&a, &b, 8, 4).?);
    a = b;
    b[3 * 8 + 7] = 1;
    try tt.expectEqual(Rect{ .x = 7, .y = 3, .w = 1, .h = 1 }, diffBox(&a, &b, 8, 4).?);
}

test "AnimPacer: steps on the frame callback, or after the fallback" {
    var p = AnimPacer{};
    try tt.expect(p.ready(0));
    try tt.expectEqual(@as(i64, 5), p.deadline(5));
    p.sent(10);
    try tt.expect(!p.ready(11));
    try tt.expect(!p.ready(10 + AnimPacer.FALLBACK_MS - 1));
    try tt.expectEqual(10 + AnimPacer.FALLBACK_MS, p.deadline(12));
    p.done();
    try tt.expect(p.ready(12));
    p.sent(20);
    try tt.expect(p.ready(20 + AnimPacer.FALLBACK_MS)); // no callback: go anyway
    p.reset();
    try tt.expect(p.ready(0) and !p.waiting);
}

test "Region.within" {
    const panel = Rect{ .x = 10, .y = 10, .w = 100, .h = 50 };
    try tt.expect(Region.empty.within(panel));
    try tt.expect(!Region.whole.within(panel));
    var r = Region{};
    r.add(.{ .x = 10, .y = 10, .w = 100, .h = 50 });
    try tt.expect(r.within(panel));
    r.add(.{ .x = 0, .y = 0, .w = 5, .h = 5 });
    try tt.expect(!r.within(panel));
}

test "trimIdle drops an unused spare, never the shown or a busy buffer" {
    var fake = Fake{};
    var pool = Pool(Fake).init(&fake, 2);
    defer pool.deinit();
    // A burst: the second paint finds the first buffer still held.
    const a = (try pool.acquire(8, 8)).?;
    pool.present(a, &Region.whole);
    const b = (try pool.acquire(8, 8)).?;
    pool.present(b, &Region.whole); // b is on screen now
    try tt.expectEqual(@as(usize, 0), pool.trimIdle(1000)); // first sight: ages start
    a.released();
    try tt.expectEqual(@as(usize, 0), pool.trimIdle(1000 + TRIM_AFTER_MS - 1));
    // b busy and current, a released and idle long enough: a goes.
    try tt.expectEqual(@as(usize, 1), pool.trimIdle(1000 + TRIM_AFTER_MS));
    try tt.expectEqual(@as(u32, 1), pool.stats.live());
    try tt.expect(b.buffer != null);
    b.released();
    // b is the shown buffer: it stays however long it idles.
    try tt.expectEqual(@as(usize, 0), pool.trimIdle(1000 + 10 * TRIM_AFTER_MS));
    try tt.expectEqual(@as(u32, 1), pool.stats.live());
    try tt.expectEqual(fake.created, fake.destroyed + 1);
}

test "trimIdle: a busy spare is kept; a surface that needs two backs off" {
    var fake = Fake{};
    var pool = Pool(Fake).init(&fake, 2);
    defer pool.deinit();
    const a = (try pool.acquire(8, 8)).?;
    pool.present(a, &Region.whole);
    const b = (try pool.acquire(8, 8)).?;
    pool.present(b, &Region.whole);
    _ = pool.trimIdle(0);
    // a still held by the compositor: never destroyed.
    try tt.expectEqual(@as(usize, 0), pool.trimIdle(TRIM_AFTER_MS * 3));
    a.released();
    try tt.expectEqual(@as(usize, 1), pool.trimIdle(TRIM_AFTER_MS * 3));
    // The next burst needs two again: one is made, and the wait doubles.
    const c = (try pool.acquire(8, 8)).?; // b busy, so a new slot
    try tt.expect(c != b);
    try tt.expectEqual(2 * TRIM_AFTER_MS, pool.trim_after_ms);
    // A re-made slot is wholly stale: painted whole once.
    try tt.expect(c.stale.full);
}

test "trimIdle backoff stops at its maximum" {
    var fake = Fake{};
    var pool = Pool(Fake).init(&fake, 2);
    defer pool.deinit();
    var now: i64 = 1;
    var round: usize = 0;
    while (round < 12) : (round += 1) {
        const a = (try pool.acquire(4, 4)).?;
        pool.present(a, &Region.whole);
        const b = (try pool.acquire(4, 4)).?;
        pool.present(b, &Region.whole);
        a.released();
        _ = pool.trimIdle(now);
        now += pool.trim_after_ms;
        _ = pool.trimIdle(now);
        b.released();
        now += 1;
    }
    try tt.expectEqual(TRIM_AFTER_MAX_MS, pool.trim_after_ms);
}

//! What a desktop repaint has to touch.
//!
//! Every output shows the cards at the same surface coordinates, so the
//! changed area is worked out once (`collect`) and handed to each desktop,
//! which keeps only the part inside its own surface (`clip`). A desktop
//! whose clipped damage is empty is not painted or committed at all.
//!
//! Needs only the shared buffer pool's Rect/Region (../../perihelionbar/
//! src/shm_pool.zig), so the tests run without a display.

const std = @import("std");
const shm_pool = @import("shm_pool");

pub const Rect = shm_pool.Rect;
pub const Region = shm_pool.Region;

/// The changed area since the last paint, and `last` brought up to date.
/// A card counts as changed when its tile re-rendered (`dirty` bit) or it
/// moved or resized; it damages both its old rect (what to clear) and its
/// new one (what to draw). A card past `cur.len` that was drawn before
/// (removed note) damages its old rect only.
pub fn collect(last: []Rect, cur: []const Rect, dirty: u16) Region {
    std.debug.assert(cur.len <= last.len and last.len <= 16);
    var reg = Region.empty;
    for (last, 0..) |*old, i| {
        if (i >= cur.len) {
            reg.add(old.*);
            old.* = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
            continue;
        }
        const now = cur[i];
        const changed = (dirty >> @intCast(i)) & 1 != 0 or !std.meta.eql(old.*, now);
        if (!changed) continue;
        reg.add(old.*);
        reg.add(now);
        old.* = now;
    }
    return reg;
}

/// `reg` cut to a w x h surface: rects outside it drop out, `full` stays
/// full. Empty means this surface has nothing to repaint.
pub fn clip(reg: Region, w: u32, h: u32) Region {
    if (reg.full) return reg;
    var out = Region.empty;
    const sw: i32 = @intCast(w);
    const sh: i32 = @intCast(h);
    for (reg.items()) |r| {
        const x0 = @max(r.x, 0);
        const y0 = @max(r.y, 0);
        const x1 = @min(r.x + r.w, sw);
        const y1 = @min(r.y + r.h, sh);
        if (x1 <= x0 or y1 <= y0) continue;
        out.add(.{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 });
    }
    return out;
}

const tt = std.testing;

fn rc(x: i32, y: i32, w: i32, h: i32) Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn has(reg: Region, r: Rect) bool {
    for (reg.items()) |x| if (std.meta.eql(x, r)) return true;
    return false;
}

test "only the changed card is damaged" {
    var last: [3]Rect = @splat(rc(0, 0, 0, 0));
    const cards = [_]Rect{ rc(40, 40, 300, 200), rc(900, 40, 300, 200), rc(40, 600, 300, 200) };
    // First paint: every card is new.
    const first = collect(&last, &cards, 0b111);
    try tt.expect(!first.isEmpty());
    // Nothing changed: nothing to paint.
    try tt.expect(collect(&last, &cards, 0).isEmpty());
    // The clock card (index 1) ticked: its rect only.
    const tick = collect(&last, &cards, 0b010);
    try tt.expectEqual(@as(usize, 1), tick.items().len);
    try tt.expect(has(tick, cards[1]));
}

test "a moved card damages where it was and where it is" {
    var last: [2]Rect = @splat(rc(0, 0, 0, 0));
    var cards = [_]Rect{ rc(40, 40, 100, 100), rc(900, 40, 100, 100) };
    _ = collect(&last, &cards, 0b11);
    cards[0] = rc(500, 400, 100, 100); // dragged, tile not re-rendered
    const moved = collect(&last, &cards, 0);
    try tt.expectEqual(@as(usize, 2), moved.items().len);
    try tt.expect(has(moved, rc(40, 40, 100, 100)));
    try tt.expect(has(moved, rc(500, 400, 100, 100)));
    // A removed card clears its old place once.
    const gone = collect(&last, cards[0..1], 0);
    try tt.expect(has(gone, rc(900, 40, 100, 100)));
    try tt.expect(collect(&last, cards[0..1], 0).isEmpty());
}

test "a monitor the damage doesn't reach isn't painted" {
    // A card at x=3000 shows on a 3840-wide output, not on a 2560-wide one.
    var reg = Region.empty;
    reg.add(rc(3000, 100, 300, 200));
    try tt.expect(clip(reg, 2560, 1440).isEmpty());
    const big = clip(reg, 3840, 2160);
    try tt.expect(has(big, rc(3000, 100, 300, 200)));
    // A card across the edge is cut to the surface.
    var edge = Region.empty;
    edge.add(rc(2500, 100, 300, 200));
    try tt.expect(has(clip(edge, 2560, 1440), rc(2500, 100, 60, 200)));
    // Whole stays whole (configure, first paint).
    try tt.expect(clip(Region.whole, 2560, 1440).full);
}

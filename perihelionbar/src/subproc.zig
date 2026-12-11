//! Running a command from Perihelion Settings without blocking the window:
//! an async GSubprocess whose output comes back on the GTK thread. A
//! command that hangs (PipeWire stuck, a dead D-Bus service) is killed
//! after `timeout_ms`, and the callback then gets ok = false.

const std = @import("std");

extern "c" fn g_subprocess_newv(argv: [*]const ?[*:0]const u8, flags: c_int, err: ?*?*anyopaque) ?*anyopaque;
extern "c" fn g_subprocess_communicate_async(sub: *anyopaque, stdin_buf: ?*anyopaque, cancellable: ?*anyopaque, callback: *const fn (?*anyopaque, *anyopaque, ?*anyopaque) callconv(.c) void, user_data: ?*anyopaque) void;
extern "c" fn g_subprocess_communicate_finish(sub: *anyopaque, result: *anyopaque, stdout_buf: ?*?*anyopaque, stderr_buf: ?*?*anyopaque, err: ?*?*anyopaque) c_int;
extern "c" fn g_subprocess_get_if_exited(sub: *anyopaque) c_int;
extern "c" fn g_subprocess_get_exit_status(sub: *anyopaque) c_int;
extern "c" fn g_subprocess_force_exit(sub: *anyopaque) void;
extern "c" fn g_bytes_get_data(bytes: *anyopaque, size: *usize) ?[*]const u8;
extern "c" fn g_bytes_unref(bytes: *anyopaque) void;
extern "c" fn g_object_unref(obj: *anyopaque) void;
extern "c" fn g_timeout_add(ms: c_uint, func: *const fn (?*anyopaque) callconv(.c) c_int, data: ?*anyopaque) c_uint;
extern "c" fn g_source_remove(id: c_uint) c_int;

/// GSubprocessFlags: stdout through a pipe, stderr thrown away (a failed
/// command's message is not output to parse).
const STDOUT_PIPE: c_int = 1 << 2;
const STDERR_SILENCE: c_int = 1 << 5;

pub const Done = *const fn (ok: bool, out: []const u8) void;

/// One running command. Few run at once; a small fixed pool keeps this
/// free of allocation.
const Job = struct {
    sub: ?*anyopaque = null,
    done: ?Done = null,
    timer: c_uint = 0,
};
var jobs: [8]Job = @splat(.{});

fn onTimeout(data: ?*anyopaque) callconv(.c) c_int {
    const job: *Job = @ptrCast(@alignCast(data.?));
    job.timer = 0;
    if (job.sub) |s| g_subprocess_force_exit(s);
    return 0; // G_SOURCE_REMOVE
}

fn onFinished(source: ?*anyopaque, res: *anyopaque, user_data: ?*anyopaque) callconv(.c) void {
    const job: *Job = @ptrCast(@alignCast(user_data.?));
    const sub = source orelse return;
    if (job.timer != 0) {
        _ = g_source_remove(job.timer);
        job.timer = 0;
    }
    var out_bytes: ?*anyopaque = null;
    const finished = g_subprocess_communicate_finish(sub, res, &out_bytes, null, null) != 0;
    var ok = false;
    if (finished and g_subprocess_get_if_exited(sub) != 0) ok = g_subprocess_get_exit_status(sub) == 0;
    var text: []const u8 = "";
    if (out_bytes) |b| {
        var size: usize = 0;
        if (g_bytes_get_data(b, &size)) |p| text = p[0..size];
    }
    const done = job.done.?;
    job.* = .{};
    done(ok, text);
    if (out_bytes) |b| g_bytes_unref(b);
    g_object_unref(sub);
}

/// Starts `argv` (null-terminated, no shell) and calls `done` on the GTK
/// thread when it has finished or was killed after `timeout_ms`. False
/// when it could not be started (then `done` is never called).
pub fn run(argv: []const ?[*:0]const u8, timeout_ms: c_uint, done: Done) bool {
    std.debug.assert(argv.len > 0 and argv[argv.len - 1] == null);
    const job = for (&jobs) |*j| {
        if (j.sub == null) break j;
    } else return false;
    const sub = g_subprocess_newv(argv.ptr, STDOUT_PIPE | STDERR_SILENCE, null) orelse return false;
    job.* = .{ .sub = sub, .done = done };
    if (timeout_ms > 0) job.timer = g_timeout_add(timeout_ms, &onTimeout, job);
    g_subprocess_communicate_async(sub, null, null, &onFinished, job);
    return true;
}

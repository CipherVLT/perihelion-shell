//! Child-process hygiene shared by the bar and the shell.
//!
//! Every fork in both programs goes through `fork(kind)`, which prepares the
//! child before it execs:
//!
//! - SIGPIPE back to its default. Mango starts with SIGPIPE ignored
//!   (SigIgn 0x1000), the bar and the shell inherit that, and an ignored
//!   disposition survives execve. A child whose reader went away then gets
//!   EPIPE instead of dying: cava, its pipe closed by a bar that restarted,
//!   kept running forever (measured: alive 4 s after its reader exited,
//!   gone at once with the default disposition), and a `cmd | head` inside
//!   a polled script never ended.
//! - An empty signal mask, so nothing blocked here leaks into the child.
//! - For `.owned` children (cava, `pactl subscribe`, polled commands, jobs):
//!   PR_SET_PDEATHSIG(SIGTERM), so the kernel ends them when the bar dies
//!   however it dies (kill -9 included), plus a getppid() check for a parent
//!   that died between fork() and prctl(). The death signal fires when the
//!   forking *thread* exits; every fork here runs on the main thread.
//! - `.detached` children (apps launched from a click) get only the first
//!   two: they are meant to outlive us.
//!
//! `stop(pid)` ends an owned long-lived child and reaps it: SIGTERM, a short
//! wait, then SIGKILL. Everything here is async-signal-safe in the child
//! (sigaction, sigprocmask, prctl, getppid, _exit are plain syscalls).
const std = @import("std");
const posix = std.posix;

pub const Kind = enum { owned, detached };

extern "c" fn fork() c_int;
extern "c" fn getpid() c_int;
extern "c" fn getppid() c_int;
extern "c" fn prctl(option: c_int, arg2: c_ulong, arg3: c_ulong, arg4: c_ulong, arg5: c_ulong) c_int;
extern "c" fn kill(pid: c_int, sig: c_int) c_int;
extern "c" fn waitpid(pid: c_int, status: ?*c_int, options: c_int) c_int;

const PR_SET_PDEATHSIG: c_int = 1;
const SIGTERM: c_int = 15;
const SIGKILL: c_int = 9;
const WNOHANG: c_int = 1;

/// fork() with the child prepared as described above. Returns what fork()
/// returns: <0 on failure, 0 in the child, the child's pid in the parent.
pub fn forkChild(kind: Kind) c_int {
    const parent = getpid();
    const pid = fork();
    if (pid == 0) childPrep(kind, parent);
    return pid;
}

/// The child-side setup; `parent` is the pid that forked (read before fork).
pub fn childPrep(kind: Kind, parent: c_int) void {
    const dfl = posix.Sigaction{
        .handler = .{ .handler = posix.SIG.DFL },
        .mask = posix.sigemptyset(),
        .flags = 0,
    };
    posix.sigaction(.PIPE, &dfl, null);
    const empty = posix.sigemptyset();
    posix.sigprocmask(posix.SIG.SETMASK, &empty, null);
    if (kind == .owned) {
        _ = prctl(PR_SET_PDEATHSIG, SIGTERM, 0, 0, 0);
        // The parent died before prctl took effect: no signal will come.
        if (getppid() != parent) std.c._exit(0);
    }
}

/// Ends an owned child and reaps it. `group` sends the signals to its whole
/// process group (a Job's `sh -c` and whatever it started). A child already
/// reaped elsewhere (the 1 s tick's waitpid(-1)) is simply done, and is not
/// signalled: its pid may have been reused. Waits at
/// most `grace_ms` after SIGTERM before SIGKILL; the final wait after
/// SIGKILL is bounded by the kernel delivering it.
pub fn stop(pid: c_int, group: bool, grace_ms: u32) void {
    if (pid <= 0) return;
    const target = if (group) -pid else pid;
    // 0 means it is still our running child. Anything else: it just exited
    // (reaped now) or was reaped elsewhere (ECHILD), and its pid may already
    // belong to someone else, so it must never be signalled.
    if (waitpid(pid, null, WNOHANG) != 0) return;
    _ = kill(target, SIGTERM);
    var waited: u32 = 0;
    while (waited < grace_ms) : (waited += 5) {
        const w = waitpid(pid, null, WNOHANG);
        if (w == pid or w < 0) return;
        var none = [_]posix.pollfd{};
        _ = posix.poll(&none, 5) catch {};
    }
    _ = kill(target, SIGKILL);
    _ = waitpid(pid, null, 0);
}

// --- tests -----------------------------------------------------------------

const tt = std.testing;

fn sigIgnOf(pid: c_int) !u64 {
    var path_buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/status", .{pid}, 0);
    const fd = try posix.openatZ(posix.AT.FDCWD, path, .{}, 0);
    defer _ = posix.system.close(fd);
    var buf: [4096]u8 = undefined;
    const n = try posix.read(fd, &buf);
    var it = std.mem.splitScalar(u8, buf[0..n], '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, "SigIgn:")) {
            return std.fmt.parseInt(u64, std.mem.trim(u8, line[7..], " \t"), 16);
        }
    }
    return error.NoSigIgn;
}

/// Running or sleeping; a zombie (killed, waiting for whichever subreaper
/// adopted it) counts as gone.
fn alive(pid: c_int) bool {
    var path_buf: [64]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/stat", .{pid}, 0) catch return false;
    const fd = posix.openatZ(posix.AT.FDCWD, path, .{}, 0) catch return false;
    defer _ = posix.system.close(fd);
    var buf: [256]u8 = undefined;
    const n = posix.read(fd, &buf) catch return false;
    const close_paren = std.mem.lastIndexOfScalar(u8, buf[0..n], ')') orelse return false;
    if (close_paren + 2 >= n) return false;
    return buf[close_paren + 2] != 'Z';
}

fn sleepMs(ms: i32) void {
    var none = [_]posix.pollfd{};
    _ = posix.poll(&none, ms) catch {};
}

fn execSleep() noreturn {
    var argv = [_:null]?[*:0]const u8{ "sleep", "30", null };
    _ = std.c.execve("/bin/sleep", &argv, std.c.environ);
    _ = std.c.execve("/usr/bin/sleep", &argv, std.c.environ);
    std.c._exit(127);
}

fn ignorePipe() posix.Sigaction {
    var old: posix.Sigaction = undefined;
    const ign = posix.Sigaction{ .handler = .{ .handler = posix.SIG.IGN }, .mask = posix.sigemptyset(), .flags = 0 };
    posix.sigaction(.PIPE, &ign, &old);
    return old;
}

test "a child execs with SIGPIPE back to default although we ignore it" {
    const old = ignorePipe();
    defer posix.sigaction(.PIPE, &old, null);
    try tt.expect(try sigIgnOf(getpid()) & (1 << 12) != 0);
    inline for (.{ Kind.owned, Kind.detached }) |kind| {
        const pid = forkChild(kind);
        try tt.expect(pid >= 0);
        if (pid == 0) execSleep();
        sleepMs(50);
        try tt.expectEqual(@as(u64, 0), try sigIgnOf(pid) & (1 << 12));
        stop(pid, false, 200);
        try tt.expect(!alive(pid));
    }
}

test "stop() ends and reaps a child that ignores SIGTERM" {
    const pid = forkChild(.owned);
    try tt.expect(pid >= 0);
    if (pid == 0) {
        const ign = posix.Sigaction{ .handler = .{ .handler = posix.SIG.IGN }, .mask = posix.sigemptyset(), .flags = 0 };
        posix.sigaction(.TERM, &ign, null);
        execSleep(); // SIG_IGN survives exec, like SIGPIPE did
    }
    sleepMs(50);
    stop(pid, false, 100);
    // Reaped: no zombie left behind, so the pid is gone from /proc.
    try tt.expect(!alive(pid));
    try tt.expectEqual(@as(c_int, -1), waitpid(pid, null, WNOHANG));
}

test "stop() on a pid already reaped elsewhere is a no-op" {
    const pid = forkChild(.owned);
    if (pid == 0) std.c._exit(0);
    try tt.expectEqual(pid, waitpid(pid, null, 0));
    stop(pid, false, 50);
}

/// Forks a middle process that spawns a `kind` child running sleep, sends
/// its pid back over a pipe and exits: the parent of that child is gone.
fn orphanChild(kind: Kind) !c_int {
    var fds: [2]c_int = undefined;
    try tt.expectEqual(@as(c_int, 0), std.c.pipe(&fds));
    defer _ = posix.system.close(fds[0]);
    const mid = fork();
    if (mid == 0) {
        _ = posix.system.close(fds[0]);
        const pid = forkChild(kind);
        if (pid == 0) execSleep();
        const bytes = std.mem.asBytes(&pid);
        _ = std.c.write(fds[1], bytes.ptr, bytes.len);
        std.c._exit(0);
    }
    _ = posix.system.close(fds[1]);
    var pid: c_int = 0;
    _ = try posix.read(fds[0], std.mem.asBytes(&pid));
    _ = waitpid(mid, null, 0);
    return pid;
}

test "an owned child dies with its parent; a detached one does not" {
    const owned = try orphanChild(.owned);
    var i: usize = 0;
    while (alive(owned) and i < 100) : (i += 1) sleepMs(10);
    try tt.expect(!alive(owned));

    const detached = try orphanChild(.detached);
    sleepMs(100);
    try tt.expect(alive(detached));
    _ = kill(detached, SIGKILL);
}

const std = @import("std");
const Build = std.Build;

// perihelionbar-shell — desktop widgets,
// written in Zig on top of the infra the bar (../perihelionbar) already proves:
// the same zig-wayland scanner for layer-shell surfaces, and the bar's
// font.zig (freetype glyph cache) + logging.zig imported as source modules.
const Scanner = @import("wayland").Scanner;

pub fn build(b: *Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const wayland_dep = b.dependency("wayland", .{});

    const scanner = Scanner.create(b, .{});

    const wayland_mod = b.createModule(.{ .root_source_file = scanner.result });

    scanner.addSystemProtocol("stable/xdg-shell/xdg-shell.xml");
    scanner.addCustomProtocol(b.path("protocols/wlr-layer-shell-unstable-v1.xml"));
    // Screenshot capture for the overview's window thumbnails (vendored
    // from swaywm/wlr-protocols; Hyprland implements zwlr_screencopy too).
    scanner.addCustomProtocol(b.path("protocols/wlr-screencopy-unstable-v1.xml"));
    // The lock screen (perihelion-lockscreen, below): ext-session-lock-v1
    // from the system's wayland-protocols (staging, 1.25+).
    scanner.addSystemProtocol("staging/ext-session-lock/ext-session-lock-v1.xml");
    // The lock screen powers the monitors off once nobody has touched it
    // for a while (OLED burn-in): ext-idle-notify-v1 (wayland-protocols
    // 1.27+) for the idle timer, wlr-output-power-management (vendored from
    // swaywm/wlr-protocols) for DPMS.
    scanner.addSystemProtocol("staging/ext-idle-notify/ext-idle-notify-v1.xml");
    scanner.addCustomProtocol(b.path("protocols/wlr-output-power-management-unstable-v1.xml"));

    scanner.generate("wl_compositor", 4);
    scanner.generate("wl_shm", 1);
    scanner.generate("wl_seat", 7);
    scanner.generate("wl_output", 4);
    scanner.generate("zwlr_layer_shell_v1", 4);
    // Bound at v1 at runtime (see registryListener): v1 already has the
    // buffer/copy/ready/failed flow the overview needs, and skipping v3's
    // buffer_done handshake keeps the capture state machine trivial.
    scanner.generate("zwlr_screencopy_manager_v1", 3);
    scanner.generate("ext_session_lock_manager_v1", 1);
    scanner.generate("ext_idle_notifier_v1", 2);
    scanner.generate("zwlr_output_power_manager_v1", 1);
    // xdg_wm_base is generated too (the scanner pulls it in for surface
    // role wiring) even though the shell itself never creates an xdg window.

    // Shared-with-perihelionbar source modules: the shell only needs the font
    // cache and logging; it never touches the bar's tray/icons/Hyprland glue.
    const font_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/font.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    font_mod.linkSystemLibrary("freetype2", .{});

    const logging_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/logging.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // Weather service, shared with the bar's top-bar indicator (lives with
    // the bar's sources like font.zig): Open-Meteo, location, refresh
    // schedule, and the answer cache both processes read and write.
    const weather_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/weather.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // CPU/GPU temperature service, shared with the bar (same convention).
    const temps_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/temps.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // System-info service for the Fastfetch card (same convention).
    const fastfetch_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/fastfetch.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // Top-processes service for the Processes card (same convention).
    const procs_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/procs.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // Reminders file parsing for the Calendar card (same convention).
    const reminders_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/reminders.zig"),
        .target = target,
        .optimize = optimize,
    });

    // User/uptime service for the User card (same convention).
    const userinfo_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/userinfo.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    // Network-rate service for the Network card (same convention).
    const netrate_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/netrate.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const widgets_mod = b.createModule(.{
        .root_source_file = b.path("src/widgets.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    widgets_mod.addImport("font", font_mod);
    widgets_mod.addImport("weather", weather_mod);
    widgets_mod.addImport("temps", temps_mod);
    widgets_mod.addImport("fastfetch", fastfetch_mod);
    widgets_mod.addImport("procs", procs_mod);
    widgets_mod.addImport("reminders", reminders_mod);
    widgets_mod.addImport("netrate", netrate_mod);
    widgets_mod.addImport("userinfo", userinfo_mod);
    widgets_mod.addImport("logging", logging_mod);
    // Child-process hygiene (SIGPIPE reset, PDEATHSIG), shared with the bar.
    widgets_mod.addImport("spawn", b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/spawn.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }));

    // Album-art decode for the media card: same gdk-pixbuf shim the bar
    // compiles for tray icons, referenced out of ../perihelionbar/src like the
    // font module above (the installer stages both trees side by side).
    const art_mod = b.createModule(.{
        .root_source_file = b.path("src/art.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    // gdk-pixbuf's Zig declarations live with the bar's sources.
    const pixbuf_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/gdkpixbuf.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    art_mod.addImport("gdkpixbuf", pixbuf_mod);
    widgets_mod.addImport("art", art_mod);

    // Desktop icons: icon NAME -> file resolution + pixbuf decode, straight
    // from the bar (it walks user flatpak exports, user icon dirs, hicolor,
    // and the Steam library caches, and its decodeIcon returns 0xAARRGGBB
    // tiles). Grabs the same ../perihelionbar/src include path for the shim header;
    // the shim's symbols themselves come from the executable's compiled copy.
    const icontheme_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/icontheme.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    icontheme_mod.addImport("gdkpixbuf", pixbuf_mod);
    widgets_mod.addImport("icontheme", icontheme_mod);

    // Overview mode (Alt+W): the second layer surface on the overlay layer,
    // screencopy thumbnails, hyprctl window/workspace queries. Own module so
    // main.zig stays the host/wiring file.
    // Reused wl_shm buffers per surface, shared with the bar.
    const shm_pool_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/shm_pool.zig"),
        .target = target,
        .optimize = optimize,
    });

    // What a desktop repaint touches (src/desk_damage.zig): the changed
    // cards, cut to each output. Pure, so its tests need no display.
    const desk_damage_mod = b.createModule(.{
        .root_source_file = b.path("src/desk_damage.zig"),
        .target = target,
        .optimize = optimize,
    });
    desk_damage_mod.addImport("shm_pool", shm_pool_mod);

    const overview_mod = b.createModule(.{
        .root_source_file = b.path("src/overview.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    overview_mod.addImport("wayland", wayland_mod);
    overview_mod.addImport("font", font_mod);
    overview_mod.addImport("logging", logging_mod);
    overview_mod.addImport("widgets", widgets_mod);

    // The shared volume maths, from the bar's sources like weather.zig: Glance's
    // Media tab and the bar's Control Center read pactl the same way.
    const volume_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/volume.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The dock's pin/window logic and icon index, from the bar's sources like
    // volume.zig: Glance's Apps tab matches pins to windows exactly as the
    // dock does.
    const apps_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/apps.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    exe_mod.addImport("wayland", wayland_mod);
    exe_mod.addImport("gdkpixbuf", pixbuf_mod); // glass.zig: the blurred wallpaper behind the cards
    exe_mod.addImport("font", font_mod);
    exe_mod.addImport("logging", logging_mod);
    // Version and commit for --version (shared module, this package's build).
    const cli_version_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/cli_version.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    cli_version_mod.addImport("build_info", buildInfoModule(b));
    exe_mod.addImport("cli_version", cli_version_mod);
    // Restart after Mango closes the desktop surface (output gone, e.g. on
    // resume); shared with the bar.
    exe_mod.addImport("respawn", b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/respawn.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }));
    exe_mod.addImport("widgets", widgets_mod);
    exe_mod.addImport("weather", weather_mod); // shell.json weather_* keys (main.zig)
    exe_mod.addImport("temps", temps_mod); // shell.json system_* keys (main.zig)
    exe_mod.addImport("fastfetch", fastfetch_mod); // shell.json fastfetch_* keys (main.zig)
    exe_mod.addImport("procs", procs_mod); // shell.json processes_* keys (main.zig)
    exe_mod.addImport("netrate", netrate_mod); // shell.json network_* keys (main.zig)
    exe_mod.addImport("overview", overview_mod);
    exe_mod.addImport("shm_pool", shm_pool_mod);
    exe_mod.addImport("desk_damage", desk_damage_mod);
    overview_mod.addImport("shm_pool", shm_pool_mod);
    exe_mod.addImport("art", art_mod); // Glance's large cover (glance_media_view.zig)
    exe_mod.addImport("volume", volume_mod); // Glance's Media tab (glance_media.zig)
    exe_mod.addImport("apps", apps_mod); // Glance's Apps tab (glance_apps.zig)
    // Glance's Apps tab draws the dock's icons: the theme lookup and the
    // .desktop scan that fills the icon index, both from the bar's sources.
    exe_mod.addImport("icontheme", icontheme_mod);
    const desktop_entries_mod = b.createModule(.{
        .root_source_file = b.path("../perihelionbar/src/desktop_entries.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    exe_mod.addImport("desktop_entries", desktop_entries_mod);
    // No EGL/GL stack: everything renders CPU-side into wl_shm ARGB buffers,
    // exactly like the bar.
    exe_mod.linkSystemLibrary("wayland-client", .{});
    exe_mod.linkSystemLibrary("freetype2", .{});
    exe_mod.linkSystemLibrary("gdk-pixbuf-2.0", .{}); // media cover-art decode (src/art.zig)
    // Sticky-note typing decodes the compositor's keymap through xkb; the
    // bar links the same library for its input handling.
    exe_mod.linkSystemLibrary("xkbcommon", .{});
    // gdk-pixbuf is called through ../perihelionbar/src/gdkpixbuf.zig (pure Zig
    // extern declarations); no C file is compiled.

    const exe = b.addExecutable(.{
        .name = "perihelion-shell",
        .root_module = exe_mod,
    });
    // Same toolchain pins as the bar (../perihelionbar/build.zig): Zig 0.16's
    // Debug defaults fall over on this project, and ReleaseFast's LLVM/LLD
    // defaults are what we want in every optimize mode anyway.
    exe.use_llvm = true;
    exe.use_lld = true;

    _ = wayland_dep;

    b.installArtifact(exe);

    // perihelion-lockscreen: the session lock (ext-session-lock-v1), its
    // own small program so nothing in the always-running shell can take
    // the lock down with it. cairo + pango draw it, gdk-pixbuf decodes the
    // wallpaper and avatar, PAM checks the password; all four are linked
    // into this binary only.
    const lock_mod = b.createModule(.{
        .root_source_file = b.path("src/lock/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    lock_mod.addImport("wayland", wayland_mod);
    lock_mod.addImport("logging", logging_mod);
    lock_mod.addImport("cli_version", cli_version_mod);
    lock_mod.linkSystemLibrary("wayland-client", .{});
    lock_mod.linkSystemLibrary("cairo", .{});
    lock_mod.linkSystemLibrary("pangocairo", .{});
    lock_mod.linkSystemLibrary("gdk-pixbuf-2.0", .{});
    lock_mod.linkSystemLibrary("xkbcommon", .{});
    lock_mod.linkSystemLibrary("pam", .{});
    const lock_exe = b.addExecutable(.{
        .name = "perihelion-lockscreen",
        .root_module = lock_mod,
    });
    lock_exe.use_llvm = true;
    lock_exe.use_lld = true;
    b.installArtifact(lock_exe);
    const lock_step = b.step("lock", "Build only perihelion-lockscreen");
    lock_step.dependOn(&b.addInstallArtifact(lock_exe, .{}).step);

    // `zig build lock-preview`: draws the lock screen's states to PNG
    // without locking (src/lock/preview.zig). Not installed.
    const preview_mod = b.createModule(.{
        .root_source_file = b.path("src/lock/preview.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    preview_mod.linkSystemLibrary("cairo", .{});
    preview_mod.linkSystemLibrary("pangocairo", .{});
    preview_mod.linkSystemLibrary("gdk-pixbuf-2.0", .{});
    const preview_exe = b.addExecutable(.{ .name = "lock-preview", .root_module = preview_mod, .use_llvm = true, .use_lld = true });
    const preview_step = b.step("lock-preview", "Build lock-preview (lock screen pictures, not installed)");
    preview_step.dependOn(&b.addInstallArtifact(preview_exe, .{}).step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    const run_step = b.step("run", "Run perihelionbar-shell");
    run_step.dependOn(&run_cmd.step);

    // `zig build test-widgets`: src/widgets.zig's unit tests — note editing
    // and wrapping, the Notes card's pages on disk (under /tmp), header
    // hit-testing, checklist markers. No display needed. gdk-pixbuf is
    // linked for the art/icon declarations the module pulls in.
    widgets_mod.linkSystemLibrary("gdk-pixbuf-2.0", .{});
    const widgets_tests = b.addTest(.{ .root_module = widgets_mod, .use_llvm = true, .use_lld = true });
    const widgets_test_step = b.step("test-widgets", "Run src/widgets.zig unit tests");
    const widgets_test_run = b.addRunArtifact(widgets_tests);
    widgets_test_step.dependOn(&widgets_test_run.step);

    // `zig build test-glance`: src/glance.zig's unit tests — Glance's
    // command parsing, panel layout, hit-testing and open/close state
    // machine. Pure std, no display or libraries needed.
    const glance_mod = b.createModule(.{
        .root_source_file = b.path("src/glance.zig"),
        .target = target,
        .optimize = optimize,
    });
    const glance_tests = b.addTest(.{ .root_module = glance_mod, .use_llvm = true, .use_lld = true });
    const glance_test_step = b.step("test-glance", "Run src/glance.zig unit tests");
    const glance_test_run = b.addRunArtifact(glance_tests);
    glance_test_step.dependOn(&glance_test_run.step);

    // `zig build test-glance-media`: src/glance_media.zig's unit tests — the
    // Media tab's probe parsing, layout, hit-testing, drags and action argv.
    const glance_media_mod = b.createModule(.{
        .root_source_file = b.path("src/glance_media.zig"),
        .target = target,
        .optimize = optimize,
    });
    glance_media_mod.addImport("volume", volume_mod);
    const glance_media_tests = b.addTest(.{ .root_module = glance_media_mod, .use_llvm = true, .use_lld = true });
    const glance_media_test_step = b.step("test-glance-media", "Run src/glance_media.zig unit tests");
    const glance_media_test_run = b.addRunArtifact(glance_media_tests);
    glance_media_test_step.dependOn(&glance_media_test_run.step);

    // `zig build test-glance-weather`: src/glance_weather.zig's unit tests —
    // the Weather tab's layout, hit-testing, empty states and text (units,
    // 12/24-hour labels, compass, range bars). The answer parsing is tested
    // with the service itself (test-weather in ../perihelionbar).
    const glance_weather_mod = b.createModule(.{
        .root_source_file = b.path("src/glance_weather.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true, // weather.zig binds time/getenv from libc
    });
    glance_weather_mod.addImport("weather", weather_mod);
    const glance_weather_tests = b.addTest(.{ .root_module = glance_weather_mod, .use_llvm = true, .use_lld = true });
    const glance_weather_test_step = b.step("test-glance-weather", "Run src/glance_weather.zig unit tests");
    const glance_weather_test_run = b.addRunArtifact(glance_weather_tests);
    glance_weather_test_step.dependOn(&glance_weather_test_run.step);

    // `zig build test-glance-apps`: src/glance_apps.zig's unit tests — the
    // Apps tab's pin list, Mango client parsing, the pinned/running merge
    // (the dock's matcher), argv splitting, layout and hit-testing.
    const glance_apps_mod = b.createModule(.{
        .root_source_file = b.path("src/glance_apps.zig"),
        .target = target,
        .optimize = optimize,
    });
    glance_apps_mod.addImport("apps", apps_mod);
    const glance_apps_tests = b.addTest(.{ .root_module = glance_apps_mod, .use_llvm = true, .use_lld = true });
    const glance_apps_test_step = b.step("test-glance-apps", "Run src/glance_apps.zig unit tests");
    const glance_apps_test_run = b.addRunArtifact(glance_apps_tests);
    glance_apps_test_step.dependOn(&glance_apps_test_run.step);

    // `zig build test-lock`: src/lock/logic.zig's unit tests — the lock
    // screen's session states, password buffer wiping, wrong-password and
    // caps-lock hints, auth result handling (against a fake worker, never
    // PAM), clock/date text, layout, settings parsing and -f readiness.
    // Pure std, no display or libraries needed.
    const lock_logic_mod = b.createModule(.{
        .root_source_file = b.path("src/lock/logic.zig"),
        .target = target,
        .optimize = optimize,
    });
    const lock_tests = b.addTest(.{ .root_module = lock_logic_mod, .use_llvm = true, .use_lld = true });
    const lock_test_step = b.step("test-lock", "Run src/lock/logic.zig unit tests");
    const lock_test_run = b.addRunArtifact(lock_tests);
    lock_test_step.dependOn(&lock_test_run.step);

    // `zig build test`: every unit test in this package, so both packages
    // answer the same command.
    const desk_damage_tests = b.addTest(.{ .root_module = desk_damage_mod, .use_llvm = true, .use_lld = true });
    const desk_damage_test_step = b.step("test-desk-damage", "Run src/desk_damage.zig unit tests");
    const desk_damage_test_run = b.addRunArtifact(desk_damage_tests);
    desk_damage_test_step.dependOn(&desk_damage_test_run.step);

    const test_step = b.step("test", "Run all perihelionbar-shell unit tests");
    test_step.dependOn(&desk_damage_test_run.step);
    test_step.dependOn(&lock_test_run.step);
    test_step.dependOn(&widgets_test_run.step);
    test_step.dependOn(&glance_test_run.step);
    test_step.dependOn(&glance_media_test_run.step);
    test_step.dependOn(&glance_weather_test_run.step);
    test_step.dependOn(&glance_apps_test_run.step);
}

/// The version every program reports (`--version`, Settings > Updates).
/// Release builds pass -Dversion=<tag without v> and -Dcommit=<sha>; local
/// builds say this and ask git for the commit. Keep in step with the other
/// package's build.zig.
const DEFAULT_VERSION = "0.1.0-dev";

fn buildInfoModule(b: *Build) *Build.Module {
    const version = b.option([]const u8, "version", "Version compiled into the programs") orelse DEFAULT_VERSION;
    const commit = b.option([]const u8, "commit", "Commit compiled into the programs (default: git)") orelse blk: {
        var code: u8 = 0;
        const out = b.runAllowFail(&.{ "git", "rev-parse", "--short=7", "HEAD" }, &code, .ignore) catch break :blk "unknown";
        const t = std.mem.trim(u8, out, " \t\r\n");
        break :blk if (t.len > 0) t else "unknown";
    };
    const opts = b.addOptions();
    opts.addOption([]const u8, "version", version);
    opts.addOption([]const u8, "commit", commit);
    return opts.createModule();
}

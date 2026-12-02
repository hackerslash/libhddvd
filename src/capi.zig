//! The C API (include/hddvd.h). A session's calls come from one thread at a time; disc files
//! (hddvd_file_*) may be read from any thread.

const std = @import("std");
const sys = @import("sys.zig");
const vfs = @import("vfs.zig");
const session = @import("session.zig");
const Session = session.Session;

const gpa = std.heap.c_allocator;

pub const Options = extern struct {
    /// A disc image or folder; or null and `read` (a disc image of `size` bytes).
    path: ?[*:0]const u8 = null,
    read: ?sys.ReadFn = null,
    read_ctx: ?*anyopaque = null,
    size: u64 = 0,
    log: ?sys.LogFn = null,
    log_ctx: ?*anyopaque = null,
    menu_language: ?[*:0]const u8 = null,
    keydb: ?[*:0]const u8 = null,
    trust_content: c_int = 0,
    /// Nonzero: no disc menus (no applications run); title 1 plays at once.
    no_menus: c_int = 0,
};

pub const OutKind = enum(c_int) { play = 1, blank = 2, pause = 3, stop = 4, audio_stream = 5, subtitle_stream = 6, mix = 7 };

/// A changeLayout; scale_d 0: the default place.
pub const Layout = extern struct { x: c_int, y: c_int, scale_n: c_int, scale_d: c_int, crop: [4]c_int };

pub const Out = extern struct {
    kind: c_int,
    /// play: HVDVD_TS/<evob>.
    evob: [64]u8,
    start: u64,
    end: u64,
    pts: u64,
    time: u64,
    /// pause: 0/1; audio/subtitle stream; play/blank: title index, -1 for the First Play title; mix: bit 0 the
    /// clip has a sub video, bit 1 a sub audio.
    value: c_int,
    /// mix: the main and sub video layouts, the sub video's opacity (0–255, 0 hidden) and the audio gains.
    main: Layout,
    sub: Layout,
    sub_alpha: c_int,
    main_gain: f32,
    sub_gain: f32,
};

fn layoutOf(l: session.Layout) Layout {
    return .{
        .x = l.x,
        .y = l.y,
        .scale_n = if (l.scale) |sc| sc[0] else 0,
        .scale_d = if (l.scale) |sc| sc[1] else 0,
        .crop = .{ @intCast(l.crop[0]), @intCast(l.crop[1]), @intCast(l.crop[2]), @intCast(l.crop[3]) },
    };
}

pub const Info = extern struct {
    /// Index into the playlist's titles, -1 for the First Play title.
    title: c_int,
    titles: c_int,
    /// Title time and duration, in frames.
    time: u64,
    duration: u64,
    fps: c_int,
    chapter: c_int,
    chapters: c_int,
    width: c_int,
    height: c_int,
    stopped: c_int,
};

const Handle = struct {
    s: *Session,
    ctx: sys.Ctx,
    lang: ?[:0]u8,
    keydb: ?[:0]u8,
    out: std.ArrayList(session.Out) = .empty,
    next: usize = 0,
};

fn ctxOf(o: *const Options) sys.Ctx {
    return .{
        .log_fn = o.log,
        .log_ctx = o.log_ctx,
        .menu_language = if (o.menu_language) |l| std.mem.span(l) else "",
        .keydb = if (o.keydb) |k| std.mem.span(k) else null,
        .trust_content = o.trust_content != 0,
    };
}

fn readerOf(o: *const Options) ?sys.Reader {
    const r = o.read orelse return null;
    return .{ .ctx = o.read_ctx, .read = r, .size = o.size };
}

/// 1: Advanced Content, 2: Standard Content only, 0: not an HD DVD.
export fn hddvd_probe(o: *const Options) c_int {
    const ctx = ctxOf(o);
    const fs = (if (readerOf(o)) |r| vfs.Fs.openReader(gpa, &ctx, r) else vfs.Fs.open(gpa, &ctx, std.mem.span(o.path orelse return 0))) catch return 0;
    defer fs.close();
    if (fs.exists("ADV_OBJ/DISCID.DAT")) return 1;
    if (fs.exists("HVDVD_TS/HV000I01.IFO")) return 2;
    return 0;
}

export fn hddvd_open(o: *const Options) ?*Handle {
    const h = gpa.create(Handle) catch return null;
    h.* = .{ .s = undefined, .ctx = undefined, .lang = null, .keydb = null };
    h.lang = if (o.menu_language) |l| gpa.dupeSentinel(u8, std.mem.span(l), 0) catch null else null;
    h.keydb = if (o.keydb) |k| gpa.dupeSentinel(u8, std.mem.span(k), 0) catch null else null;
    h.ctx = ctxOf(o);
    h.ctx.menu_language = h.lang orelse "";
    h.ctx.keydb = if (h.keydb) |k| k else null;
    h.s = Session.open(h.ctx, if (o.path) |p| std.mem.span(p) else null, readerOf(o), o.no_menus == 0) catch |err| {
        sys.log(&h.ctx, sys.MSG_ERR, @src(), "cannot open the disc (%s)", .{@errorName(err).ptr});
        if (h.lang) |l| gpa.free(l);
        if (h.keydb) |k| gpa.free(k);
        gpa.destroy(h);
        return null;
    };
    return h;
}

export fn hddvd_close(h: *Handle) void {
    h.out.deinit(gpa);
    h.s.close();
    if (h.lang) |l| gpa.free(l);
    if (h.keydb) |k| gpa.free(k);
    gpa.destroy(h);
}

/// Runs the engine; 1 if the graphics plane changed.
export fn hddvd_step(h: *Handle) c_int {
    return @intFromBool(h.s.step());
}

/// Microseconds until the next `hddvd_step` is due.
export fn hddvd_next_due(h: *Handle) i64 {
    return @max(0, h.s.nextDue() - sys.nowUs());
}

/// Copies the graphics plane (width x height, premultiplied BGRA) into `bgra` (stride in bytes). Returns 0 if
/// nothing is visible, else bit 0 (anything visible) and bit 1 (the applications drew something: a menu).
export fn hddvd_render(h: *Handle, bgra: [*]u8, stride: usize) c_int {
    const r = h.s.render() orelse return 0;
    const f = r.frame;
    const w = f.canvas.w;
    var any = false;
    for (0..f.canvas.h) |y| {
        const row = f.canvas.row(y);
        const out = bgra[y * stride ..][0 .. w * 4];
        for (row, 0..) |p, x| {
            out[x * 4] = p[2];
            out[x * 4 + 1] = p[1];
            out[x * 4 + 2] = p[0];
            out[x * 4 + 3] = p[3];
            any = any or p[3] != 0;
        }
    }
    return @as(c_int, @intFromBool(any)) | @as(c_int, @intFromBool(r.graphics)) << 1;
}

/// The next instruction for the host's player; 0 when there is none.
export fn hddvd_take(h: *Handle, out: *Out) c_int {
    if (h.next == h.out.items.len) {
        h.out.clearRetainingCapacity();
        h.next = 0;
        h.s.takeOut(&h.out);
        if (h.out.items.len == 0) return 0;
    }
    const o = h.out.items[h.next];
    h.next += 1;
    out.* = std.mem.zeroes(Out);
    switch (o) {
        .play => |p| {
            out.kind = @intFromEnum(OutKind.play);
            const n = @min(p.evob.len, out.evob.len - 1);
            @memcpy(out.evob[0..n], p.evob[0..n]);
            out.start = p.start;
            out.end = p.end;
            out.pts = p.pts;
            out.time = p.time;
            out.value = if (p.title) |t| t else -1;
        },
        .blank => |b| {
            out.kind = @intFromEnum(OutKind.blank);
            out.time = b.time;
            out.value = if (b.title) |t| t else -1;
        },
        .pause => |on| {
            out.kind = @intFromEnum(OutKind.pause);
            out.value = @intFromBool(on);
        },
        .stop => out.kind = @intFromEnum(OutKind.stop),
        .audio_stream => |n| {
            out.kind = @intFromEnum(OutKind.audio_stream);
            out.value = n;
        },
        .subtitle_stream => |n| {
            out.kind = @intFromEnum(OutKind.subtitle_stream);
            out.value = n;
        },
        .mix => |m| {
            out.kind = @intFromEnum(OutKind.mix);
            out.value = @as(c_int, @intFromBool(m.sub_video)) | @as(c_int, @intFromBool(m.sub_audio)) << 1;
            out.main = layoutOf(m.main);
            out.sub = layoutOf(m.sub);
            out.sub_alpha = m.sub_alpha;
            out.main_gain = m.main_gain;
            out.sub_gain = m.sub_gain;
        },
    }
    return 1;
}

export fn hddvd_info(h: *Handle, out: *Info) void {
    const s = h.s;
    const title = if (s.title) |i| &s.pl.titles[i] else if (s.pl.first_play) |*t| t else null;
    out.* = .{
        .title = if (s.title) |i| @intCast(i) else -1,
        .titles = @intCast(s.pl.titles.len),
        .time = s.time,
        .duration = if (title) |t| t.duration else 0,
        .fps = @intCast(s.pl.time_base.fps()),
        .chapter = if (title) |t| @intCast(t.chapterAt(s.time)) else 0,
        .chapters = if (title) |t| @intCast(t.chapters.len) else 0,
        .width = @intCast(s.pl.aperture_w),
        .height = @intCast(s.pl.aperture_h),
        .stopped = @intFromBool(s.stopped),
    };
}

/// The 90 kHz timestamp the host's player shows, of the EVOB it was last told to play.
export fn hddvd_set_pts(h: *Handle, pts: u64) void {
    h.s.setPts(pts);
}

export fn hddvd_play_ended(h: *Handle) void {
    h.s.playEnded();
}

/// The host's volume (1.0 = 100 %) and mute, for the disc's effect sounds.
export fn hddvd_set_volume(h: *Handle, volume: f32, muted: c_int) void {
    h.s.setVolume(volume, muted != 0);
}

export fn hddvd_set_paused(h: *Handle, on: c_int) void {
    h.s.setPaused(on != 0);
}

/// A user seek in the current title, in frames.
export fn hddvd_seek(h: *Handle, frames: u64) void {
    h.s.seek(frames);
}

/// A remote control key (Annex V virtual key code): pressed and released.
export fn hddvd_key(h: *Handle, vk: c_int) void {
    h.s.post(.{ .key_down = @intCast(vk) });
    h.s.post(.{ .key_up = @intCast(vk) });
}

/// The mouse, in aperture pixels: kind 0 move, 1 button down, 2 button up.
export fn hddvd_mouse(h: *Handle, kind: c_int, x: c_int, y: c_int) void {
    const p: @import("adv/engine/engine.zig").Point = .{ .x = x, .y = y };
    h.s.post(switch (kind) {
        1 => .{ .mouse_down = p },
        2 => .{ .mouse_up = p },
        else => .{ .mouse_move = p },
    });
}

// ---- disc files, for the host's player ----------------------------------------------------------------------

const File = struct { f: vfs.File, lock: sys.Mutex = .{} };

/// Opens HVDVD_TS/<evob> (or any disc-relative path) of the session's disc, decrypted as it is read.
export fn hddvd_file_open(h: *Handle, rel: [*:0]const u8) ?*File {
    const f = h.s.fs.openFile(std.mem.span(rel)) catch return null;
    const x = gpa.create(File) catch {
        var c = f;
        c.close();
        return null;
    };
    x.* = .{ .f = f };
    return x;
}

export fn hddvd_file_size(f: *File) u64 {
    return f.f.size;
}

/// Reads at `offset`; returns the count (short only at the end), -1 on error.
export fn hddvd_file_read(f: *File, offset: u64, buf: [*]u8, len: usize) i64 {
    f.lock.lock();
    defer f.lock.unlock();
    return @intCast(f.f.pread(offset, buf[0..len]) catch return -1);
}

export fn hddvd_file_close(f: *File) void {
    f.f.close();
    gpa.destroy(f);
}

/// Title time (frames) where chapter `n` (0-based) of the current title begins, or -1.
export fn hddvd_chapter_begin(h: *Handle, n: c_int) i64 {
    const s = h.s;
    const title = if (s.title) |i| &s.pl.titles[i] else return -1;
    if (n < 0 or n >= title.chapters.len) return -1;
    return @intCast(title.chapters[@intCast(n)].begin);
}

/// Plays title `n` (0-based index into the playlist's titles) from frame `frames`.
export fn hddvd_play_title(h: *Handle, n: c_int, frames: u64) void {
    h.s.playTitle(n, frames);
}

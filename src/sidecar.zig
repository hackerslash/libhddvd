//! Reads the EVOB the host's player is playing, a few seconds ahead of it, for what that player does not do:
//! the selected sub-picture stream's units (decoded to RGBA periods here) and the Advanced packs that carry
//! archives for the File Cache (handed to access.zig). On its own thread: a slow disc never holds up scripts.

const std = @import("std");
const sys = @import("sys.zig");
const vfs = @import("vfs.zig");
const spu = @import("spu.zig");
const raster = @import("adv/raster.zig");
const access_mod = @import("adv/access.zig");

const gpa = std.heap.c_allocator;
const sector = 2048;
/// How far ahead of the picture to read (90 kHz).
const lead = 4 * 90_000;
/// Periods kept, oldest dropped first.
const max_periods = 64;

pub const Period = struct {
    /// 90 kHz stream timestamps; stop 0: until the stream's next unit.
    start: u64,
    stop: u64,
    x: u16,
    y: u16,
    w: u16,
    h: u16,
    forced: bool,
    /// Premultiplied RGBA, w x h.
    px: []raster.Px,
};

pub const Sidecar = struct {
    acc: *access_mod.Access,
    thread: ?std.Thread = null,
    lock: sys.Mutex = .{},

    // Under lock:
    quit: bool = false,
    file: ?vfs.File = null,
    pos: u64 = 0,
    end: u64 = 0,
    /// Bumped by every restart: work read for an older one is dropped.
    serial: u32 = 0,
    /// The picture's timestamp (90 kHz), or null before the host reports one.
    shown: ?u64 = null,
    /// Decoding stream (0x20 + n) to collect, or null.
    stream: ?u5 = null,
    palette: [16]u32 = @splat(0),
    periods: std.ArrayList(Period) = .empty,
    /// Bumped when `periods` changes.
    gen: u32 = 0,

    pub fn start(x: *Sidecar) !void {
        x.thread = try std.Thread.spawn(.{}, run, .{x});
    }

    pub fn deinit(x: *Sidecar) void {
        x.lock.lock();
        x.quit = true;
        x.lock.unlock();
        if (x.thread) |t| t.join();
        if (x.file) |*f| f.close();
        x.clearPeriods();
        x.periods.deinit(gpa);
    }

    fn clearPeriods(x: *Sidecar) void {
        for (x.periods.items) |p| gpa.free(p.px);
        x.periods.clearRetainingCapacity();
        x.gen +%= 1;
    }

    /// Read `file` (taken) from byte `pos` to `end`, with the 16-entry palette its sub-pictures use.
    pub fn restart(x: *Sidecar, file: ?vfs.File, pos: u64, end: u64, palette: [16]u32) void {
        x.lock.lock();
        defer x.lock.unlock();
        if (x.file) |*f| f.close();
        x.file = file;
        x.pos = pos;
        x.end = end;
        x.palette = palette;
        x.serial +%= 1;
        x.shown = null;
        x.clearPeriods();
    }

    pub fn setStream(x: *Sidecar, stream: ?u5) void {
        x.lock.lock();
        defer x.lock.unlock();
        if (x.stream == stream) return;
        x.stream = stream;
        x.clearPeriods();
    }

    pub fn setShown(x: *Sidecar, pts: u64) void {
        x.lock.lock();
        defer x.lock.unlock();
        x.shown = pts;
    }

    /// Draws the period on screen at `pts` under what `canvas` holds (if given); returns its identity (0: none).
    pub fn drawUnder(x: *Sidecar, canvas_opt: ?*raster.Canvas, pts: u64) usize {
        x.lock.lock();
        defer x.lock.unlock();
        var best: ?*const Period = null;
        for (x.periods.items, 0..) |*p, i| {
            if (pts < p.start) continue;
            const stop = if (p.stop != 0) p.stop else if (i + 1 < x.periods.items.len) x.periods.items[i + 1].start else std.math.maxInt(u64);
            if (pts >= stop) continue;
            if (best == null or p.start >= best.?.start) best = p;
        }
        const p = best orelse return 0;
        const canvas = canvas_opt orelse return @intFromPtr(p.px.ptr) ^ p.start;
        for (0..p.h) |row| {
            const y = @as(usize, p.y) + row;
            if (y >= canvas.h) break;
            const line = canvas.row(y);
            for (0..p.w) |col| {
                const cx = @as(usize, p.x) + col;
                if (cx >= canvas.w) break;
                const s = p.px[row * p.w + col];
                if (s[3] == 0) continue;
                const d = &line[cx];
                const k: u32 = 255 - d[3]; // destination over
                for (0..4) |c| d[c] = @intCast(@as(u32, d[c]) + (@as(u32, s[c]) * k + 127) / 255);
            }
        }
        return @intFromPtr(p.px.ptr) ^ p.start;
    }

    // ---- the reader thread ----------------------------------------------------------------------------------

    fn run(x: *Sidecar) void {
        var buf: [64 * sector]u8 = undefined;
        var unit: std.ArrayList(u8) = .empty;
        defer unit.deinit(gpa);
        var unit_pts: u64 = 0;
        var serial: u32 = 0;
        var last_pts: u64 = 0;
        while (true) {
            x.lock.lock();
            if (x.quit) {
                x.lock.unlock();
                return;
            }
            if (x.serial != serial) {
                serial = x.serial;
                unit.clearRetainingCapacity();
                last_pts = 0;
            }
            const behind = if (x.shown) |s| last_pts == 0 or last_pts < s + lead else last_pts == 0;
            const go = x.file != null and x.pos < x.end and behind;
            var n: usize = 0;
            const pos = x.pos;
            if (go) {
                const want: usize = @intCast(@min(buf.len, x.end - pos));
                n = x.file.?.pread(pos, buf[0..want]) catch 0;
                n -= n % sector;
                x.pos = if (n == 0) x.end else pos + n;
            }
            const stream = x.stream;
            const palette = x.palette;
            x.lock.unlock();
            if (n == 0) {
                sys.sleepMs(20);
                continue;
            }
            var off: usize = 0;
            while (off < n) : (off += sector) {
                const pack = buf[off..][0..sector];
                x.acc.sector(pack);
                if (scr(pack)) |t| last_pts = t;
                const pkt = subPicture(pack) orelse continue;
                if (stream == null or pkt.stream != stream.?) continue;
                if (pkt.pts) |p| {
                    unit.clearRetainingCapacity();
                    unit_pts = p;
                } else if (unit.items.len == 0) continue;
                unit.appendSlice(gpa, pkt.data) catch continue;
                const size = spu.unitSize(unit.items) orelse continue;
                if (unit.items.len < size) continue;
                if (size >= 4) x.decode(serial, unit.items[0..size], unit_pts, stream.?, &palette);
                unit.clearRetainingCapacity();
            }
        }
    }

    fn decode(x: *Sidecar, serial: u32, data: []const u8, pts: u64, stream: u5, palette: *const [16]u32) void {
        var evbuf: [spu.max_events]spu.Event = undefined;
        const events = spu.parse(data, &evbuf) catch return;
        var new: std.ArrayList(Period) = .empty;
        defer new.deinit(gpa);
        for (events, 0..) |ev, i| {
            if (!ev.st.on) continue;
            const bm = spu.Bitmap.decode(data, ev.st) catch continue;
            defer bm.unref();
            const lut = spu.ownColors(ev.st, palette);
            const px = gpa.alloc(raster.Px, @as(usize, bm.w) * bm.h) catch continue;
            for (bm.px, px) |v, *o| o.* = premul(lut[v]);
            const at = pts + usTo90k(ev.delay_us);
            const stop = if (i + 1 < events.len) pts + usTo90k(events[i + 1].delay_us) else 0;
            new.append(gpa, .{ .start = at, .stop = stop, .x = bm.x, .y = bm.y, .w = bm.w, .h = bm.h, .forced = ev.st.forced, .px = px }) catch gpa.free(px);
        }
        x.lock.lock();
        defer x.lock.unlock();
        if (x.serial != serial or x.stream != stream) {
            for (new.items) |p| gpa.free(p.px);
            return;
        }
        for (new.items) |p| {
            if (x.periods.items.len == max_periods) gpa.free(x.periods.orderedRemove(0).px);
            x.periods.append(gpa, p) catch gpa.free(p.px);
        }
        x.gen +%= 1;
    }
};

fn usTo90k(us: i64) u64 {
    return @intCast(@divTrunc(@max(us, 0) * 9, 100));
}

/// {Y, Cb, Cr, A} (studio range, BT.709) to premultiplied RGBA.
fn premul(c: [4]u8) raster.Px {
    if (c[3] == 0) return .{ 0, 0, 0, 0 };
    const y: i32 = (@as(i32, c[0]) - 16) * 1192;
    const u: i32 = @as(i32, c[1]) - 128;
    const v: i32 = @as(i32, c[2]) - 128;
    const rgb = [3]i32{ (y + 1836 * v + 512) >> 10, (y - 218 * u - 546 * v + 512) >> 10, (y + 2163 * u + 512) >> 10 };
    var out: raster.Px = undefined;
    for (rgb, 0..) |ch, i| out[i] = @intCast((@as(u32, @intCast(std.math.clamp(ch, 0, 255))) * c[3] + 127) / 255);
    out[3] = c[3];
    return out;
}

const SpPacket = struct { stream: u5, pts: ?u64, data: []const u8 };

/// The sub-picture payload of a pack (private stream 1, sub_stream_id 0x20–0x3F), if it carries one.
fn subPicture(s: *const [sector]u8) ?SpPacket {
    if (!std.mem.eql(u8, s[0..4], &.{ 0, 0, 1, 0xba })) return null;
    var q: usize = 14 + @as(usize, s[13] & 7);
    while (q + 9 <= sector and std.mem.eql(u8, s[q..][0..3], &.{ 0, 0, 1 })) {
        const len = std.mem.readInt(u16, s[q + 4 ..][0..2], .big);
        const next = q + 6 + len;
        if (s[q + 3] == 0xbd) {
            const sub = q + 9 + @as(usize, s[q + 8]);
            if (sub >= sector or sub >= next) return null;
            const id = s[sub];
            if (id & 0xe0 != 0x20) return null;
            const pts: ?u64 = if (s[q + 7] & 0x80 != 0) pesPts(s[q + 9 ..][0..5]) else null;
            return .{ .stream = @intCast(id & 0x1f), .pts = pts, .data = s[sub + 1 .. @min(next, sector)] };
        }
        q = next;
    }
    return null;
}

fn pesPts(b: *const [5]u8) u64 {
    return (@as(u64, b[0] >> 1 & 7) << 30) | (@as(u64, b[1]) << 22) | (@as(u64, b[2] >> 1) << 15) | (@as(u64, b[3]) << 7) | (b[4] >> 1);
}

/// The pack's system clock reference base (90 kHz).
fn scr(s: *const [sector]u8) ?u64 {
    if (!std.mem.eql(u8, s[0..4], &.{ 0, 0, 1, 0xba })) return null;
    const b = s[4..9];
    return (@as(u64, b[0] >> 3 & 7) << 30) | (@as(u64, b[0] & 3) << 28) | (@as(u64, b[1]) << 20) |
        (@as(u64, b[2] >> 3) << 15) | (@as(u64, b[2] & 3) << 13) | (@as(u64, b[3]) << 5) | (b[4] >> 3);
}

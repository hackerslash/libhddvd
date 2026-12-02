//! hddvd-render <disc> <outdir> <action>...: plays a disc headless, in real time, with a pretend video player
//! that shows whatever it is told to at the speed of the clock, and saves the graphics plane (over grey) as
//! PPM files. Actions are <seconds>:<what>, what being shot, menu, top, next, up, down, left, right, enter, esc, angle, tracks, ended (the clip played to its end), sub=<track> or seek=<frames>.

const std = @import("std");
const hddvd = @import("hddvd");
const Disc = hddvd.disc.Disc;
const keys = hddvd.session.keys;
const sys = hddvd.sys;

fn logCb(_: ?*anyopaque, level: c_int, msg: [*:0]const u8) callconv(.c) void {
    std.debug.print("[{d}] {s}\n", .{ level, msg });
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) return error.Usage;
    const ctx: sys.Ctx = .{ .log_fn = logCb };
    const s = try Disc.open(&ctx, args[1], null, !std.mem.eql(u8, std.mem.span(std.c.getenv("NOMENUS") orelse ""), "1"));
    defer s.close();
    const t0 = sys.nowUs();
    var play_at: i64 = t0;
    var play_pts: ?u64 = null;
    var outs: std.ArrayList(hddvd.session.Out) = .empty;
    var shot: u32 = 0;
    var next_action: usize = 3;
    while (next_action < args.len) {
        const now = sys.nowUs();
        const a = args[next_action];
        const colon = std.mem.indexOfScalar(u8, a, ':') orelse return error.Usage;
        const at = t0 + @as(i64, @intFromFloat(try std.fmt.parseFloat(f64, a[0..colon]) * 1e6));
        if (now >= at) {
            next_action += 1;
            const what = a[colon + 1 ..];
            const key: ?u8 = if (std.mem.eql(u8, what, "menu")) keys.menu else if (std.mem.eql(u8, what, "top")) keys.top_menu else if (std.mem.eql(u8, what, "next")) keys.skip_next else if (std.mem.eql(u8, what, "up")) keys.up else if (std.mem.eql(u8, what, "down")) keys.down else if (std.mem.eql(u8, what, "left")) keys.left else if (std.mem.eql(u8, what, "right")) keys.right else if (std.mem.eql(u8, what, "enter")) keys.enter else if (std.mem.eql(u8, what, "esc")) keys.esc else if (std.mem.eql(u8, what, "angle")) keys.angle else null;
            if (key) |k| {
                s.post(.{ .key_down = k });
                s.post(.{ .key_up = k });
            } else if (std.mem.startsWith(u8, what, "sub=")) {
                s.post(.{ .user_subtitle = try std.fmt.parseInt(u8, what[4..], 10) });
            } else if (std.mem.startsWith(u8, what, "seek=")) {
                s.seek(try std.fmt.parseInt(u64, what[5..], 10));
            } else if (std.mem.eql(u8, what, "ended")) {
                s.playEnded();
            } else if (std.mem.eql(u8, what, "tracks")) {
                var buf: [64]hddvd.session.Track = undefined;
                for (buf[0..s.trackList(&buf)]) |t| std.debug.print("== track {s} {d}\n", .{ if (t.angle) "angle" else if (t.subtitle) "subtitle" else "audio", t.stream });
            } else if (std.mem.eql(u8, what, "shot")) {
                const f = (s.render() orelse return error.NoFrame).frame;
                const path = try std.fmt.allocPrint(init.arena.allocator(), "{s}/shot{d}.ppm", .{ args[2], shot });
                shot += 1;
                try writePpm(init.io, path, f.canvas.w, f.canvas.h, f.canvas.px);
                const i = s.info();
                std.debug.print("== {s} at title {d} time {d} chapter {d}/{d}\n", .{ path, i.title, i.time, i.chapter, i.chapters });
            }
        }
        if (play_pts) |pts| s.setPts(pts + @as(u64, @intCast(now - play_at)) * 9 / 100);
        _ = s.step();
        s.takeOut(&outs);
        for (outs.items) |o| {
            switch (o) {
                .play => |p| {
                    std.debug.print("== play {s} bytes {d}-{d} pts {d} at frame {d}\n", .{ p.evob, p.start, p.end, p.pts, p.time });
                    play_at = sys.nowUs();
                    play_pts = p.pts;
                },
                .blank => |b| {
                    std.debug.print("== blank at frame {d}\n", .{b.time});
                    play_pts = null;
                },
                .stop => {
                    std.debug.print("== stop\n", .{});
                    play_pts = null;
                },
                else => std.debug.print("== {any}\n", .{o}),
            }
        }
        outs.clearRetainingCapacity();
        try init.io.sleep(.fromMilliseconds(5), .awake);
    }
}

/// Premultiplied RGBA over mid grey.
fn writePpm(io: std.Io, path: []const u8, w: u32, h: u32, px: []const [4]u8) !void {
    const gpa = std.heap.c_allocator;
    const header = try std.fmt.allocPrint(gpa, "P6\n{d} {d}\n255\n", .{ w, h });
    defer gpa.free(header);
    const body = try gpa.alloc(u8, px.len * 3);
    defer gpa.free(body);
    for (px, 0..) |p, i| for (0..3) |c| {
        body[i * 3 + c] = @intCast(@as(u32, p[c]) + (@as(u32, 255 - p[3]) * 64) / 255);
    };
    const f = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer f.close(io);
    try f.writePositionalAll(io, header, 0);
    try f.writePositionalAll(io, body, header.len);
}

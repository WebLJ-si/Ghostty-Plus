//! ghostty+ inline-media: pure logic (path detection and the display-row map).
const std = @import("std");

pub const max_pictures = 8;
pub const max_rows = 512;
pub const none = std.math.maxInt(u8);

/// One drawn row: a terminal viewport row, or one row of a picture gap.
pub const Entry = struct {
    /// Source viewport row. For gap rows, the row the picture hangs under.
    src: u16,
    pic: u8 = none,
    /// Which row of the picture this is.
    slice: u8 = 0,
};

pub const Gap = struct {
    /// Last viewport row of the (soft wrapped) line naming the file.
    anchor: u16,
    rows: u8,
};

/// Fills `out` (one entry per screen row) and returns how many entries of the
/// combined list were pushed off the top.
///
/// `gaps` must be sorted by anchor and may be shrunk. `blank_tail` is the number
/// of empty rows below both the last text and the cursor; `offset` is how many
/// rows of history are above the viewport. Rows are only pushed off the top if
/// scrolling up can bring them back.
pub fn build(out: []Entry, gaps: []Gap, blank_tail: usize, offset: usize, at_bottom: bool) usize {
    var total: usize = 0;
    for (gaps) |g| total += g.rows;

    // Following new output, the text and cursor must stay on screen, so the
    // gaps shrink (oldest first) to what free rows plus history allow.
    if (at_bottom) {
        var excess = total -| (blank_tail + offset);
        for (gaps) |*g| {
            const cut: u8 = @intCast(@min(excess, g.rows));
            g.rows -= cut;
            excess -= cut;
            total -= cut;
        }
    }
    const skip = @min(total -| blank_tail, offset);

    emit(out, gaps, &@splat(false), skip);
    return skip;
}

/// The alternate screen has no scrollback, so whatever leaves the screen is
/// unseen until the picture goes. Gaps are capped at a third of the screen,
/// empty rows below the first picture are given up first, and only then are top
/// rows pushed off, never past the cursor. The bottom rows (status bars, input
/// boxes) stay where they are. Returns as `build` does.
///
/// A picture whose own line would be pushed off is left out rather than hide
/// more rows to show a part of it.
pub fn buildAlt(out: []Entry, gaps: []Gap, blank: []const bool, cursor: ?u16) usize {
    var wanted: [max_pictures]u8 = undefined;
    for (gaps, wanted[0..gaps.len]) |g, *w| w.* = g.rows;

    var first: usize = 0;
    while (first < gaps.len) : (first += 1) {
        for (gaps[first..], wanted[first..gaps.len]) |*g, w| g.rows = w;
        const skip = tryAlt(out, gaps, first, blank, cursor);
        // Drops are all below the first anchor, so its index is its row.
        if (skip <= gaps[first].anchor) return skip;
        gaps[first].rows = 0;
    }
    emit(out, gaps, &@splat(false), 0);
    return 0;
}

/// `buildAlt` for the pictures from `first` on.
fn tryAlt(out: []Entry, gaps: []Gap, first: usize, blank: []const bool, cursor: ?u16) usize {
    const keep: usize = cursor orelse out.len;
    var removable: usize = 0;
    var below_cursor: usize = 0;
    for (blank, 0..) |b, y| {
        if (!b or y <= gaps[first].anchor or y == keep) continue;
        removable += 1;
        if (y > keep) below_cursor += 1;
    }

    var total: usize = 0;
    for (gaps) |g| total += g.rows;
    var excess = total -| @min(out.len / 3, keep + below_cursor);
    for (gaps) |*g| {
        const cut: u8 = @intCast(@min(excess, g.rows));
        g.rows -= cut;
        excess -= cut;
        total -= cut;
    }

    var drop: [max_rows]bool = @splat(false);
    var dropped: usize = 0;
    var y = blank.len;
    while (y > 0 and dropped < total) {
        y -= 1;
        if (!blank[y] or y <= gaps[first].anchor or y == keep) continue;
        drop[y] = true;
        dropped += 1;
    }

    emit(out, gaps, &drop, total - dropped);
    return total - dropped;
}

/// Writes the combined list of rows and gaps into `out`, leaving out the rows
/// marked in `drop` and then the first `skip` entries.
fn emit(out: []Entry, gaps: []const Gap, drop: *const [max_rows]bool, skip: usize) void {
    var v: usize = 0; // index in the combined list
    var n: usize = 0; // entries written
    var gi: usize = 0;
    var src: u16 = 0;
    while (n < out.len) : (src += 1) {
        if (src >= max_rows or !drop[src]) {
            if (v >= skip) {
                out[n] = .{ .src = src };
                n += 1;
            }
            v += 1;
        }
        while (gi < gaps.len and gaps[gi].anchor == src) : (gi += 1) {
            for (0..gaps[gi].rows) |slice| {
                if (v >= skip and n < out.len) {
                    out[n] = .{ .src = src, .pic = @intCast(gi), .slice = @intCast(slice) };
                    n += 1;
                }
                v += 1;
            }
        }
    }
}

const extensions = [_][]const u8{
    "png", "jpg", "jpeg", "gif",  "webp", "heic", "heif", "bmp", "tif", "tiff",
    "mp4", "mov", "m4v",  "webm", "avi",  "mkv",  "pdf",
};

pub fn isMediaPath(path: []const u8) bool {
    const ext = std.fs.path.extension(path);
    if (ext.len < 2) return false;
    for (extensions) |e| if (std.ascii.eqlIgnoreCase(ext[1..], e)) return true;
    return false;
}

/// Finds strings in a line of text that may name a media file. This only
/// filters by shape; whether the file exists is checked by the app.
pub const Candidates = struct {
    line: []const u8,
    i: usize = 0,
    pass: enum { token, quoted, spaced } = .token,

    const delimiters = " \t\"'`()[]<>{}|,;=";

    pub fn next(self: *Candidates) ?[]const u8 {
        while (true) {
            const found = switch (self.pass) {
                .token => self.token(),
                .quoted => self.quoted(),
                .spaced => self.spaced(),
            };
            if (found) |raw| {
                var s = std.mem.trimEnd(u8, raw, ".:!?");
                if (std.mem.startsWith(u8, s, "file://")) s = s["file://".len..];
                if (isMediaPath(s)) return s;
                continue;
            }
            self.i = 0;
            self.pass = switch (self.pass) {
                .token => .quoted,
                .quoted => .spaced,
                .spaced => return null,
            };
        }
    }

    fn token(self: *Candidates) ?[]const u8 {
        const start = std.mem.indexOfNonePos(u8, self.line, self.i, delimiters) orelse return null;
        const end = std.mem.indexOfAnyPos(u8, self.line, start, delimiters) orelse self.line.len;
        self.i = end;
        return self.line[start..end];
    }

    fn quoted(self: *Candidates) ?[]const u8 {
        const open = std.mem.indexOfAnyPos(u8, self.line, self.i, "\"'`") orelse return null;
        const close = std.mem.indexOfScalarPos(u8, self.line, open + 1, self.line[open]) orelse {
            self.i = open + 1;
            return "";
        };
        self.i = close + 1;
        return self.line[open + 1 .. close];
    }

    /// Unquoted paths with spaces: from the first "/" or "~/" to each extension.
    fn spaced(self: *Candidates) ?[]const u8 {
        var start = std.mem.indexOfScalar(u8, self.line, '/') orelse return null;
        if (start > 0 and self.line[start - 1] == '~') start -= 1;
        var i = @max(self.i, start);
        while (std.mem.indexOfScalarPos(u8, self.line, i, '.')) |dot| {
            var end = dot + 1;
            while (end < self.line.len and std.ascii.isAlphanumeric(self.line[end])) end += 1;
            i = end;
            const s = self.line[start..end];
            if (isMediaPath(s) and std.mem.indexOfScalar(u8, s, ' ') != null) {
                self.i = end;
                return s;
            }
        }
        return null;
    }
};

/// Turns a candidate into an absolute path, or null if it can't be.
pub fn resolve(
    buf: []u8,
    path: []const u8,
    pwd: ?[]const u8,
    home: ?[]const u8,
) ?[:0]const u8 {
    const base: []const u8, const rest: []const u8 = if (path[0] == '/')
        .{ "", path }
    else if (std.mem.startsWith(u8, path, "~/"))
        .{ home orelse return null, path[1..] }
    else
        .{ pwd orelse return null, path };
    const sep = if (base.len > 0 and rest[0] != '/') "/" else "";
    return std.fmt.bufPrintSentinel(buf, "{s}{s}{s}", .{ base, sep, rest }, 0) catch null;
}

test "inline media: path candidates" {
    const testing = std.testing;
    const expect = struct {
        fn found(line: []const u8, want: []const u8) !void {
            var it: Candidates = .{ .line = line };
            while (it.next()) |c| if (std.mem.eql(u8, c, want)) return;
            return error.TestExpectedCandidate;
        }
    };
    try expect.found("saved to /tmp/a.png.", "/tmp/a.png");
    try expect.found("Read(out/b.JPG)", "out/b.JPG");
    try expect.found("see `~/c d.pdf` now", "~/c d.pdf");
    try expect.found("open /Users/x/My Shots/a b.mov please", "/Users/x/My Shots/a b.mov");
    try expect.found("file:///tmp/e.gif", "/tmp/e.gif");

    var it: Candidates = .{ .line = "main.ts x.svg notes.txt png .png/ http://a.b/c" };
    try testing.expectEqual(null, it.next());
}

test "inline media: resolve" {
    const testing = std.testing;
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("/a.png", resolve(&buf, "/a.png", null, null).?);
    try testing.expectEqualStrings("/h/a.png", resolve(&buf, "~/a.png", null, "/h").?);
    try testing.expectEqualStrings("/w/o/a.png", resolve(&buf, "o/a.png", "/w", null).?);
    try testing.expectEqual(null, resolve(&buf, "a.png", null, "/h"));
}

test "inline media: row map" {
    const testing = std.testing;
    var out: [6]Entry = undefined;
    const src = struct {
        fn of(entries: []const Entry, want: []const u16) !void {
            for (entries, want) |e, w| try testing.expectEqual(w, e.src);
        }
    };

    // Free rows below the text are used; nothing leaves the top.
    var a = [_]Gap{.{ .anchor = 1, .rows = 2 }};
    try testing.expectEqual(0, build(&out, &a, 3, 0, true));
    try src.of(&out, &.{ 0, 1, 1, 1, 2, 3 });
    try testing.expectEqual(0, out[2].pic);
    try testing.expectEqual(1, out[3].slice);
    try testing.expectEqual(none, out[4].pic);

    // Full screen with history: top rows are pushed off.
    var b = [_]Gap{.{ .anchor = 5, .rows = 2 }};
    try testing.expectEqual(2, build(&out, &b, 0, 10, true));
    try src.of(&out, &.{ 2, 3, 4, 5, 5, 5 });

    // No history and no free rows: the gap shrinks instead of hiding text.
    var c = [_]Gap{.{ .anchor = 2, .rows = 3 }};
    try testing.expectEqual(0, build(&out, &c, 1, 0, true));
    try testing.expectEqual(1, c[0].rows);
    try src.of(&out, &.{ 0, 1, 2, 2, 3, 4 });

    // Top of scrollback: crop the bottom so the first line stays visible.
    var d = [_]Gap{.{ .anchor = 0, .rows = 3 }};
    try testing.expectEqual(0, build(&out, &d, 0, 0, false));
    try src.of(&out, &.{ 0, 0, 0, 0, 1, 2 });

    // A picture leaving the top is partly visible.
    var e = [_]Gap{.{ .anchor = 0, .rows = 3 }};
    try testing.expectEqual(3, build(&out, &e, 0, 10, true));
    try testing.expectEqual(2, out[0].slice);
}

test "inline media: alternate screen map" {
    const testing = std.testing;
    var out: [9]Entry = undefined;
    const src = struct {
        fn of(entries: []const Entry, want: []const u16) !void {
            for (entries, want) |e, w| try testing.expectEqual(w, e.src);
        }
    };
    const full: [9]bool = @splat(false);

    // A line near the top of a full screen gets no picture at all.
    var d = [_]Gap{.{ .anchor = 0, .rows = 3 }};
    try testing.expectEqual(0, buildAlt(&out, &d, &full, 8));
    try testing.expectEqual(0, d[0].rows);
    try src.of(&out, &.{ 0, 1, 2, 3, 4, 5, 6, 7, 8 });

    // Full screen: top rows go, capped at a third, the bottom row stays last.
    var a = [_]Gap{.{ .anchor = 6, .rows = 5 }};
    try testing.expectEqual(3, buildAlt(&out, &a, &full, 8));
    try testing.expectEqual(3, a[0].rows);
    try src.of(&out, &.{ 3, 4, 5, 6, 6, 6, 6, 7, 8 });

    // Empty rows above a status bar are used first, so nothing leaves the top.
    var blank: [9]bool = @splat(false);
    for (3..8) |y| blank[y] = true;
    var b = [_]Gap{.{ .anchor = 1, .rows = 3 }};
    try testing.expectEqual(0, buildAlt(&out, &b, &blank, 2));
    try src.of(&out, &.{ 0, 1, 1, 1, 1, 2, 3, 4, 8 });

    // The cursor row is never pushed off.
    var c = [_]Gap{.{ .anchor = 2, .rows = 3 }};
    try testing.expectEqual(1, buildAlt(&out, &c, &full, 1));
    try testing.expectEqual(1, out[0].src);
}

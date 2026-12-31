//! ghostty+ inline-media: pictures drawn between terminal lines. This changes
//! only what is drawn; the terminal grid, PTY size and scrollback are untouched.
//! See docs/ghostty-plus/inline-media.md.
const std = @import("std");
const Allocator = std.mem.Allocator;
const global = @import("../../global.zig");
const terminal = @import("../../terminal/main.zig");
const imagepkg = @import("../image.zig");
const configpkg = @import("../../config.zig");

pub const layout = @import("layout.zig");
pub const cache = @import("cache.zig");

const max_rows = layout.max_rows;
const max_picture_rows = 12;

pub const Picture = struct {
    path: [:0]const u8 = "",
    id: u32 = 0,
    image_width: u32 = 0,
    image_height: u32 = 0,
    /// Drawn size in surface pixels.
    width: u32 = 0,
    height: u32 = 0,
};

/// The current display map, shared by the renderer (writer) and the surface's
/// input handling (readers). Empty means everything is drawn as usual.
pub const View = struct {
    mutex: std.Io.Mutex = .init,
    len: usize = 0,
    skip: usize = 0,
    rows: [max_rows]layout.Entry = undefined,
    pictures: [layout.max_pictures]Picture = @splat(.{}),
    paths: [layout.max_pictures][std.fs.max_path_bytes]u8 = undefined,

    fn lock(self: *View) void {
        self.mutex.lockUncancelable(global.io());
    }

    fn unlock(self: *View) void {
        self.mutex.unlock(global.io());
    }

    /// The terminal row shown at drawn row `y`.
    pub fn sourceRow(self: *View, y: anytype) @TypeOf(y) {
        self.lock();
        defer self.unlock();
        if (y >= self.len) return y;
        return @intCast(self.rows[@intCast(y)].src);
    }

    /// Where terminal row `src` is drawn, or null if it is pushed off screen.
    pub fn displayRow(self: *View, src: anytype) ?@TypeOf(src) {
        self.lock();
        defer self.unlock();
        return self.displayRowLocked(src);
    }

    fn displayRowLocked(self: *View, src: anytype) ?@TypeOf(src) {
        if (self.len == 0) return src;
        for (self.rows[0..self.len], 0..) |e, i| {
            if (e.pic == layout.none and e.src == src) return @intCast(i);
        }
        return null;
    }

    /// Moves a surface pixel position onto the terminal row drawn there.
    pub fn remapPixelY(self: *View, y: f64, padding_top: u32, cell_height: u32) f64 {
        const rel = y - @as(f64, @floatFromInt(padding_top));
        if (rel < 0) return y;
        const ch: f64 = @floatFromInt(cell_height);
        const row: usize = @intFromFloat(@min(rel / ch, max_rows));
        const src = self.sourceRow(row);
        return y + (@as(f64, @floatFromInt(src)) - @as(f64, @floatFromInt(row))) * ch;
    }

    /// The path of the picture at a surface pixel position, copied into `buf`.
    pub fn pictureAt(
        self: *View,
        buf: *[std.fs.max_path_bytes + 1]u8,
        x: f64,
        y: f64,
        padding_left: u32,
        padding_top: u32,
        cell_height: u32,
    ) ?[:0]const u8 {
        const rx = x - @as(f64, @floatFromInt(padding_left));
        const ry = y - @as(f64, @floatFromInt(padding_top));
        if (rx < 0 or ry < 0) return null;
        const ch: f64 = @floatFromInt(cell_height);

        self.lock();
        defer self.unlock();
        const row: usize = @intFromFloat(@min(ry / ch, max_rows));
        if (row >= self.len) return null;
        const e = self.rows[row];
        if (e.pic == layout.none) return null;
        const p = self.pictures[e.pic];
        const inside = @as(f64, @floatFromInt(e.slice)) * ch + @mod(ry, ch);
        if (rx >= @as(f64, @floatFromInt(p.width)) or inside >= @as(f64, @floatFromInt(p.height))) return null;
        @memcpy(buf[0..p.path.len], p.path);
        buf[p.path.len] = 0;
        return buf[0..p.path.len :0];
    }

    fn clear(self: *View) bool {
        self.lock();
        defer self.unlock();
        const had = self.len != 0;
        self.len = 0;
        self.skip = 0;
        return had;
    }
};

/// Renderer side: lays out the pictures and draws them.
pub const Renderer = struct {
    images: imagepkg.State = .empty,
    cache_generation: u64 = 0,
    cell: [2]u32 = .{ 0, 0 },

    pub fn deinit(self: *Renderer, alloc: Allocator) void {
        self.images.deinit(alloc);
    }

    /// Recomputes `view`. Must be called with the terminal locked, right after
    /// `RenderState.beginUpdate`. Returns true if the map changed, in which case
    /// the renderer must rebuild every row.
    pub fn update(
        self: *Renderer,
        view: *View,
        state: *const terminal.RenderState,
        t: *terminal.Terminal,
        mode: configpkg.Config.InlineMedia,
        cell_width: u32,
        cell_height: u32,
    ) bool {
        // A program owns the screen: the alternate screen, or mouse reporting,
        // which also catches tmux configured not to use it (`smcup@`). Rows
        // pushed off such a screen can't be scrolled back to.
        const managed = t.screens.active_key == .alternate or
            (t.flags.mouse_event != .none and t.screens.active.viewportIsBottom());
        const active = mode != .false and !(managed and mode == .primary) and cache.callbacks != null and
            state.rows > 0 and state.rows <= max_rows and
            cell_width > 0 and cell_height > 0;
        if (!active) {
            return view.clear();
        }

        const generation = cache.generation.load(.monotonic);
        const cell: [2]u32 = .{ cell_width, cell_height };
        if (state.dirty == .false and generation == self.cache_generation and
            std.meta.eql(cell, self.cell)) return false;
        self.cache_generation = generation;
        self.cell = cell;

        var found: Found = .{};
        found.scan(state, t, managed, cell_width, cell_height);
        if (found.len == 0) return view.clear();

        var gaps: [layout.max_pictures]layout.Gap = undefined;
        for (gaps[0..found.len], found.gaps[0..found.len]) |*dst, src| dst.* = src;

        var wanted: [layout.max_pictures]u8 = undefined;
        for (wanted[0..found.len], gaps[0..found.len]) |*dst, g| dst.* = g.rows;

        const screen = t.screens.active;
        var rows: [max_rows]layout.Entry = undefined;
        const skip = skip: {
            const out = rows[0..state.rows];
            const list = gaps[0..found.len];
            const cursor: ?u16 = if (state.cursor.viewport) |v| v.y else null;
            var blank: [max_rows]bool = undefined;
            for (blank[0..state.rows], state.row_data.items(.cells)[0..state.rows]) |*b, *cells| {
                b.* = isBlank(cells.items(.raw));
            }
            if (managed) break :skip layout.buildAlt(out, list, blank[0..state.rows], cursor);
            break :skip layout.build(
                out,
                list,
                blankTail(blank[0..state.rows], cursor orelse 0),
                screen.pages.scrollbar().offset,
                screen.viewportIsBottom(),
            );
        };

        // A shrunk gap gets a smaller picture, not a cropped one.
        for (found.pictures[0..found.len], gaps[0..found.len], wanted[0..found.len]) |*p, g, want| {
            const limit = @as(u32, g.rows) * cell_height;
            if (g.rows == want or p.height <= limit) continue;
            p.width = @intCast(@as(u64, p.width) * limit / p.height);
            p.height = limit;
        }

        view.lock();
        defer view.unlock();
        var changed = view.len != state.rows or view.skip != skip;
        if (!changed) for (view.rows[0..view.len], rows[0..state.rows]) |a, b| {
            if (!std.meta.eql(a, b)) changed = true;
        };
        for (0..layout.max_pictures) |i| {
            const new: Picture = if (i < found.len) found.pictures[i] else .{};
            const old = &view.pictures[i];
            if (old.id != new.id or old.width != new.width or old.height != new.height) changed = true;
            old.* = new;
            if (i < found.len) {
                const path = new.path;
                @memcpy(view.paths[i][0..path.len], path);
                view.paths[i][path.len] = 0;
                old.path = view.paths[i][0..path.len :0];
            }
        }
        view.len = state.rows;
        view.skip = skip;
        @memcpy(view.rows[0..state.rows], rows[0..state.rows]);
        return changed;
    }

    /// Moves Kitty graphics placements along with the text they sit on.
    pub fn shiftPlacements(view: *View, placements: []imagepkg.Placement) void {
        view.lock();
        defer view.unlock();
        if (view.len == 0) return;
        for (placements) |*p| {
            if (p.y >= 0) if (view.displayRowLocked(@as(u32, @intCast(p.y)))) |y| {
                p.y = @intCast(y);
                continue;
            };
            p.y -= @intCast(view.skip);
        }
    }

    /// Rebuild the textures and placements to match `view`.
    /// Uses state read by drawing, so the draw mutex must be held.
    pub fn prepare(self: *Renderer, alloc: Allocator, view: *View) void {
        view.lock();
        defer view.unlock();
        self.images.kitty_placements.clearRetainingCapacity();

        var it = self.images.images.iterator();
        while (it.next()) |kv| {
            for (view.pictures) |p| {
                if (p.id == kv.key_ptr.kitty) break;
            } else kv.value_ptr.image.markForUnload();
        }

        var row: usize = 0;
        while (row < view.len) {
            const e = view.rows[row];
            if (e.pic == layout.none) {
                row += 1;
                continue;
            }
            var end = row + 1;
            while (end < view.len and view.rows[end].pic == e.pic) end += 1;
            defer row = end;
            self.place(alloc, view.pictures[e.pic], row, e.slice, end - row) catch |err| {
                std.log.scoped(.inline_media).warn("error placing picture err={}", .{err});
            };
        }
    }

    fn place(
        self: *Renderer,
        alloc: Allocator,
        p: Picture,
        row: usize,
        first_slice: u32,
        count: usize,
    ) Allocator.Error!void {
        const top = first_slice * self.cell[1];
        if (p.height <= top) return;
        const height: u32 = @min(p.height - top, @as(u32, @intCast(count)) * self.cell[1]);

        const id: imagepkg.Id = .{ .kitty = p.id };
        const gop = try self.images.images.getOrPut(alloc, id);
        const unloading = gop.found_existing and gop.value_ptr.image.isUnloading();
        if (!gop.found_existing or unloading) {
            const pixels = cache.copy(alloc, p.path, p.id) orelse {
                if (!gop.found_existing) _ = self.images.images.remove(id);
                return;
            };
            if (unloading) gop.value_ptr.image.deinit(alloc);
            gop.value_ptr.* = .{ .generation = p.id, .image = .{ .pending = .{
                .width = p.image_width,
                .height = p.image_height,
                .pixel_format = .rgba,
                .data = pixels.ptr,
            } } };
        }

        try self.images.kitty_placements.append(alloc, .{
            .image_id = id,
            .layer = .above_text,
            .x = 0,
            .y = @intCast(row),
            .z = 0,
            .width = p.width,
            .height = height,
            .cell_offset_x = 0,
            .cell_offset_y = 0,
            .source_x = 0,
            .source_y = @intCast(@as(u64, top) * p.image_height / p.height),
            .source_width = p.image_width,
            .source_height = @intCast(@max(1, @as(u64, height) * p.image_height / p.height)),
        });
    }
};

fn isBlank(cells: []const terminal.page.Cell) bool {
    for (cells) |raw| {
        if (raw.hasStyling() or
            raw.content_tag == .bg_color_palette or
            raw.content_tag == .bg_color_rgb) return false;
        if (raw.hasText() and raw.codepoint() != ' ') return false;
    }
    return true;
}

/// Rows at the bottom with nothing on them, below the cursor.
fn blankTail(blank: []const bool, cursor: usize) usize {
    var n: usize = 0;
    while (blank.len - n - 1 > cursor and blank[blank.len - n - 1]) n += 1;
    return n;
}

/// The pictures named by the visible lines.
const Found = struct {
    len: usize = 0,
    gaps: [layout.max_pictures]layout.Gap = undefined,
    pictures: [layout.max_pictures]Picture = undefined,
    paths: [layout.max_pictures][std.fs.max_path_bytes]u8 = undefined,

    fn scan(
        self: *Found,
        state: *const terminal.RenderState,
        t: *const terminal.Terminal,
        managed: bool,
        cell_width: u32,
        cell_height: u32,
    ) void {
        const rows = state.row_data.slice();
        var line: [4096]u8 = undefined;
        var len: usize = 0;

        // Bottom up, so a file named twice is shown at its latest mention.
        var end: usize = state.rows;
        while (end > 0) {
            var start = end - 1;
            while (start > 0 and rows.items(.raw)[start - 1].wrap) start -= 1;
            defer end = start;
            // On a program's screen the last line is a status bar or input
            // box; a picture below it would move it off the bottom.
            if (managed and end == state.rows) continue;

            len = 0;
            for (start..end) |y| {
                const cells = rows.items(.cells)[y].slice();
                for (cells.items(.raw), cells.items(.grapheme)) |raw, grapheme| {
                    if (raw.wide == .spacer_head or raw.wide == .spacer_tail) continue;
                    var ch: u21 = if (raw.hasText()) raw.codepoint() else ' ';
                    // Box drawing (tmux pane borders, TUI frames) ends a path.
                    if (ch >= 0x2500 and ch <= 0x257F) ch = '|';
                    append(&line, &len, ch);
                    if (raw.content_tag == .codepoint_grapheme) {
                        for (grapheme) |cp| append(&line, &len, cp);
                    }
                }
            }

            var it: layout.Candidates = .{ .line = line[0..len] };
            while (it.next()) |candidate| {
                if (self.len == layout.max_pictures) break;
                self.add(candidate, @intCast(end - 1), state, t, cell_width, cell_height);
            }
        }

        // The map wants them top to bottom.
        std.mem.reverse(layout.Gap, self.gaps[0..self.len]);
        std.mem.reverse(Picture, self.pictures[0..self.len]);
    }

    fn append(line: []u8, len: *usize, cp: u21) void {
        if (len.* + 4 > line.len) return;
        len.* += std.unicode.utf8Encode(cp, line[len.*..]) catch 0;
    }

    fn add(
        self: *Found,
        candidate: []const u8,
        anchor: u16,
        state: *const terminal.RenderState,
        t: *const terminal.Terminal,
        cell_width: u32,
        cell_height: u32,
    ) void {
        const buf = &self.paths[self.len];
        const home: ?[]const u8 = if (std.c.getenv("HOME")) |h| std.mem.span(h) else null;
        const path = layout.resolve(buf, candidate, t.getPwd(), home) orelse return;
        for (self.pictures[0..self.len]) |p| if (std.mem.eql(u8, p.path, path)) return;
        const image = cache.lookup(path) orelse return;

        const rows_max: u32 = @min(max_picture_rows, state.rows / 2);
        const scale: f64 = @min(
            1.0,
            @as(f64, @floatFromInt(state.cols * cell_width)) / @as(f64, @floatFromInt(image.width)),
            @as(f64, @floatFromInt(rows_max * cell_height)) / @as(f64, @floatFromInt(image.height)),
        );
        const width: u32 = @intFromFloat(@as(f64, @floatFromInt(image.width)) * scale);
        const height: u32 = @intFromFloat(@as(f64, @floatFromInt(image.height)) * scale);
        if (width == 0 or height == 0) return;

        self.pictures[self.len] = .{
            .path = path,
            .id = image.id,
            .image_width = image.width,
            .image_height = image.height,
            .width = width,
            .height = height,
        };
        self.gaps[self.len] = .{
            .anchor = anchor,
            .rows = @intCast(std.math.divCeil(u32, height, cell_height) catch unreachable),
        };
        self.len += 1;
    }
};

test {
    _ = layout;
}

test "inline media: mouse positions follow the drawn rows" {
    const testing = std.testing;
    var view: View = .{};
    view.len = 4;
    view.rows[0..4].* = .{ .{ .src = 1 }, .{ .src = 2 }, .{ .src = 2, .pic = 0 }, .{ .src = 3 } };
    view.pictures[0] = .{ .path = "/a.png", .width = 10, .height = 8 };

    try testing.expectEqual(@as(u32, 1), view.sourceRow(@as(u32, 0)));
    try testing.expectEqual(@as(u32, 2), view.sourceRow(@as(u32, 2)));
    try testing.expectEqual(@as(?u32, 3), view.displayRow(@as(u32, 3)));
    try testing.expectEqual(@as(?u32, null), view.displayRow(@as(u32, 0)));
    // Padding 2, cells 10 high: drawn row 3 is terminal row 3, drawn row 0 is row 1.
    try testing.expectEqual(35.0, view.remapPixelY(35.0, 2, 10));
    try testing.expectEqual(15.0, view.remapPixelY(5.0, 2, 10));

    var buf: [std.fs.max_path_bytes + 1]u8 = undefined;
    try testing.expectEqualStrings("/a.png", view.pictureAt(&buf, 5, 25, 0, 0, 10).?);
    try testing.expectEqual(null, view.pictureAt(&buf, 15, 25, 0, 0, 10));
    try testing.expectEqual(null, view.pictureAt(&buf, 5, 5, 0, 0, 10));
}

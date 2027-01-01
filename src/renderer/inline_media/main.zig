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
/// Height of one picture in a gallery row, and in the strip laid over a pane.
const gallery_rows = 6;
const strip_rows = 4;
const gallery_cols = 24;
/// Mentions this many rows apart, or less, share a gallery.
const gallery_join = 3;

pub const Picture = struct {
    path: [:0]const u8 = "",
    id: u32 = 0,
    image_width: u32 = 0,
    image_height: u32 = 0,
    /// Drawn size in surface pixels. Zero: not drawn (no room in its gallery),
    /// but still listed in the viewer.
    width: u32 = 0,
    height: u32 = 0,
    /// Cells from the left edge of the grid.
    col: u16 = 0,
    /// The gap it is in (`layout.Entry.pic`), on the plain screen.
    gap: u8 = layout.none,
    /// The row it is laid over, on a program's screen.
    row: ?u16 = null,
};

/// Shrinks (never grows) a picture into a box of pixels.
fn fit(p: *Picture, max_width: u32, max_height: u32) void {
    const scale: f64 = @min(
        1.0,
        @as(f64, @floatFromInt(max_width)) / @as(f64, @floatFromInt(p.image_width)),
        @as(f64, @floatFromInt(max_height)) / @as(f64, @floatFromInt(p.image_height)),
    );
    p.width = @intFromFloat(@as(f64, @floatFromInt(p.image_width)) * scale);
    p.height = @intFromFloat(@as(f64, @floatFromInt(p.image_height)) * scale);
    if (p.width == 0 or p.height == 0) hide(p);
}

fn hide(p: *Picture) void {
    p.width = 0;
    p.height = 0;
}

/// Puts fitted pictures side by side, one cell apart, in `cols` columns from
/// `left`. Those that don't fit are hidden, first ones (the oldest) first.
fn arrange(pictures: []Picture, left: u16, cols: u32, cell_width: u32, right: bool) void {
    var first = pictures.len;
    var used: u32 = 0;
    while (first > 0) {
        const p = pictures[first - 1];
        const w = std.math.divCeil(u32, p.width, cell_width) catch unreachable;
        const next = used + w + @intFromBool(used > 0 and w > 0);
        if (next > cols) break;
        used = next;
        first -= 1;
    }
    var col: u32 = if (right) left + cols - used else left;
    for (pictures, 0..) |*p, i| {
        if (i < first) hide(p);
        if (p.width == 0) continue;
        p.col = @intCast(col);
        col += (std.math.divCeil(u32, p.width, cell_width) catch unreachable) + 1;
    }
}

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

    /// The picture at a surface pixel position.
    pub fn pictureAt(
        self: *View,
        x: f64,
        y: f64,
        padding_left: u32,
        padding_top: u32,
        cell_width: u32,
        cell_height: u32,
    ) ?usize {
        const rx = x - @as(f64, @floatFromInt(padding_left));
        const ry = y - @as(f64, @floatFromInt(padding_top));
        if (rx < 0 or ry < 0) return null;
        const ch: f64 = @floatFromInt(cell_height);

        self.lock();
        defer self.unlock();
        const row: usize = @intFromFloat(@min(ry / ch, max_rows));
        for (self.pictures, 0..) |p, i| {
            if (p.width == 0) continue;
            const px = rx - @as(f64, @floatFromInt(p.col * cell_width));
            const py = if (p.row) |top|
                ry - @as(f64, @floatFromInt(top)) * ch
            else py: {
                if (row >= self.len or self.rows[row].pic != p.gap) continue;
                break :py @as(f64, @floatFromInt(self.rows[row].slice)) * ch + @mod(ry, ch);
            };
            if (px >= 0 and py >= 0 and px < @as(f64, @floatFromInt(p.width)) and
                py < @as(f64, @floatFromInt(p.height))) return i;
        }
        return null;
    }

    /// Hands the app every picture on screen, showing number `index`.
    pub fn open(self: *View, index: usize) void {
        const cb = cache.callbacks orelse return;
        var paths: [layout.max_pictures][std.fs.max_path_bytes]u8 = undefined;
        var list: [layout.max_pictures][*:0]const u8 = undefined;
        var n: usize = 0;
        {
            self.lock();
            defer self.unlock();
            for (self.pictures) |p| {
                if (p.path.len == 0) break;
                @memcpy(paths[n][0..p.path.len], p.path);
                paths[n][p.path.len] = 0;
                list[n] = paths[n][0..p.path.len :0];
                n += 1;
            }
        }
        if (index < n) cb.open(&list, n, index);
    }

    fn clear(self: *View) bool {
        self.lock();
        defer self.unlock();
        const had = self.len != 0;
        self.len = 0;
        self.skip = 0;
        self.pictures = @splat(.{});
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
        found.scan(state, t, managed);
        if (found.len == 0) return view.clear();

        var rows: [max_rows]layout.Entry = undefined;
        const out = rows[0..state.rows];
        const pictures = found.pictures[0..found.len];
        const skip = if (managed) skip: {
            // Overlaid pictures move no rows.
            for (out, 0..) |*e, y| e.* = .{ .src = @intCast(y) };
            overlayPictures(&found, state, cell_width, cell_height);
            break :skip 0;
        } else plainPictures(&found, out, state, t.screens.active, cell_width, cell_height);

        view.lock();
        defer view.unlock();
        var changed = view.len != state.rows or view.skip != skip;
        if (!changed) for (view.rows[0..view.len], rows[0..state.rows]) |a, b| {
            if (!std.meta.eql(a, b)) changed = true;
        };
        for (0..layout.max_pictures) |i| {
            const new: Picture = if (i < found.len) found.pictures[i] else .{};
            const old = &view.pictures[i];
            if (old.id != new.id or old.width != new.width or old.height != new.height or
                old.col != new.col or old.gap != new.gap or !std.meta.eql(old.row, new.row)) changed = true;
            old.* = new;
            if (i < pictures.len) {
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

        for (view.pictures) |p| {
            if (p.width == 0) continue;
            var row: usize = p.row orelse 0;
            var slice: u32 = 0;
            var count: usize = view.len -| row;
            if (p.row == null) {
                while (row < view.len and view.rows[row].pic != p.gap) row += 1;
                if (row == view.len) continue;
                slice = view.rows[row].slice;
                var end = row;
                while (end < view.len and view.rows[end].pic == p.gap) end += 1;
                count = end - row;
            }
            self.place(alloc, p, row, slice, count) catch |err| {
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
            .x = p.col,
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

/// Whether the cell is part of a pane border: a vertical line at least a third
/// of the screen tall (shorter ones are trees and boxes inside a pane).
fn isBorder(state: *const terminal.RenderState, y: usize, x: usize) bool {
    const cells = state.row_data.items(.cells);
    const vertical = struct {
        fn at(raw: terminal.page.Cell) bool {
            if (!raw.hasText()) return false;
            return switch (raw.codepoint()) {
                0x2502, 0x2503, 0x2551, 0x251C, 0x2524, 0x253C, 0x2523, 0x252B, 0x254B => true,
                else => false,
            };
        }
    }.at;
    if (!vertical(cells[y].items(.raw)[x])) return false;
    var top = y;
    while (top > 0 and vertical(cells[top - 1].items(.raw)[x])) top -= 1;
    var bottom = y + 1;
    while (bottom < state.rows and vertical(cells[bottom].items(.raw)[x])) bottom += 1;
    return bottom - top >= @max(5, state.rows / 3);
}

/// Finds room for a picture named on row `anchor` of the pane in columns
/// `left..right`. Horizontal rules (pane borders, input boxes) and the cursor
/// bound it.
fn spotIn(
    state: *const terminal.RenderState,
    anchor: u16,
    left: u16,
    right: u16,
    max_picture: u16,
) ?layout.Spot {
    const cells = state.row_data.items(.cells);
    const cursor: ?u16 = cursor: {
        const v = state.cursor.viewport orelse break :cursor null;
        break :cursor if (v.x >= left and v.x < right) v.y else null;
    };
    const stop = struct {
        fn at(row: []const terminal.page.Cell, cur: ?u16, y: usize) bool {
            if (cur) |c| if (c == y) return true;
            for (row[0..@min(row.len, 2)]) |raw| {
                if (!raw.hasText()) return false;
                if (raw.codepoint() != 0x2500 and raw.codepoint() != 0x2501) return false;
            }
            return true;
        }
    }.at;

    var top: u16 = anchor;
    while (top > 0 and !stop(cells[top - 1].items(.raw)[left..right], cursor, top - 1)) top -= 1;
    var below: u16 = 0;
    var free: u16 = 0;
    var y: usize = anchor + 1;
    while (y < state.rows) : (y += 1) {
        const row = cells[y].items(.raw)[left..right];
        if (stop(row, cursor, y)) break;
        if (free == below and isBlank(row)) free += 1;
        below += 1;
    }
    return layout.overlay(anchor, right - left, anchor - top, below, free, max_picture);
}

/// The room around row `anchor` of the pane in columns `left..right`.
/// Horizontal rules (pane borders, input boxes) and the cursor bound it.
const Room = struct { top: u16, below: u16, free: u16 };

fn roomIn(state: *const terminal.RenderState, anchor: u16, left: u16, right: u16) Room {
    const cells = state.row_data.items(.cells);
    const cursor: ?u16 = cursor: {
        const v = state.cursor.viewport orelse break :cursor null;
        break :cursor if (v.x >= left and v.x < right) v.y else null;
    };
    const stop = struct {
        fn at(row: []const terminal.page.Cell, cur: ?u16, y: usize) bool {
            if (cur) |c| if (c == y) return true;
            for (row[0..@min(row.len, 2)]) |raw| {
                if (!raw.hasText()) return false;
                if (raw.codepoint() != 0x2500 and raw.codepoint() != 0x2501) return false;
            }
            return true;
        }
    }.at;

    var room: Room = .{ .top = anchor, .below = 0, .free = 0 };
    while (room.top > 0 and !stop(cells[room.top - 1].items(.raw)[left..right], cursor, room.top - 1)) room.top -= 1;
    var y: usize = anchor + 1;
    while (y < state.rows) : (y += 1) {
        const row = cells[y].items(.raw)[left..right];
        if (stop(row, cursor, y)) break;
        if (room.free == room.below and isBlank(row)) room.free += 1;
        room.below += 1;
    }
    return room;
}

/// A program's screen: pictures go in the empty rows under the latest path, one
/// large or several as a gallery. Without room they become a strip in the
/// pane's top right corner, which stays put while the text moves.
fn overlayPictures(found: *Found, state: *const terminal.RenderState, cell_width: u32, cell_height: u32) void {
    var rooms: [layout.max_pictures]Room = undefined;
    for (0..found.len) |i| {
        const pane = found.panes[i];
        rooms[i] = roomIn(state, found.anchors[i], pane[0], pane[1]);
    }

    var done: [layout.max_pictures]bool = @splat(false);
    for (0..found.len) |i| {
        if (done[i]) continue;
        const pane = found.panes[i];
        const room = rooms[i];
        var members: [layout.max_pictures]u8 = undefined;
        var group: [layout.max_pictures]Picture = undefined;
        var n: usize = 0;
        for (i..found.len) |j| {
            if (!std.meta.eql(found.panes[j], pane) or rooms[j].top != room.top) continue;
            done[j] = true;
            members[n] = @intCast(j);
            group[n] = found.pictures[j];
            n += 1;
        }

        const cols: u32 = pane[1] - pane[0];
        if (n == 1 and room.free >= strip_rows) {
            const high = @min(room.free, max_picture_rows, state.rows / 2);
            fit(&group[0], cols * cell_width, high * cell_height);
            group[0].row = found.anchors[i] + 1;
            group[0].col = pane[0];
        } else if (n > 1 and rooms[members[n - 1]].free >= strip_rows) {
            // Room under the latest path: a gallery there covers nothing.
            const last = members[n - 1];
            const most: u16 = gallery_rows;
            const high = @min(rooms[last].free, most);
            for (group[0..n]) |*p| {
                fit(p, @min(gallery_cols, cols) * cell_width, high * cell_height);
                p.row = found.anchors[last] + 1;
            }
            arrange(group[0..n], pane[0], cols, cell_width, false);
        } else {
            const height: u32 = found.anchors[i] - room.top + 1;
            // `i` is the oldest mention, so the section may go on below it.
            const section = height + room.below;
            const high = @min(strip_rows, section);
            const each = @min(gallery_cols, cols / 2);
            for (group[0..n]) |*p| {
                if (high < 2) hide(p) else fit(p, each * cell_width, high * cell_height);
                p.row = room.top;
            }
            const half = cols / 2;
            arrange(group[0..n], @intCast(pane[1] - half), half, cell_width, true);
        }
        for (members[0..n], group[0..n]) |j, p| found.pictures[j] = p;
    }
}

/// The plain screen: gaps between lines. Mentions close together share one gap
/// as a gallery row. Returns as `layout.build` does.
fn plainPictures(
    found: *Found,
    out: []layout.Entry,
    state: *const terminal.RenderState,
    screen: *terminal.Screen,
    cell_width: u32,
    cell_height: u32,
) usize {
    var gaps: [layout.max_pictures]layout.Gap = undefined;
    var ends: [layout.max_pictures]usize = undefined;
    var n: usize = 0;
    var first: usize = 0;
    while (first < found.len) {
        var end = first + 1;
        while (end < found.len and found.anchors[end] - found.anchors[end - 1] <= gallery_join) end += 1;
        const single = end - first == 1;
        const most: u16 = if (single) max_picture_rows else gallery_rows;
        const high = @min(most, state.rows / 2);
        const cols: u32 = if (single) state.cols else @min(gallery_cols, state.cols);
        var rows: u32 = 0;
        for (found.pictures[first..end]) |*p| {
            fit(p, cols * cell_width, high * cell_height);
            p.gap = @intCast(n);
            rows = @max(rows, std.math.divCeil(u32, p.height, cell_height) catch unreachable);
        }
        gaps[n] = .{ .anchor = found.anchors[end - 1], .rows = @intCast(rows) };
        ends[n] = end;
        n += 1;
        first = end;
    }

    const cursor: ?u16 = if (state.cursor.viewport) |v| v.y else null;
    var blank: [max_rows]bool = undefined;
    for (blank[0..state.rows], state.row_data.items(.cells)[0..state.rows]) |*b, *cells| {
        b.* = isBlank(cells.items(.raw));
    }
    const skip = layout.build(
        out,
        gaps[0..n],
        blankTail(blank[0..state.rows], cursor orelse 0),
        screen.pages.scrollbar().offset,
        screen.viewportIsBottom(),
    );

    // A shrunk gap gets smaller pictures, not cropped ones.
    first = 0;
    for (gaps[0..n], ends[0..n]) |g, end| {
        const limit = @as(u32, g.rows) * cell_height;
        const group = found.pictures[first..end];
        for (group) |*p| if (p.height > limit) fit(p, p.width, limit);
        arrange(group, 0, state.cols, cell_width, false);
        first = end;
    }
    return skip;
}

/// The pictures named by the visible lines, top to bottom.
const Found = struct {
    len: usize = 0,
    anchors: [layout.max_pictures]u16 = undefined,
    /// Columns of the pane naming each one.
    panes: [layout.max_pictures][2]u16 = undefined,
    pictures: [layout.max_pictures]Picture = undefined,
    paths: [layout.max_pictures][std.fs.max_path_bytes]u8 = undefined,

    fn scan(
        self: *Found,
        state: *const terminal.RenderState,
        t: *const terminal.Terminal,
        managed: bool,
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
            // On a program's screen the last line is a status bar.
            if (managed and end == state.rows) continue;

            // A program's screen may hold panes side by side, each with its
            // own text. Read them one at a time.
            const anchor: u16 = @intCast(end - 1);
            var left: u16 = 0;
            while (left < state.cols) {
                var right: u16 = left;
                while (right < state.cols and !(managed and isBorder(state, anchor, right))) right += 1;
                defer left = right + 1;
                if (right == left) continue;

                // Only a pane as wide as the screen has real soft wraps.
                const whole = left == 0 and right == state.cols;
                len = 0;
                for (if (whole) start else anchor..end) |y| {
                    const cells = rows.items(.cells)[y].slice();
                    for (cells.items(.raw)[left..right], cells.items(.grapheme)[left..right]) |raw, grapheme| {
                        if (raw.wide == .spacer_head or raw.wide == .spacer_tail) continue;
                        var ch: u21 = if (raw.hasText()) raw.codepoint() else ' ';
                        // Box drawing (TUI frames) ends a path.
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
                    self.add(candidate, anchor, .{ left, right }, t);
                }
            }
        }

        // The maps want them top to bottom.
        std.mem.reverse(u16, self.anchors[0..self.len]);
        std.mem.reverse([2]u16, self.panes[0..self.len]);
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
        pane: [2]u16,
        t: *const terminal.Terminal,
    ) void {
        const buf = &self.paths[self.len];
        const home: ?[]const u8 = if (std.c.getenv("HOME")) |h| std.mem.span(h) else null;
        const path = layout.resolve(buf, candidate, t.getPwd(), home) orelse return;
        for (self.pictures[0..self.len]) |p| if (std.mem.eql(u8, p.path, path)) return;
        const image = cache.lookup(path) orelse return;
        self.anchors[self.len] = anchor;
        self.panes[self.len] = pane;
        self.pictures[self.len] = .{
            .path = path,
            .id = image.id,
            .image_width = image.width,
            .image_height = image.height,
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

    view.pictures[0].gap = 0;
    try testing.expectEqual(0, view.pictureAt(5, 25, 0, 0, 1, 10).?);
    try testing.expectEqual(null, view.pictureAt(15, 25, 0, 0, 1, 10));
    try testing.expectEqual(null, view.pictureAt(5, 5, 0, 0, 1, 10));
    // Laid over column 20, row 1.
    view.pictures[1] = .{ .path = "/b.png", .width = 10, .height = 8, .col = 20, .row = 1 };
    try testing.expectEqual(1, view.pictureAt(25, 15, 0, 0, 1, 10).?);
    try testing.expectEqual(null, view.pictureAt(19, 15, 0, 0, 1, 10));
}

test "inline media: gallery rows hide the oldest that don't fit" {
    const testing = std.testing;
    var p: [3]Picture = @splat(.{ .image_width = 100, .image_height = 100 });
    for (&p) |*x| fit(x, 40, 40);
    try testing.expectEqual(40, p[0].width);
    // 10px cells: each is 4 columns; 10 columns hold two and the space between.
    arrange(&p, 0, 10, 10, false);
    try testing.expectEqual(0, p[0].width);
    try testing.expectEqual(0, p[1].col);
    try testing.expectEqual(5, p[2].col);
    arrange(p[1..], 20, 10, 10, true);
    try testing.expectEqual(21, p[1].col);
}

test "inline media: a pane ends at its borders" {
    const testing = std.testing;
    const alloc = testing.allocator;
    var t = try terminal.Terminal.init(testing.io, alloc, .{ .cols = 21, .rows = 12 });
    defer t.deinit(alloc);
    var stream = t.vtStream();
    defer stream.deinit();
    for (0..12) |y| {
        stream.nextSlice(if (y == 2) "text      \u{2502}/a.png" else "text      \u{2502}");
        if (y < 11) stream.nextSlice("\r\n");
    }
    stream.nextSlice("\x1b[1;1H");
    var state: terminal.RenderState = .empty;
    defer state.deinit(alloc);
    try state.update(alloc, &t);

    try testing.expect(isBorder(&state, 2, 10));
    try testing.expectEqual(Room{ .top = 0, .below = 9, .free = 9 }, roomIn(&state, 2, 11, 21));
}

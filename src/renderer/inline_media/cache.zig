//! ghostty+ inline-media: process-wide picture cache. The app (not the render
//! thread) checks and decodes files; it is asked through `callbacks`.
const std = @import("std");
const global = @import("../../global.zig");

const alloc = std.heap.smp_allocator;
const max_entries = 512;
const max_ready = 64;
/// How often a file still on screen is checked again.
const recheck_ms = 2000;

pub const Callbacks = struct {
    /// Must return quickly; answers later with `complete`. Called on a render
    /// thread. `cached` means a picture is already held, so an unchanged file
    /// needs no answer.
    load: *const fn ([*:0]const u8, bool) callconv(.c) void,
    /// Open a clicked picture. Called on the main thread.
    /// Gets every picture on screen and which one was clicked.
    open: *const fn ([*]const [*:0]const u8, usize, usize) callconv(.c) void,
};

pub var callbacks: ?Callbacks = null;

pub const Picture = struct {
    width: u32,
    height: u32,
    /// Unique per decode.
    id: u32,
    rgba: []u8,
};

const Entry = struct {
    picture: ?Picture = null,
    checked: std.Io.Timestamp,
};
var mutex: std.Io.Mutex = .init;
var map: std.StringArrayHashMapUnmanaged(Entry) = .empty;
var next_id: u32 = 1;
/// Bumped whenever a picture arrives, so renderers know to lay out again.
pub var generation: std.atomic.Value(u64) = .init(0);

/// Returns the size and id of a ready picture, asking for it (or for a newer
/// one) when due. The returned pixels are not valid: use `copy`.
pub fn lookup(path: [:0]const u8) ?Picture {
    const cb = callbacks orelse return null;
    const io = global.io();
    const picture: ?Picture = picture: {
        mutex.lockUncancelable(io);
        defer mutex.unlock(io);
        const now: std.Io.Timestamp = .now(io, .awake);
        if (map.getPtr(path)) |entry| {
            if (entry.checked.durationTo(now).toMilliseconds() < recheck_ms) return entry.picture;
            entry.checked = now;
            break :picture entry.picture;
        }
        if (map.count() >= max_entries) remove(0);
        const key = alloc.dupe(u8, path) catch return null;
        map.put(alloc, key, .{ .checked = now }) catch {
            alloc.free(key);
            return null;
        };
        break :picture null;
    };
    cb.load(path.ptr, picture != null);
    return picture;
}

/// Drops an entry. Requires the mutex.
fn remove(i: usize) void {
    const key = map.keys()[i];
    if (map.values()[i].picture) |p| alloc.free(p.rgba);
    map.orderedRemoveAt(i);
    alloc.free(key);
}

/// Pixels of picture `id`, copied with `gpa`. Null if a reload replaced it, since
/// the new one may have another size.
pub fn copy(gpa: std.mem.Allocator, path: []const u8, id: u32) ?[]u8 {
    const io = global.io();
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const entry = map.get(path) orelse return null;
    const p = entry.picture orelse return null;
    if (p.id != id) return null;
    return gpa.dupe(u8, p.rgba) catch null;
}

/// `rgba` is opaque RGBA8 of width * height, or null if the file is unusable.
pub fn complete(path: []const u8, rgba: ?[*]const u8, width: u32, height: u32) void {
    const io = global.io();
    mutex.lockUncancelable(io);
    defer mutex.unlock(io);
    const entry = map.getPtr(path) orelse return;
    const data: ?[]const u8 = if (rgba) |d|
        if (width == 0 or height == 0 or width > 4096 or height > 4096) null else d[0 .. @as(usize, width) * height * 4]
    else
        null;

    if (entry.picture) |old| {
        if (data) |d| if (old.width == width and std.mem.eql(u8, old.rgba, d)) return;
        alloc.free(old.rgba);
        entry.picture = null;
        _ = generation.fetchAdd(1, .monotonic);
    }
    const owned = alloc.dupe(u8, data orelse return) catch return;
    entry.picture = .{ .width = width, .height = height, .id = next_id, .rgba = owned };
    next_id +%= 1;
    _ = generation.fetchAdd(1, .monotonic);

    // Bound the memory held by pixels, oldest first.
    var ready: usize = 0;
    for (map.values()) |v| ready += @intFromBool(v.picture != null);
    var i: usize = 0;
    while (ready > max_ready) {
        if (map.values()[i].picture != null) {
            remove(i);
            ready -= 1;
        } else i += 1;
    }
}

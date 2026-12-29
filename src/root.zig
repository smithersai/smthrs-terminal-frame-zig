//! Translate UTF-16 spans on one wrapped terminal line into xterm screen ranges.
//! Cell widths come from the renderer. No table of Unicode widths can recover
//! its continuation cells, pending wrap or the difference between typed and
//! untouched spaces.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const max_cells = 1024 * 1024;
pub const max_bytes = 8 * 1024 * 1024;
pub const max_spans = 65536;

/// One physical cell. An empty width-one cell is unwritten. A width-two
/// character is followed by an empty width-zero continuation in the same row.
pub const Cell = struct { chars: []const u8, width: u8 };
/// Zero-based start and positive length, both in UTF-16 code units.
pub const Span = struct { start: u32, length: u32 };
/// One-based buffer coordinates. The end of a range is inclusive.
pub const Point = struct { x: u32, y: u32 };
pub const Range = struct { start: Point, end: Point };
pub const Line = struct {
    /// Buffer row number of the first physical row, starting at one.
    firstRow: u32,
    /// Include all cells, even the blank cells at the right edge of the screen.
    rows: []const []const Cell,
    /// Ordered, disjoint spans in the joined line. Adjacent spans are allowed.
    spans: []const Span,
};
pub const Projection = struct {
    text: []u8,
    ranges: []Range,

    /// Borrow complete ranges that touch buffer row y. Excluding other rows
    /// prevents a previous row's link from obscuring a later hover target.
    /// Both endpoints are monotone because input spans are ordered and disjoint.
    pub fn forRow(self: Projection, y: u32) []const Range {
        var lo: usize = 0;
        var hi = self.ranges.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.ranges[mid].end.y < y) lo = mid + 1 else hi = mid;
        }
        const start = lo;
        hi = self.ranges.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (self.ranges[mid].start.y <= y) lo = mid + 1 else hi = mid;
        }
        return self.ranges[start..lo];
    }

    /// Release both independent allocations with the allocator passed to project.
    pub fn deinit(self: *Projection, a: Allocator) void {
        a.free(self.text);
        a.free(self.ranges);
        self.* = undefined;
    }
};

pub const Error = Allocator.Error || error{
    InvalidRow,
    InvalidCell,
    InvalidUtf8,
    InvalidSpan,
    SpanOutOfBounds,
    TooLarge,
};

/// A scalar contributes one code unit, plus a second for a four-byte sequence.
/// The renderer may store several scalars in a single cell.
fn units(chars: []const u8) u32 {
    var count: u32 = 0;
    for (chars) |byte| {
        if (byte & 0xc0 == 0x80) continue;
        count += if (byte >= 0xf0) @as(u32, 2) else 1;
    }
    return count;
}

fn validate(line: Line) Error!void {
    if (line.rows.len == 0 or line.firstRow == 0 or
        line.rows.len - 1 > std.math.maxInt(u32) - line.firstRow) return error.InvalidRow;
    if (line.spans.len > max_spans) return error.TooLarge;
    var next: u32 = 0;
    for (line.spans) |span| {
        if (span.length == 0 or span.start < next) return error.InvalidSpan;
        if (span.start > max_bytes or span.length > max_bytes - span.start) return error.SpanOutOfBounds;
        next = span.start + span.length;
    }
    var count: usize = 0;
    for (line.rows) |row| {
        if (row.len == 0) return error.InvalidRow;
        if (row.len > max_cells - count) return error.TooLarge;
        count += row.len;
        var continuation = false;
        for (row) |cell| {
            if (continuation) {
                if (cell.width != 0 or cell.chars.len != 0) return error.InvalidCell;
            } else switch (cell.width) {
                1 => {},
                2 => if (cell.chars.len == 0) return error.InvalidCell,
                else => return error.InvalidCell,
            }
            continuation = cell.width == 2;
        }
        if (continuation) return error.InvalidCell;
    }
}

/// xterm trims unwritten cells on the final row. A wrap before a wide
/// glyph can leave exactly one unused cell at the previous right edge.
fn visible(rows: []const []const Cell, i: usize) []const Cell {
    const row = rows[i];
    var end = row.len;
    if (i + 1 == rows.len) {
        while (end > 0 and row[end - 1].chars.len == 0 and row[end - 1].width == 1) end -= 1;
    } else if (rows[i + 1][0].width == 2 and row[end - 1].width == 1 and row[end - 1].chars.len == 0) {
        end -= 1;
    }
    return row[0..end];
}

/// Borrow all input. Walk the cells and spans in order, including both
/// endpoints of every span that falls within one combined character.
/// Pass empty spans to obtain just the joined text. Call deinit on success.
pub fn project(a: Allocator, line: Line) Error!Projection {
    try validate(line);
    const ranges = try a.alloc(Range, line.spans.len);
    errdefer a.free(ranges);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    var cursor: u32 = 0;
    var index: usize = 0;
    for (0..line.rows.len) |i| {
        const y = line.firstRow + @as(u32, @intCast(i));
        for (visible(line.rows, i), 0..) |cell, j| {
            if (cell.width == 0) continue;
            const chars = if (cell.chars.len == 0) " " else cell.chars;
            if (chars.len > max_bytes - text.items.len) return error.TooLarge;
            if (!std.unicode.utf8ValidateSlice(chars)) return error.InvalidUtf8;
            try text.appendSlice(a, chars);
            const limit = cursor + units(chars);
            const x: u32 = @intCast(j);
            while (index < line.spans.len) : (index += 1) {
                const span = line.spans[index];
                if (span.start >= limit) break;
                if (span.start >= cursor) ranges[index].start = .{ .x = x + 1, .y = y };
                if (span.start + span.length > limit) break;
                ranges[index].end = .{ .x = x + cell.width, .y = y };
            }
            cursor = limit;
        }
    }
    if (index != line.spans.len) return error.SpanOutOfBounds;
    return .{ .text = try text.toOwnedSlice(a), .ranges = ranges };
}

test {
    _ = @import("tests.zig");
}

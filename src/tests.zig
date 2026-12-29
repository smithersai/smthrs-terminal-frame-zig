const std = @import("std");
const t = std.testing;
const a = t.allocator;
const frame = @import("root.zig");
const Cell = frame.Cell;
const Span = frame.Span;
const Range = frame.Range;
const blank = narrow("");
const tail: Cell = .{ .chars = "", .width = 0 };
const wide: Cell = .{ .chars = "猫", .width = 2 };

fn narrow(chars: []const u8) Cell {
    return .{ .chars = chars, .width = 1 };
}

fn span(start: u32, len: u32) Span {
    return .{ .start = start, .length = len };
}

fn range(x: u32, y: u32, last_x: u32, last_y: u32) Range {
    return .{ .start = .{ .x = x, .y = y }, .end = .{ .x = last_x, .y = last_y } };
}

fn compare(rows: []const []const Cell, spans: []const Span, text: []const u8, ranges: []const Range) !void {
    var result = try frame.project(a, .{ .firstRow = 3, .rows = rows, .spans = spans });
    defer result.deinit(a);
    try t.expectEqualStrings(text, result.text);
    try t.expectEqualDeep(ranges, result.ranges);
}

test "trim final untouched cells while preserving typed and interior spaces" {
    try compare(&.{&.{ blank, narrow("a"), narrow(" "), blank, blank }}, &.{span(1, 2)}, " a ", &.{range(2, 3, 3, 3)});
    try compare(&.{&.{ blank, blank }}, &.{}, "", &.{});
    try compare(&.{ &.{ blank, blank }, &.{ narrow("b"), blank } }, &.{span(2, 1)}, "  b", &.{range(1, 4, 1, 4)});
}

test "early wrap drops only one untouched cell before a wide glyph" {
    const last = &[_]Cell{ wide, tail, blank };
    try compare(&.{ &.{ narrow("a"), blank, blank }, last }, &.{span(0, 3)}, "a 猫", &.{range(1, 3, 2, 4)});
    try compare(&.{ &.{ narrow("a"), blank, narrow(" ") }, last }, &.{span(3, 1)}, "a  猫", &.{range(1, 4, 2, 4)});
    try compare(&.{ &.{ narrow("a"), wide, tail }, last }, &.{span(1, 2)}, "a猫猫", &.{range(2, 3, 2, 4)});
}

test "a span can start or end within a combined or supplementary character" {
    try compare(
        &.{&.{ narrow("e\u{301}"), .{ .chars = "🚀", .width = 2 }, tail, narrow("ß") }},
        &.{ span(0, 1), span(1, 2), span(3, 1), span(4, 1) },
        "e\u{301}🚀ß",
        &.{ range(1, 3, 1, 3), range(1, 3, 3, 3), range(2, 3, 3, 3), range(4, 3, 4, 3) },
    );
}

test "spans cross successive rows without resetting the cell index" {
    const row = &[_]Cell{ narrow("a"), narrow("b"), narrow("c") };
    try compare(&.{ row, row, row }, &.{ span(1, 6), span(8, 1) }, "abcabcabc", &.{ range(2, 3, 1, 5), range(3, 5, 3, 5) });
}

fn reject(err: frame.Error, row: []const Cell, spans: []const Span) !void {
    try t.expectError(err, frame.project(a, .{ .firstRow = 1, .rows = &.{row}, .spans = spans }));
}

test "row coordinates and empty rows are checked before indexing" {
    try reject(error.InvalidRow, &.{}, &.{});
    try t.expectError(error.InvalidRow, frame.project(a, .{ .firstRow = 1, .rows = &.{}, .spans = &.{} }));
    try t.expectError(error.InvalidRow, frame.project(a, .{ .firstRow = 0, .rows = &.{&.{blank}}, .spans = &.{} }));
    try t.expectError(error.InvalidRow, frame.project(a, .{ .firstRow = 0xffffffff, .rows = &.{ &.{blank}, &.{blank} }, .spans = &.{} }));
    var result = try frame.project(a, .{ .firstRow = 0xffffffff, .rows = &.{&.{narrow("z")}}, .spans = &.{span(0, 1)} });
    defer result.deinit(a);
    try t.expectEqual(0xffffffff, result.ranges[0].end.y);
}

test "reject malformed wide pairs, unsupported widths and invalid text" {
    try reject(error.InvalidCell, &.{tail}, &.{});
    try reject(error.InvalidCell, &.{wide}, &.{});
    try reject(error.InvalidCell, &.{ wide, blank }, &.{});
    try reject(error.InvalidCell, &.{ wide, .{ .chars = "x", .width = 0 } }, &.{});
    try reject(error.InvalidCell, &.{ .{ .chars = "", .width = 2 }, tail }, &.{});
    try reject(error.InvalidCell, &.{.{ .chars = "", .width = 3 }}, &.{});
    try reject(error.InvalidUtf8, &.{narrow("\xff")}, &.{});
}

test "reject overlapping, unordered, empty and out of bounds spans" {
    const row = &[_]Cell{ narrow("a"), narrow("b"), blank };
    try reject(error.InvalidSpan, row, &.{ span(0, 2), span(1, 1) });
    try reject(error.InvalidSpan, row, &.{ span(1, 1), span(0, 1) });
    try reject(error.InvalidSpan, row, &.{span(0, 0)});
    try reject(error.SpanOutOfBounds, row, &.{span(2, 1)});
    try reject(error.SpanOutOfBounds, row, &.{span(1, 2)});
    try reject(error.SpanOutOfBounds, row, &.{span(0xffffffff, 1)});
    try reject(error.SpanOutOfBounds, row, &.{span(1, 0xffffffff)});
}

test "all limits include the boundary and reject one extra" {
    const bytes = try a.alloc(u8, frame.max_bytes);
    defer a.free(bytes);
    @memset(bytes, 'x');
    try compare(&.{&.{narrow(bytes)}}, &.{span(0, frame.max_bytes)}, bytes, &.{range(1, 3, 1, 3)});
    try reject(error.TooLarge, &.{ narrow(bytes), narrow("y") }, &.{});

    const cells = try a.alloc(Cell, frame.max_cells + 1);
    defer a.free(cells);
    @memset(cells, narrow("a"));
    const spans = try a.alloc(Span, frame.max_spans + 1);
    defer a.free(spans);
    for (spans, 0..) |*item, i| item.* = span(@intCast(i), 1);
    try reject(error.TooLarge, cells, &.{});
    try reject(error.TooLarge, cells[0..frame.max_cells], spans);
    var result = try frame.project(a, .{
        .firstRow = 1,
        .rows = &.{cells[0..frame.max_cells]},
        .spans = spans[0..frame.max_spans],
    });
    defer result.deinit(a);
    try t.expectEqual(frame.max_cells, result.text.len);
    try t.expectEqual(frame.max_spans, result.ranges.len);
    try t.expectEqual(frame.max_spans, result.ranges[frame.max_spans - 1].end.x);
}

fn exercise(allocator: std.mem.Allocator) !void {
    var result = try frame.project(allocator, .{
        .firstRow = 1,
        .rows = &.{&.{ narrow("a"), wide, tail, narrow("b") }},
        .spans = &.{span(1, 2)},
    });
    defer result.deinit(allocator);
}

test "release all partially built results on allocator failure" {
    try t.checkAllAllocationFailures(a, exercise, .{});
}

test "a row query excludes previous and later links but keeps complete wrapped ranges" {
    const row = &[_]Cell{ narrow("x"), narrow("y"), narrow("z") };
    var result = try frame.project(a, .{
        .firstRow = 10,
        .rows = &.{ row, row, row, row, row },
        .spans = &.{ span(0, 2), span(4, 4), span(8, 1), span(12, 1) },
    });
    defer result.deinit(a);
    try t.expectEqualDeep(result.ranges[0..0], result.forRow(9));
    try t.expectEqualDeep(result.ranges[0..1], result.forRow(10));
    try t.expectEqualDeep(result.ranges[1..2], result.forRow(11));
    try t.expectEqualDeep(result.ranges[1..3], result.forRow(12));
    try t.expectEqualDeep(range(2, 11, 2, 12), result.forRow(12)[0]);
    try t.expectEqual(@as(usize, 0), result.forRow(13).len);
    try t.expectEqualDeep(result.ranges[3..4], result.forRow(14));
    try t.expectEqual(@as(usize, 0), result.forRow(15).len);
}

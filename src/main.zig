//! One JSON batch on standard input and one result per request.
const std = @import("std");
const frame = @import("terminal_frame");
const Text = []const u8;
const Value = std.json.Value;
const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;

const Request = struct {
    firstRow: u32,
    rows: []const []const frame.Cell,
    spans: []const frame.Span,
    queryRow: ?u32 = null,
};

// Keep JSON types strict. The generic decoder also accepts some numeric
// strings and byte arrays, which are ambiguous in a terminal transcript.
fn require(obj: Value, field: Text, tag: std.meta.Tag(Value)) !void {
    if (obj != .object) return error.InvalidRequest;
    const item = obj.object.get(field) orelse return error.MissingField;
    if (std.meta.activeTag(item) != tag) return error.InvalidType;
}

fn run(a: Allocator, writer: *Writer, request: Value) !void {
    try require(request, "firstRow", .integer);
    try require(request, "rows", .array);
    try require(request, "spans", .array);
    if (request.object.contains("queryRow")) try require(request, "queryRow", .integer);
    for (request.object.get("rows").?.array.items) |row| {
        if (row != .array) return error.InvalidRow;
        for (row.array.items) |cell| {
            try require(cell, "width", .integer);
            try require(cell, "chars", .string);
        }
    }
    for (request.object.get("spans").?.array.items) |span| {
        try require(span, "start", .integer);
        try require(span, "length", .integer);
    }
    const data = try std.json.parseFromValueLeaky(Request, a, request, .{});
    if (data.queryRow == 0) return error.InvalidRow;
    var output = try frame.project(a, .{ .firstRow = data.firstRow, .rows = data.rows, .spans = data.spans });
    defer output.deinit(a);
    const ranges = if (data.queryRow) |y| output.forRow(y) else output.ranges;
    try std.json.Stringify.value(.{ .ok = true, .text = output.text, .ranges = ranges }, .{}, writer);
}

fn batch(a: Allocator, io: std.Io) !Text {
    var buf: [4096]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(io, &buf);
    const bytes = try input.interface.allocRemaining(a, .limited(16 * 1024 * 1024));
    // Bound nesting before constructing JSON values, including ignored fields.
    var scanner = std.json.Scanner.initCompleteInput(a, bytes);
    defer scanner.deinit();
    while (try scanner.next() != .end_of_document) {
        if (scanner.stackHeight() > 16) return error.TooDeep;
    }
    const requests = try std.json.parseFromSliceLeaky([]const Value, a, bytes, .{ .duplicate_field_behavior = .@"error" });
    if (requests.len > 512) return error.BatchTooLarge;
    var out: Writer.Allocating = .init(a);
    try out.writer.writeByte('[');
    for (requests, 0..) |request, i| {
        if (i != 0) try out.writer.writeByte(',');
        run(a, &out.writer, request) catch |err| switch (err) {
            error.OutOfMemory, error.WriteFailed => return err,
            else => try std.json.Stringify.value(.{ .ok = false, .@"error" = "TypeError", .message = @errorName(err) }, .{}, &out.writer),
        };
    }
    try out.writer.writeAll("]\n");
    return out.written();
}

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    if ((try init.minimal.args.toSlice(a)).len != 1) {
        std.debug.print("Expected a JSON array on standard input.\n", .{});
        return 2;
    }
    const bytes = batch(a, init.io) catch |err| {
        std.debug.print("{s}\n", .{@errorName(err)});
        return 2;
    };
    try std.Io.File.stdout().writeStreamingAll(init.io, bytes);
    return 0;
}

# Terminal frame ranges in Zig

Map a text match to the cells that xterm highlights. A link can start
after an emoji, cross a soft wrap and end on a wide character. This
library uses the cells from the renderer to recover the coordinates.
It also joins the text so the host can search it first.

The library and `terminal-frame` command require Zig 0.17.1 and have
no package dependencies. The example below targets Linux x86-64. Start
in an empty directory with Bash, Git and Zig on PATH.

## Try one line

```bash
git clone https://github.com/smithersai/smthrs-terminal-frame-zig.git
cd smthrs-terminal-frame-zig
zig build
tool=./zig-out/bin/terminal-frame
example='[{"firstRow":3,"rows":[[{"width":1,"chars":"a"},{"width":2,"chars":"猫"},{"width":0,"chars":""}]],"spans":[{"start":1,"length":1}]}]'
printf '%s' "$example" | "$tool"
```

Expect exit 0 and one JSON line on standard output.

```json
[{"ok":true,"text":"a猫","ranges":[{"start":{"x":2,"y":3},"end":{"x":3,"y":3}}]}]
```

The match occupies one UTF-16 unit and two columns. Try
`printf '[' | "$tool"`. Expect exit 2, empty stdout and a parse
diagnostic on stderr. Repeat the example to confirm recovery.

## Use the library

From the checkout, create a sibling consumer.

```bash
cd ..
mkdir frame_consumer
cd frame_consumer
zig init
```

Add this entry to `.dependencies` in `build.zig.zon`.

```zig
.smthrs_terminal_frame = .{ .path = "../smthrs-terminal-frame-zig" },
```

After the `exe` declaration in the consumer's `build.zig`, add this import.

```zig
const dep = b.dependency("smthrs_terminal_frame", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("terminal_frame", dep.module("terminal_frame"));
```

Replace the consumer's `src/main.zig` with this program.

```zig
const std = @import("std");
const frame = @import("terminal_frame");

pub fn main() !void {
    const a = std.heap.page_allocator;
    var line = try frame.project(a, .{
        .firstRow = 4,
        .rows = &.{
            &.{.{ .chars = "a", .width = 1 }},
            &.{.{ .chars = "b", .width = 1 }},
        },
        .spans = &.{.{ .start = 0, .length = 2 }},
    });
    defer line.deinit(a);
    const hits = line.forRow(5);
    std.debug.print("{s} {d} match(es)\n", .{ line.text, hits.len });
}
```

Run `zig build run`. Expect `ab 1 match(es)` on stderr. Change
`.length = 2` to `.length = 1`. The match now ends on row 4.
Run again and expect `ab 0 match(es)`. Restore the original length,
verify the first result and return with `cd ../smthrs-terminal-frame-zig`.
Remove only the scratch directory `../frame_consumer`.

## Connect a renderer

1. Snapshot one complete logical line, including every physical row
   marked as a continuation of it. Set `firstRow` to its one-based
   buffer row. Pass each cell's `getChars()` as `chars` and
   `getWidth()` as `width`. Retain the empty width-zero continuation
   after every width-two cell. All other cells have width one.
2. Call `project` with an empty `spans` slice for the joined text.
   An unwritten cell is a space within the line. At a wrap before
   a wide glyph the last unused cell is omitted. Unwritten cells at
   the end of the line are trimmed. Typed spaces survive.
3. Find matches in that text and pass the same snapshot with sorted,
   disjoint `spans`. Each has a zero-based `start` and positive
   `length`, both in **UTF-16 code units**. A partial match within
   a combined character includes its whole cell. Returned ranges have
   one-based x and y coordinates and an inclusive end.
4. Supply only `forRow(y)` to a row-specific link provider. The slice
   borrows the result's storage and preserves complete ranges across
   wraps. With the command, set the optional positive `queryRow`
   to filter the output. Omit it to get all ranges.
5. Free every successful projection with `deinit` using its original
   allocator. Inputs are borrowed only during `project`. Drop a
   projection when the underlying line changes or the terminal reflows.

The scan is linear in cells, text bytes and spans. Row queries use two
binary searches without allocating. The caller still owns the terminal,
link matching, URL policy, input, events and rendering. Keep the existing
provider available while comparing the mappings in a real terminal.

## Limits and errors

Use well-formed UTF-8. Each line has at least one nonempty row. Up to
1,048,576 cells, 8 MiB of joined text and 65,536 spans are accepted.
Coordinates, starts and lengths are unsigned 32-bit integers. A missing
continuation is an `InvalidCell` error. Spans outside the joined text
produce `SpanOutOfBounds`. Empty, overlapping or reversed spans produce
`InvalidSpan`. Row queries outside the line return an empty slice.

The command accepts one array on stdin, at most 512 requests, 16 MiB
and 16 levels of JSON nesting. It reports a bad item in place with
`ok: false`, `error: "TypeError"` and a diagnostic `message`. It
continues with the next item. Batch errors exit 2 before writing results.

## Verify the implementation

```bash
zig build test --summary all
zig build test -Doptimize=ReleaseSafe --summary all
```

Expect 11 passing tests in each mode. For the optional comparison, use
Node 24.22.2 or 26.15.1, curl and sha256sum. Run these from the checkout
after `zig build`.

```bash
bash tests/fetch.sh
bash tests/compare.sh
```

The first command downloads and verifies two TypeScript files from
each of [GUI](https://github.com/smithersai/gui/tree/35af53c3b97d54ff756e1cf6516b92172131112a/web/packages/smithers/ui/terminal-frame)
and [Smithers](https://github.com/smithersai/smithers/tree/ca6cf196374c4f0c77f6b3fdceff5bbbce9f6844/packages/smithers/ui/terminal-frame).
The second runs the pinned providers against a buffer double. Expect
1,024 wrapped lines and 1,152 ranges per producer, plus batch and error
checks. The pinned providers return the entire logical line. For
`queryRow`, the test independently selects the intersecting ranges.
This test runs offline after fetching and does not launch a browser.

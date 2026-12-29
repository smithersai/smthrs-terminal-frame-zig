// Compare the real workspace providers against the compiled terminal-frame command.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";

const command = "../zig-out/bin/terminal-frame";
const invoke = (input) => {
  const result = spawnSync(command, [], { input, encoding: "utf8", maxBuffer: 16 * 1024 * 1024 });
  if (result.error) throw result.error;
  return result;
};
const batch = (items) => {
  const { status, stdout, stderr } = invoke(JSON.stringify(items));
  assert.equal(status, 0, stderr);
  return JSON.parse(stdout);
};

// Only the two functions under test come from frame.ts. Pass a buffer double
// instead of starting a renderer. The exact inputs are pinned in sources.sha256.
async function provider(name) {
  const src = readFileSync(`reference/${name}/frame.ts`, "utf8");
  function region(begin, end) {
    const start = src.indexOf(begin);
    const stop = src.indexOf(end, start);
    assert(start >= 0 && start === src.lastIndexOf(begin) && stop > start);
    return src.slice(start, stop + end.length);
  }
  const body = [
    'import { linksIn } from "./protocol.ts";',
    "export function mount(term) {",
    "const follow = undefined, preview = undefined, leave = undefined;",
    region("    const wrappedLine = ", "\n    };"),
    region("    term.registerLinkProvider({", "\n    });"),
    "return (y) => { const { text } = wrappedLine(y); return { text, spans: linksIn(text).map(({ start, url }) => ({ start, length: url.length })) }; };",
    "}",
  ];
  writeFileSync(`reference/${name}/provider.mts`, body.join("\n"));
  return (await import(`./reference/${name}/provider.mts`)).mount;
}

const cell = (chars, width = 1) => ({ chars, width });
const empty = cell("");
function wrap(groups, columns) {
  const rows = [[]];
  const pad = () => {
    const row = rows.at(-1);
    while (row.length < columns) row.push(empty);
  };
  for (const group of groups) {
    const values = typeof group === "string" ? Array.from(group, c => cell(c)) : [group];
    for (const value of values) {
      if (rows.at(-1).length + value.width > columns) {
        pad();
        rows.push([]);
      }
      rows.at(-1).push(value);
      if (value.width === 2) rows.at(-1).push(cell("", 0));
    }
  }
  pad();
  return rows;
}

function bufferLine(row, index) {
  const cells = row.map(({ chars, width }) => ({ getWidth: () => width, getChars: () => chars }));
  return {
    length: row.length,
    isWrapped: index !== 0,
    getCell: (x) => cells[x],
    translateToString(trim, start, end) {
      if (trim) while (end > start && row[end - 1].width === 1 && row[end - 1].chars === "") end--;
      return row.slice(start, end).map(({ width, chars }) => width === 0 ? "" : chars || " ").join("");
    },
  };
}

function sample(mount, rows, firstRow, offset) {
  const lines = rows.map(bufferLine);
  let provider;
  const read = mount({
    buffer: { active: { getLine: index => lines[index - firstRow + 1] } },
    registerLinkProvider: value => { provider = value; },
  });
  const y = firstRow + offset % lines.length;
  const { text, spans } = read(y);
  let ranges;
  provider.provideLinks(y, links => {
    ranges = (links ?? []).map(link => link.range);
  });
  assert.equal(ranges.length, spans.length);
  return { input: { firstRow, rows, spans }, output: { ok: true, text, ranges } };
}

const prefixes = [
  [], ["a "], [cell("猫", 2), " "], [cell("é"), cell("e\u0301"), " "],
  [cell("🚀", 2), " "], [cell("👩‍💻", 2), " "], [cell(""), " "], ["   "],
];
const bodies = [
  ["https://example.org"], ["http://a.test https://b.test/x"],
  ["(https://a.test/wiki/Foo_(a))."], ["https://example.org/", cell("猫", 2), "/a"],
  ["https://a.test/", cell("e\u0301")], ["https://a.test/", cell("🚀", 2)],
  ["No link   "], ["https://a.test/", cell("👩‍💻", 2), " https://b.test/"],
];
for (const name of ["gui", "smithers"]) {
  const mount = await provider(name);
  const items = [];
  for (const columns of [2, 3, 4, 5, 7, 8, 10, 12, 13, 16, 23, 31, 40, 80, 81, 120]) {
    for (const prefix of prefixes) {
      for (const body of bodies) {
        const rows = wrap([...prefix, ...body], columns);
        const index = items.length;
        items.push(sample(mount, rows, 1 + index % 17, index));
      }
    }
  }
  assert.equal(items.length, 1024);
  const count = items.reduce((total, item) => total + item.output.ranges.length, 0);
  assert.equal(count, 1152);
  for (let i = 0; i < items.length; i += 64) {
    const part = items.slice(i, i + 64);
    assert.deepEqual(batch(part.map(x => x.input)), part.map(x => x.output));
    const queries = part.map(({ input }, n) => ({ ...input, queryRow: input.firstRow + n % input.rows.length }));
    const selected = part.map(({ output }, n) => ({
      ...output,
      ranges: output.ranges.filter(({ start, end }) => start.y <= queries[n].queryRow && end.y >= queries[n].queryRow),
    }));
    assert.deepEqual(batch(queries), selected);
  }
  console.log(`PASS ${name} ${items.length} wrapped lines and ${count} link ranges`);
}

const one = { firstRow: 1, rows: [[cell("x")]], spans: [] };
const good = { ok: true, text: "x", ranges: [] };
const errors = [
  [{ ...one, firstRow: "1" }, "InvalidType"],
  [{ ...one, rows: [[cell([97])]] }, "InvalidType"],
  [{ ...one, queryRow: 0 }, "InvalidRow"],
  [{ ...one, rows: [[]] }, "InvalidRow"],
  [{ ...one, rows: [[cell("", 0)]] }, "InvalidCell"],
  [{ ...one, spans: [{ start: 1, length: 1 }] }, "SpanOutOfBounds"],
  [{ ...one, spans: [{ start: 0, length: 0 }] }, "InvalidSpan"],
];
for (const [value, message] of errors) {
  assert.deepEqual(batch([one, value, one]), [good, { ok: false, error: "TypeError", message }, good]);
}
assert.deepEqual(batch([]), []);
assert.deepEqual(batch(Array(512).fill(one)), Array(512).fill(good));
for (const input of ["[", "{}", "[[[".repeat(7) + "]]]".repeat(7), JSON.stringify(Array(513).fill(one))]) {
  const result = invoke(input);
  assert.equal(result.status, 2);
  assert.equal(result.stdout, "");
  assert(result.stderr.trim().length > 0);
}
assert.deepEqual(batch([one]), [good]);
console.log("PASS per-item diagnostics, batch limits, malformed input and recovery");

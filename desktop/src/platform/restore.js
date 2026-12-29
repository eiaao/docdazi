// As restore.rs, for the stand-in (memory.js), whose texts have `\n` only: what a file holds after a place went back,
// and the rows of a table that can go back one by one. Both pass tests/restore-cases.json.

const withoutMark = (text) => text.replace(/^\ufeff/, '');

/** `now` with the lines of `change` as they were in `old`. */
export function placeBack(old, now, { start, end, oldStart, oldEnd }) {
  const lines = withoutMark(now).split('\n');
  lines.splice(start, end - start, ...old.split('\n').slice(oldStart, oldEnd));
  return (now.startsWith('\ufeff') ? '\ufeff' : '') + lines.join('\n');
}

export const allBack = (old, now) => (now.startsWith('\ufeff') ? '\ufeff' : '') + old;

/** The records of a CSV; null when a quote is never closed. */
function records(text, separator) {
  if (text.includes('\r')) return null;
  const out = [];
  let record = { line: 0, first: '', blank: true };
  let [line, empty, quoted, column] = [0, true, false, 0];
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (c === '\n') line++;
    if (quoted && c === '"' && text[i + 1] !== '"') { quoted = false; continue; }
    if (quoted && c === '"') i++;
    else if (!quoted) {
      if (c === '"' && empty) { quoted = true; continue; }
      if (c === separator) { column++; empty = true; record.blank = false; continue; }
      if (c === '\n') { out.push(record); record = { line, first: '', blank: true }; column = 0; empty = true; continue; }
    }
    empty = record.blank = false;
    if (!column) record.first += c;
  }
  out.push(record);
  return quoted ? null : out;
}

const linesAsRecords = (lines, from) => lines.map((line, i) => ({ line: from + i, first: /^\|?((?:\\.|[^|\\])*)/s.exec(line.trim())[1].trim(), blank: !line.trim() }));

function pair(old, oldEnd, now, nowEnd, at) {
  const rowsOf = (list, end) => list.map((record, i) => ({ ...record, end: list[i + 1]?.line ?? end })).filter(({ blank }) => !blank);
  const [was, is] = [rowsOf(old, oldEnd), rowsOf(now, nowEnd)];
  const named = (list) => Map.groupBy(list.keys(), (i) => list[i].first);
  const [inOld, inNow] = [named(was), named(is)];
  let pairs = [];
  is.forEach(({ first }, i) => {
    const from = inOld.get(first) ?? [];
    if (from.length === 1 && inNow.get(first).length === 1 && (!pairs.length || pairs.at(-1)[0] < from[0])) pairs.push([from[0], i]);
  });
  if (!pairs.length && was.length === is.length) pairs = is.map((_, i) => [i, i]);
  const rows = [];
  let [a, b] = [0, 0];
  for (const [x, y] of [...pairs, [was.length, is.length]]) {
    const before = a > 0 ? was[a - 1].end : x > 0 ? was[0].line : at[0];
    for (const { line, end } of is.slice(b, y)) rows.push({ start: line, end, oldStart: before, oldEnd: before });
    if (a < x) {
      const start = is[y]?.line ?? is[y - 1]?.end ?? at[1];
      rows.push({ start, end: start, oldStart: was[a].line, oldEnd: was[x - 1].end });
    }
    if (was[x] && is[y]) rows.push({ start: is[y].line, end: is[y].end, oldStart: was[x].line, oldEnd: was[x].end });
    [a, b] = [x + 1, y + 1];
  }
  return rows;
}

/** For each change its rows, none when it is simply the place itself. `edges`: every stretch that differs, with its blank lines. */
export function rowsOf(old, now, changes, edges, separator) {
  const [oldLines, nowLines] = [old.split('\n'), now.split('\n')];
  if (!separator) {
    const piped = (lines) => !lines.length || lines.some((line) => line.includes('|'));
    return changes.map(({ start, end, oldStart, oldEnd }) => {
      const [was, is] = [oldLines.slice(oldStart, oldEnd), nowLines.slice(start, end)];
      if (!is.length || Math.max(was.length, is.length) < 2 || !piped(was) || !piped(is)) return [];
      return pair(linesAsRecords(was, oldStart), oldEnd, linesAsRecords(is, start), end, [oldStart, start]);
    });
  }
  const [was, is] = [records(old, separator), records(now, separator)];
  if (!was || !is) return changes.map(() => []);
  const [beginsOld, beginsNow] = [[was, oldLines], [is, nowLines]].map(([list, { length }]) => { const begins = new Set(list.map(({ line }) => line)).add(length); return (line) => begins.has(line); });
  return changes.map((change) => {
    const own = edges.findIndex((e) => covers(e, change));
    let [first, last] = [own, own];
    const wide = { ...edges[own] };
    while (!beginsNow(wide.start) || !beginsOld(wide.oldStart)) {
      const before = edges[first - 1];
      if (before && (before.end === wide.start || before.oldEnd === wide.oldStart)) { first--; wide.start = before.start; wide.oldStart = before.oldStart; } else { wide.start--; wide.oldStart--; }
    }
    while (!beginsNow(wide.end) || !beginsOld(wide.oldEnd)) {
      const next = edges[last + 1];
      if (next && (next.start === wide.end || next.oldStart === wide.oldEnd)) { last++; wide.end = next.end; wide.oldEnd = next.oldEnd; } else { wide.end++; wide.oldEnd++; }
    }
    const within = (list, start, end) => list.filter(({ line }) => line >= start && line < end);
    const rows = pair(within(was, wide.oldStart, wide.oldEnd), wide.oldEnd, within(is, wide.start, wide.end), wide.end, [wide.oldStart, wide.start])
      .filter((r) => oldLines.slice(r.oldStart, r.oldEnd).join('\n') !== nowLines.slice(r.start, r.end).join('\n'));
    const same = ['start', 'end', 'oldStart', 'oldEnd'].every((key) => wide[key] === edges[own][key]);
    return rows.length < 2 && same ? [] : rows;
  });
}

export const covers = (edge, change) => edge.start <= change.start && change.end <= edge.end && edge.oldStart <= change.oldStart && change.oldEnd <= edge.oldEnd;

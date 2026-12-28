// Which files are shown and found, as filter.rs: the stand-in's half of memory.js. Both are held to
// tests/filter-cases.json, and both take the types from the same file.

import types from '../../src-tauri/src/file_types.json';

const isMark = (letter) => /^\p{M}$/u.test(letter);

/** The text to match in, and per UTF-16 unit the part of the original it stands for. */
function textOf(original, loose) {
  const letters = [];
  let at = 0;
  for (const letter of original) {
    const [start, end] = [at, at + letter.length];
    at = end;
    for (const part of letter.normalize('NFD')) {
      const last = letters.at(-1);
      const mark = isMark(part);
      const whole = last && (last.letter + part).normalize('NFC');
      if (last && mark && loose) last.end = end;
      else if (last && [...whole].length === 1) Object.assign(last, { letter: whole, end });
      else letters.push({ letter: part, start, end });
    }
  }
  let text = '';
  const source = [];
  for (const { letter, start, end } of letters) {
    const made = loose ? letter.replace('ς', 'σ').toLowerCase() : letter;
    text += made;
    for (let i = 0; i < made.length; i++) source.push([start, end]);
  }
  return { text, original: (start, end) => (start === end ? null : [source[start][0], source[end - 1][1]]) };
}

const loosely = (text) => textOf(text, true).text;

/** Null when it cannot be read; what the regex crate does not have counts as that. */
function expression(text, flags = 'giu') {
  if (/\(\?<?[=!]|\\[1-9]|\\k</.test(text)) return null;
  try { return new RegExp(text.normalize('NFC'), flags); } catch { return null; }
}

const wildcard = (pattern) => pattern.replace(/\*\*\/|\*\*|\*|\?|[\\^$.+()[\]{}|/]/g, (found) => ({ '**/': '(?:.*?/)?', '**': '.*?', '*': '[^/]*?', '?': '[^/]' }[found] ?? `\\${found}`));

const matchAt = (pattern, text, from = 0) => {
  pattern.lastIndex = from;
  const found = pattern.exec(text);
  return found && [found.index, found.index + found[0].length];
};

function typeOf(name, extension) {
  const having = (test) => Object.entries(types).find(([, members]) => test(members))?.[0];
  return having(({ extensions }) => extensions.includes(extension)) ?? having(({ names }) => names.includes(name)) ?? having(({ prefixes }) => prefixes.some((prefix) => name.startsWith(prefix))) ?? null;
}

export function listOf(paths) {
  return paths.map((path) => {
    const nameAt = path.lastIndexOf('/') + 1;
    const name = path.slice(nameAt).toLowerCase();
    const extension = /.\.([^.]*)$/.exec(name)?.[1] ?? '';
    const loose = textOf(path, true);
    return { path, nameAt, extension, type: typeOf(name, extension), loose, looseNameAt: loose.text.lastIndexOf('/') + 1, exact: textOf(path, false) };
  });
}

function patternOf(typed) {
  let text = loosely(typed).replaceAll('\\', '/');
  if (!/[*?/]/.test(text)) return ({ loose, looseNameAt }) => loose.text.slice(looseNameAt).includes(text);
  if (text.endsWith('/')) text += '**';
  const whole = (pattern) => new RegExp(`^(?:${wildcard(pattern)})$`, 'isu');
  if (!text.includes('/')) { const pattern = whole(text); return ({ loose, looseNameAt }) => pattern.test(loose.text.slice(looseNameAt)); }
  const pattern = whole(text.replace(/^\/+/, ''));
  return ({ loose }) => pattern.test(loose.text);
}

function ruleOf(typed, regex) {
  const text = typed.trim();
  if (regex && text) {
    const pattern = expression(text);
    return pattern && ((file) => !!matchAt(pattern, file.exact.text));
  }
  const wanted = [];
  const unwanted = [];
  for (const part of text.split(/[,，]/).map((item) => item.trim())) {
    const not = /^[!！]/.test(part);
    const pattern = not ? part.slice(1).trim() : part;
    if (pattern) (not ? unwanted : wanted).push(patternOf(pattern));
  }
  return (file) => (!wanted.length || wanted.some((fits) => fits(file))) && !unwanted.some((fits) => fits(file));
}

/** The places in the list; null when the rule cannot be read. */
export function shownOf(list, { types: chosen, extensions, rule, regex, hidden }) {
  const fits = ruleOf(rule, regex);
  const every = !chosen.length && !extensions.length;
  return fits && list.flatMap((file, at) => ((every || chosen.includes(file.type) || extensions.includes(file.extension))
    && !hidden.some((folder) => file.path.startsWith(`${folder}/`)) && fits(file) ? [at] : []));
}

export function countsOf(list, filters) {
  const extensions = new Map();
  for (const { extension } of list) if (extension) extensions.set(extension, (extensions.get(extension) ?? 0) + 1);
  return {
    types: Object.keys(types).map((type) => [type, list.filter((file) => file.type === type).length]),
    extensions: [...extensions].sort(([a, m], [b, n]) => n - m || (a < b ? -1 : 1)),
    filters: filters.map((filter) => shownOf(list, filter)?.length ?? null),
  };
}

function wordOf(word) {
  if (!/[*?]/.test(word)) return (text) => { const at = text.indexOf(word); return at < 0 ? null : [at, at + word.length]; };
  const pattern = new RegExp(wildcard(word), 'gisu');
  const letters = (text, [start, end]) => [...text.slice(start, end)].length;
  return (text) => {
    let best = matchAt(pattern, text);
    for (let next = best; next; next = matchAt(pattern, text, next[0] + String.fromCodePoint(text.codePointAt(next[0])).length)) if (letters(text, next) < letters(text, best)) best = next;
    return best;
  };
}

function finderOf(query, regex) {
  if (regex) {
    const pattern = expression(query.trim());
    return pattern && (({ exact }) => {
      const inName = matchAt(pattern, exact.text, exact.text.lastIndexOf('/') + 1);
      const found = inName ?? matchAt(pattern, exact.text);
      return found && { inName: !!inName, length: 0, parts: [exact.original(...found)].filter(Boolean) };
    });
  }
  const words = loosely(query).replaceAll('\\', '/').split(/\s+/).map((word) => word.replace(/^\*+|\*+$/g, '')).filter(Boolean).map(wordOf);
  return ({ loose, looseNameAt }) => {
    const result = { inName: true, length: 0, parts: [] };
    for (const word of words) {
      let found = word(loose.text.slice(looseNameAt))?.map((at) => at + looseNameAt);
      if (!found) { result.inName = false; found = word(loose.text); }
      if (!found) return null;
      result.length += [...loose.text.slice(...found)].length;
      result.parts.push(loose.original(...found));
    }
    return result;
  };
}

function hitOf(at, { nameAt }, parts) {
  const whole = [];
  for (const [start, end] of parts.sort((a, b) => a[0] - b[0] || a[1] - b[1])) {
    if (whole.length && start <= whole.at(-1)[1]) whole.at(-1)[1] = Math.max(whole.at(-1)[1], end);
    else whole.push([start, end]);
  }
  const within = (from, to) => whole.map(([start, end]) => [Math.max(start, from), Math.min(end, to)]).filter(([start, end]) => start < end).flatMap(([start, end]) => [start - from, end - start]);
  return [at, within(nameAt, Infinity), within(0, Math.max(0, nameAt - 1))];
}

export function findIn(list, filter, query, regex) {
  const shown = shownOf(list, filter);
  if (!shown) return { wrong: 'rule' };
  const find = finderOf(query, regex);
  if (!find) return { wrong: 'query' };
  const names = [];
  const paths = [];
  for (const at of shown) {
    const found = find(list[at]);
    if (found) (found.inName ? names : paths).push({ length: found.length, hit: hitOf(at, list[at], found.parts) });
  }
  return { hits: [...names.sort((a, b) => a.length - b.length), ...paths].map(({ hit }) => hit) };
}

// Two versions of a file on one page, for Git history: the new one as the app draws it, with what is new marked and
// what was there before struck through in its place. The page is only looked at. Everything `step` goes to has the class `hit`.

import { diffArrays } from 'diff';
import { renderDiagrams } from '../render.js';
import { t } from '../i18n.svelte.js';
import { earlierMarkdown, pairRows, wordPairs, wordsIn } from './changesOnPage.js';
import { delimitedRows } from './fileTypes.js';
import { groupsOf, oldLines } from './lineChanges.svelte.js';
import { resolveImages } from './page.js';
import { Page } from './parts.js';

/** Two blocks with less in common than this are not one that changed. */
const ALIKE = 0.34;
/** With more blocks in one place, none are looked for on the other side. */
const MOST_BLOCKS = 60;
/** Lines that stayed are put on the page in pieces of this many. */
const LINES = 200;

const element = (tag, className = '', text = '') => { const node = Object.assign(document.createElement(tag), { textContent: text }); if (className) node.className = className; return node; };
const separators = { csv: ',', tsv: '\t' };

export const isTable = (kind) => kind in separators;

/** The changes of two texts, also where hardly anything stayed: then all is one place. */
function placesOf({ old, new: now, changes, rewritten }) {
  return rewritten ? [{ start: 0, end: now.split('\n').length, oldStart: 0, oldEnd: old.split('\n').length }] : changes;
}

export class VersionsOnPage {
  #article;
  #reader;
  #wb;
  /** A page of Markdown (parts.js), or null. */
  #page = null;
  /** The element `step` went to last. */
  #at = null;
  #bringing = 0;

  constructor(article, reader, workbench) {
    this.#article = article;
    this.#reader = reader;
    this.#wb = workbench;
  }

  /** `versions` is the answer of `git_file`; `state` that of the file; `path` where the file would be, for its images. */
  show({ versions, state, kind, path, dark }, source) {
    this.clear();
    const { old, new: now } = versions;
    if (!source && isTable(kind)) this.#drawTable(old, now, separators[kind], state);
    else if (!source && kind === 'markdown') this.#drawPage(versions, state, path, dark);
    else this.#drawLines(versions);
    this.#reader.scrollTop = 0;
  }

  clear() {
    this.#page?.pause();
    this.#page = null;
    this.#at = null;
    this.#bringing++;
    this.#article.classList.remove('long');
    this.#article.replaceChildren();
  }

  /** After scrolling or another size: what comes near the screen is drawn. */
  drawNear() { this.#page?.drawNear(); }

  /** To the next place, or the one before; around the ends. */
  step(by) {
    this.#page?.finish();
    const hits = [...this.#article.querySelectorAll('.hit')];
    if (!hits.length) return;
    this.#at?.classList.remove('current');
    const before = hits.indexOf(this.#at);
    this.#at = hits[before < 0 ? (by > 0 ? 0 : hits.length - 1) : (before + by + hits.length) % hits.length];
    this.#at.classList.add('current');
    this.#bring(this.#at);
  }

  /** The far parts of a long page have a guessed height until they are near the screen: what comes into view moves it, for a few frames. */
  #bring(node) {
    const turn = ++this.#bringing;
    let frames = 6;
    const scroll = () => {
      if (turn !== this.#bringing) return;
      this.#reader.scrollTop += node.getBoundingClientRect().top - this.#reader.getBoundingClientRect().top - Math.min(150, this.#reader.clientHeight / 3);
      if (--frames) requestAnimationFrame(scroll);
    };
    scroll();
  }

  // ---------------------------------------------------------------- lines

  #drawLines(versions) {
    this.#article.append(diffLines(versions.old, versions.new, placesOf(versions)));
  }

  // ---------------------------------------------------------------- Markdown

  #drawPage(versions, state, path, dark) {
    const gone = state === 'deleted';
    const text = gone ? versions.old : versions.new;
    const changes = placesOf(versions);
    const old = versions.old.split('\n');
    const page = new Page(this.#article, this.#reader, {
      drawn: (box) => {
        const part = page.parts.find((one) => one.element === box);
        if (gone) for (const node of box.children) node.classList.add('taken', 'hit');
        else this.#drawPart(page, part, changes, old);
        for (const input of box.querySelectorAll('input')) input.disabled = true;
        this.#wb.act(resolveImages(box, path, this.#wb));
        this.#wb.act(renderDiagrams(box, dark));
      },
      learned: () => {},
    });
    this.#page = page;
    page.show(text, { allowRemote: false, canRun: false, base: null }, false);
    page.drawNear();
  }

  #drawPart(page, part, all, old) {
    const { from, to } = page.linesOf(part);
    const first = all.findIndex((change) => change.end > from || change.start >= from);
    if (first < 0) return;
    let last = first;
    while (last < all.length && all[last].start < to) last++;
    const own = all.slice(first, last);
    const spans = part.blocks.flatMap((block) => block.spans).filter((span) => span.end > span.start).sort((a, b) => a.start - b.start);
    for (const { kind, places, before, first: from1, last: to1 } of groupsOf(own, spans)) {
      const [change] = places.map((place) => own[place]);
      if (kind === 'deleted' || kind === 'hidden') {
        // Before what comes next, or the list it is the first of.
        let anchor = spans[before] && outer(spans[before].node);
        while (anchor && anchor.parentNode !== part.element && !anchor.previousElementSibling) anchor = anchor.parentNode;
        const parent = anchor?.parentNode ?? part.element;
        const nodes = kind === 'hidden' ? [element('p', 'unseen hit', t('Aquí cambió algo que no se ve en la página.'))] : leavesOf(old.slice(change.oldStart, change.oldEnd)).map(({ node }) => taken(node));
        for (const node of nodes) putBefore(node, anchor ?? null, parent);
        continue;
      }
      const blocks = spans.slice(from1, to1);
      // The rest of a change that began in the part above: what it was is shown there.
      if (kind === 'added' || change.start < from) { for (const { node } of blocks) outer(node).classList.add('fresh', 'hit'); continue; }
      const lines = oldLines(own, places, blocks[0].start, blocks.at(-1).end);
      this.#compareBlocks(leavesOf(old.slice(lines.start, lines.end)), blocks);
    }
  }

  /** Blocks that were in one place, against those there now: each with the one most like it, in their order. */
  #compareBlocks(old, now) {
    const like = (a, b) => (old.length * now.length > MOST_BLOCKS ** 2 ? 0 : a.node.localName === b.node.localName || (old.length === 1 && now.length === 1) ? compareWords(a, b).same : 0);
    let at = 0;
    for (const was of old) {
      let to = at;
      while (to < now.length && like(was, now[to]) <= ALIKE) to++;
      if (to === now.length) {
        const next = now[at] ? outer(now[at].node) : null;
        const last = outer(now.at(-1).node);
        putBefore(taken(was.node), next ?? last.nextSibling, (next ?? last).parentNode);
        continue;
      }
      for (const { node } of now.slice(at, to)) outer(node).classList.add('fresh', 'hit');
      changeBlock(was, now[to]);
      at = to + 1;
    }
    for (const { node } of now.slice(at)) outer(node).classList.add('fresh', 'hit');
  }

  // ---------------------------------------------------------------- CSV

  #drawTable(old, now, separator, state) {
    const rows = (text) => (text.trim() ? delimitedRows(text, separator).map(({ cells }) => cells) : []);
    const [before, after] = [rows(old), rows(now)];
    const table = element('table');
    // Without a side all of the other is new, or gone.
    for (const row of after.length ? after : before) {
      const line = element('tr');
      line.append(...row.map((cell) => element(table.rows.length ? 'td' : 'th', '', cell)));
      table.append(line);
    }
    if (!before.length || !after.length) for (const row of table.rows) row.classList.add(state === 'deleted' ? 'taken' : 'fresh', 'hit');
    else compareRows(before, table);
    const box = element('div', 'table-wrap');
    box.append(table);
    this.#article.append(box);
  }
}

// ---------------------------------------------------------------- blocks

/** A table scrolls in a box of its own. */
const outer = (node) => node.closest('.table-wrap') ?? node;

const rangeOf = ({ node, inner }) => {
  const range = document.createRange();
  range.selectNodeContents(node);
  if (inner) range.setEndBefore(inner);
  return range;
};

/** Earlier Markdown as the blocks it is made of, `{ node, inner }`: of a list its items. */
function leavesOf(lines) {
  const items = (list) => [...list.children].flatMap((node) => {
    const inner = node.querySelector('ul, ol');
    return [{ node, inner }, ...(inner ? items(inner) : [])];
  });
  const leaves = [...earlierMarkdown(lines).children].flatMap((node) => (node.matches('ul, ol') ? items(node) : [{ node, inner: null }]));
  // An item has only its own text: those inside it come after it.
  for (const leaf of leaves) if (leaf.inner) { leaf.inner.remove(); leaf.inner = null; }
  return leaves;
}

/** A block that is no longer there. */
function taken(node) {
  node.classList.add('taken', 'hit');
  return node;
}

/** An item stays one: in the list it goes into, or in one of its own. */
function putBefore(node, next, parent) {
  if (node.localName === 'li' && !parent.matches('ul, ol')) {
    const before = next ? next.previousSibling : parent.lastChild;
    let list = before?.classList?.contains('taken-items') ? before : null;
    if (!list) { list = element('ul', 'taken-items'); parent.insertBefore(list, next); }
    list.append(node);
  } else parent.insertBefore(node, next);
}

/** `{ words, before, pairs, same }`: which words are others, and how much of both is the same. */
function compareWords(old, now) {
  const [before, words] = [wordsIn([rangeOf(old)]), wordsIn([rangeOf(now)])];
  const pairs = wordPairs(before.map(({ text }) => text), words.map(({ text }) => text));
  if (!pairs) return { same: 0 };
  const others = (side) => pairs.reduce((sum, { [side]: [from, to] }) => sum + to - from, 0);
  const stayed = before.length - others('old');
  return { before, words, pairs, same: stayed / Math.max(1, stayed + others('old') + others('now')) };
}

function changeBlock(old, now) {
  const [table, before] = [now.node, old.node.querySelector('table')];
  if (table.localName === 'table' && before) { compareRows([...before.rows].map(cellsOf), table); return; }
  const [code, was] = [now.node.querySelector(':scope > pre > code'), old.node.querySelector(':scope > pre > code')];
  if (now.node.matches('.codeblock') && code && was) {
    const [from, to] = [was.textContent, code.textContent].map((text) => text.replace(/\n$/, ''));
    code.replaceChildren(diffLines(from, to, changesIn(from, to)));
    return;
  }
  const { before: gone, words, pairs } = compareWords(old, now);
  // Another box ticked, another address behind the same words: both stand there whole.
  if (!pairs?.length) {
    putBefore(taken(old.node), outer(now.node), outer(now.node).parentNode);
    outer(now.node).classList.add('fresh', 'hit');
    return;
  }
  now.node.classList.add('hit');
  // From the end: what is put in does not move the places still to come.
  for (const { old: [from, to], now: [start, end] } of pairs.toReversed()) {
    const text = gone.slice(from, to).map((word) => word.text).join('');
    for (const place of piecesOf(words.slice(start, end)).reverse()) {
      const range = document.createRange();
      range.setStart(place.node, place.start);
      range.setEnd(place.node, place.end);
      range.surroundContents(element('ins'));
    }
    if (!text.trim()) continue;
    const mark = element('del', '', text);
    const next = words.slice(start).find(({ node }) => node);
    const last = words.slice(0, start).findLast(({ node }) => node);
    if (!next && !last) { now.node.append(mark); continue; }
    const point = document.createRange();
    if (next) point.setStart(next.node, next.start); else point.setStart(last.node, last.end);
    point.insertNode(mark);
  }
}

/** Words side by side in one text, together. */
function piecesOf(words) {
  const pieces = [];
  for (const { node, start, end } of words) {
    if (!node) continue;
    if (pieces.at(-1)?.node === node) pieces.at(-1).end = end; else pieces.push({ node, start, end });
  }
  return pieces.filter(({ node, start, end }) => node.data.slice(start, end).trim());
}

// ---------------------------------------------------------------- lines

function changesIn(old, now) {
  const changes = [];
  let [a, c, joined] = [0, 0, false];
  for (const { added, removed, value } of diffArrays(old.split('\n'), now.split('\n'), { timeout: 200 }) ?? [{ removed: true, value: old.split('\n') }, { added: true, value: now.split('\n') }]) {
    if (!added && !removed) { a += value.length; c += value.length; joined = false; continue; }
    if (!joined) changes.push({ start: c, end: c, oldStart: a, oldEnd: a });
    joined = true;
    if (removed) changes.at(-1).oldEnd = a += value.length; else changes.at(-1).end = c += value.length;
  }
  return changes;
}

/** A text line by line: at every place the lines that were there, then those that are. */
function diffLines(old, now, changes) {
  const [before, after] = [old.split('\n'), now.split('\n')];
  const box = element('div', 'version-lines');
  const same = (from, to) => {
    for (let at = from; at < to; at += LINES) {
      const lines = after.slice(at, Math.min(to, at + LINES));
      const piece = element('div', 'same', lines.join('\n'));
      piece.style.setProperty('--lines', lines.length);
      box.append(piece);
    }
  };
  let at = 0;
  for (const { start, end, oldStart, oldEnd } of changes) {
    same(at, start);
    const lines = [...before.slice(oldStart, oldEnd).map((text) => element('div', 'taken', text)), ...after.slice(start, end).map((text) => element('div', 'fresh', text))];
    lines[0].classList.add('hit');
    box.append(...lines);
    at = end;
  }
  // The end of the last line is not a line.
  same(at, after.at(-1) === '' ? after.length - 1 : after.length);
  return box;
}

// ---------------------------------------------------------------- tables

const cellsOf = (row) => [...row.cells].map((cell) => cell.textContent);

/** Which column of the old table each of the new one was: by name, and where the names are others by place. */
function pairColumns(old, now) {
  const left = new Set(old.keys());
  const columns = now.map((name) => { const at = [...left].find((i) => old[i] === name); left.delete(at); return at; });
  if (old.length === now.length) columns.forEach((at, i) => { if (at === undefined && left.delete(i)) columns[i] = i; });
  return { columns, gone: [...left] };
}

/** Marks in `table` what differs from the rows it had. Columns and rows that went are put back, struck through. */
function compareRows(old, table) {
  const rows = [...table.rows];
  const now = rows.map(cellsOf);
  const { columns, gone } = pairColumns(old[0], now[0]);
  const keys = (list, cell) => list.map((row) => columns.map((at, i) => (at === undefined ? '' : cell(row, at, i) ?? '')).join('\0'));
  const parts = diffArrays(keys(old, (row, at) => row[at]), keys(now, (row, _, i) => row[i]), { timeout: 500 }) ?? [{ removed: true, value: old }, { added: true, value: now }];
  /** `[old, now]`: rows that are the same one; and before which row now those stood that went. */
  const pairs = [[0, 0]];
  const cuts = [];
  let [a, b] = [0, 0];
  let place = null;
  const settle = () => {
    if (!place) return;
    // The head is always the head.
    const [from, start] = [Math.max(1, place.old), Math.max(1, place.now)];
    const found = pairRows(old.slice(from, a), now.slice(start, b)).map(([i, j]) => [i + from, j + start]);
    pairs.push(...found);
    const kept = new Set(found.map(([i]) => i));
    for (let i = from; i < a; i++) if (!kept.has(i)) cuts.push({ row: old[i], before: found.find(([other]) => other > i)?.[1] ?? b });
    place = null;
  };
  for (const { added, removed, value } of parts) {
    if (added || removed) { place ??= { old: a, now: b }; if (removed) a += value.length; else b += value.length; continue; }
    settle();
    for (const _ of value) { if (a) pairs.push([a, b]); a++; b++; }
  }
  settle();

  const was = new Map(pairs.map(([i, j]) => [j, old[i]]));
  rows.forEach((row, i) => {
    const before = was.get(i);
    const cells = [...row.cells];
    if (!before) { row.classList.add('fresh', 'hit'); return; }
    cells.forEach((cell, column) => {
      const at = columns[column];
      const text = at === undefined ? undefined : before[at] ?? '';
      if (text === (now[i][column] ?? '')) return;
      cell.classList.add('hit', 'other');
      if (text === undefined) { cell.replaceChildren(wrapped('ins', [...cell.childNodes])); return; }
      if (text) cell.prepend(element('del', '', text));
    });
  });
  // Columns that went, beside the one they followed. From the end: each moves the ones after it.
  const places = columns.map((at) => at ?? null);
  for (const at of gone.toReversed()) {
    const after = columns.findLastIndex((from) => from !== undefined && from < at) + 1;
    places.splice(after, 0, at);
    rows.forEach((row, i) => { row.insertBefore(element(i ? 'td' : 'th', i ? 'taken' : 'taken hit', was.get(i)?.[at] ?? ''), row.cells[after] ?? null); });
  }
  for (const { row, before } of cuts) {
    const line = element('tr', 'taken hit');
    line.append(...places.map((at) => element('td', '', at === null ? '' : row[at] ?? '')));
    const next = rows[before];
    (next ?? rows.at(-1)).parentNode.insertBefore(line, next ?? null);
  }
}

function wrapped(tag, nodes) {
  const node = element(tag);
  node.append(...nodes);
  return node;
}

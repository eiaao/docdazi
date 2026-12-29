// What changed since a file was seen last, on the page: words in colour, the earlier text where it is
// asked for, a line where something was taken out, table cells with what they were. The bars beside the
// text are drawn by the view (view.svelte.js), from `groups`.
//
// The page itself stays as it is. Words are marked with highlights, which leave no trace in it, and
// what is put into it is taken out again by `clear`.

import { diffArrays } from 'diff';
import { renderMarkdown } from '../render.js';
import { t } from '../i18n.svelte.js';
import { delimitedRows, prettyJSON } from './fileTypes.js';
import { groupsOf, oldLines } from './lineChanges.svelte.js';

/** Texts that differ in more words than this are not compared word by word. */
const MOST_WORDS = 3_000;
/** In a file shown line by line, words are compared up to this many places; lines always have their colour. */
const MOST_PLACES = 500;

const element = (tag, className, text = '') => Object.assign(document.createElement(tag), { className, textContent: text });

// ---------------------------------------------------------------- words

const following = (node, root) => {
  while (node !== root && !node.nextSibling) node = node.parentNode;
  return node === root ? null : node.nextSibling;
};

/** The words in some ranges, spaces and Chinese characters one by one, and where each is. A formula is one word. */
export function wordsIn(ranges) {
  const words = [];
  // Line breaks between blocks are written in one place and not in another.
  const add = (word) => { if (word.text !== ' ' || words.at(-1)?.text !== ' ') words.push(word); };
  for (const range of ranges) {
    const { startContainer, startOffset, endContainer, endOffset, commonAncestorContainer: root } = range;
    let node = startContainer.nodeType === Node.TEXT_NODE ? startContainer : startContainer.childNodes[startOffset];
    while (node && range.intersectsNode(node)) {
      if (node.nodeType === Node.TEXT_NODE) {
        const from = node === startContainer ? startOffset : 0;
        const text = node.data.slice(from, node === endContainer ? endOffset : undefined);
        for (const { 0: word, index } of text.matchAll(/[\p{Script=Latin}\p{M}\p{N}_]+(?:\.\p{N}+)*|\s+|./gsu)) {
          add({ text: word.trim() || ' ', node, start: from + index, end: from + index + word.length });
        }
      } else if (node.dataset?.tex) add({ text: `$${node.dataset.tex}$` });
      else if (node.firstChild && !node.matches('.was, .gone, .diagram, .codehead, .math')) { node = node.firstChild; continue; }
      node = following(node, root);
    }
    add({ text: ' ' });
  }
  return words;
}

/** What changed, as places `{ old: [first, last), now: [first, last) }` in the words of each side; null when that takes too long. */
export function wordPairs(old, now) {
  const parts = diffArrays(old, now, { maxEditLength: MOST_WORDS, timeout: 200 });
  if (!parts) return null;
  const pairs = [];
  let [a, b, joined] = [0, 0, false];
  parts.forEach(({ added, removed, value: { length } }, i) => {
    // One or two words that stayed between two changes read better as part of them.
    const stayed = !added && !removed && (length > 2 || i === 0 || i === parts.length - 1);
    if (!stayed && !joined) pairs.push({ old: [a, a], now: [b, b] });
    joined = !stayed;
    if (!added) a += length;
    if (!removed) b += length;
    if (!stayed) { pairs.at(-1).old[1] = a; pairs.at(-1).now[1] = b; }
  });
  return pairs;
}

/** Which words of each side the other does not have, as stretches `[first, last)`. */
export function wordDiff(old, now) {
  const pairs = wordPairs(old, now);
  if (!pairs) return null;
  const side = (name) => pairs.map((pair) => pair[name]).filter(([from, to]) => to > from);
  return { old: side('old'), now: side('now') };
}

/** Highlights for the words of stretches: one per text node. */
function highlight(words, stretches) {
  const ranges = [];
  for (const [from, to] of stretches) {
    let range = null;
    for (const { node, start, end } of words.slice(from, to)) {
      if (!node) { range = null; continue; }
      if (range?.endContainer === node) range.endOffset = end;
      else ranges.push(range = { startContainer: node, startOffset: start, endContainer: node, endOffset: end });
    }
  }
  return ranges.map((range) => new StaticRange(range));
}

/** The highlights' colours. While they are there the browser works them out for every element, which a long page feels: only while something is marked. */
let colours = null;
function colour() {
  const marked = CSS.highlights.has('change-new') || CSS.highlights.has('change-old');
  if (marked === !!colours) return;
  if (marked) {
    colours = new CSSStyleSheet();
    colours.replaceSync('::highlight(change-new) { background-color: var(--ins); } ::highlight(change-old) { background-color: var(--del); text-decoration: line-through; }');
    document.adoptedStyleSheets.push(colours);
  } else {
    document.adoptedStyleSheets = document.adoptedStyleSheets.filter((sheet) => sheet !== colours);
    colours = null;
  }
}

// ---------------------------------------------------------------- the earlier text

/** Earlier Markdown lines as they read on a page, without anything that leads somewhere or counts for the page. */
export function earlierMarkdown(lines) {
  const indent = Math.min(...lines.filter((line) => line.trim()).map((line) => /^\s*/.exec(line)[0].length));
  const { fragment } = renderMarkdown(lines.map((line) => `${line.slice(indent)}\n`).join(''));
  for (const node of fragment.querySelectorAll('.codehead')) node.remove();
  for (const node of fragment.querySelectorAll('h1, h2, h3, h4, h5, h6')) { const line = element('p', 'was-heading'); line.append(...node.childNodes); node.replaceWith(line); }
  for (const node of fragment.querySelectorAll('.diagram')) { const box = element('pre', ''); box.append(element('code', '', node.dataset.source)); node.replaceWith(box); }
  for (const node of fragment.querySelectorAll('.math, .math-block')) node.replaceWith(element(node.matches('.math') ? 'code' : 'pre', '', node.dataset.tex));
  for (const node of fragment.querySelectorAll('img')) node.replaceWith(element('span', 'image-chip', node.alt || node.dataset.local || t('Imagen')));
  for (const node of fragment.querySelectorAll('input')) node.disabled = true;
  for (const node of fragment.querySelectorAll('[id], [data-line], [data-end]')) { node.removeAttribute('id'); delete node.dataset.line; delete node.dataset.end; }
  return fragment;
}

function wasBox(label, content) {
  const box = element('div', 'was');
  // Said here and not in the style sheet, where it would be asked of everything on the page.
  if (content.lastElementChild) content.lastElementChild.style.marginBottom = 0;
  box.append(element('span', 'was-label', label), content);
  return box;
}

const rangeOf = (node) => { const range = document.createRange(); range.selectNodeContents(node); return range; };

/** A place where something was taken out: a line to open it with. */
function goneLine(key, text, open) {
  const button = Object.assign(element('button', 'gone', `${text} ${open ? t('Ocultar') : t('Ver')}`), { type: 'button' });
  button.dataset.key = key;
  button.setAttribute('aria-expanded', open);
  return button;
}

// ---------------------------------------------------------------- tables

/** Rows by their first cell where that names them on both sides, in their order; otherwise one by one when as many came as went. */
export function pairRows(old, now) {
  const places = (rows) => Map.groupBy(rows.keys(), (i) => rows[i][0]);
  const [inOld, inNow] = [places(old), places(now)];
  const pairs = [];
  let from = 0;
  now.forEach((row, i) => {
    if (inNow.get(row[0]).length > 1 || inOld.get(row[0])?.length !== 1) return;
    const [at] = inOld.get(row[0]);
    if (at >= from) { pairs.push([at, i]); from = at + 1; }
  });
  if (!pairs.length && old.length === now.length) return now.map((_, i) => [i, i]);
  return pairs;
}

// ---------------------------------------------------------------- the page

export class ChangesOnPage {
  /**
   * `{ key, kind, places, part, box() }`: what a bar goes beside. `opens`: it has an earlier text to show. `units`: what
   * goes back by itself, `{ places, change, box() }`: `change` is a row of a table, or null for one of `places`.
   */
  groups = [];
  #article;
  #lines = null;
  #old = [];
  #undo = [];
  #marked = { new: [], old: [] };
  /** Groups whose words are still to be compared. */
  #unread = new Set();

  constructor(article) { this.#article = article; }

  get #changes() { return this.#lines.result.changes; }

  clear() {
    for (const undo of this.#undo.splice(0).reverse()) undo();
    for (const kind of ['new', 'old']) this.#highlight(kind, [], this.#marked[kind].splice(0));
    this.groups = [];
    this.#unread.clear();
    this.#lines = null;
  }

  /** Draws what `lines` (lineChanges.svelte.js) has for the document that is on the page. */
  draw(lines, doc, page) {
    this.clear();
    lines.offPage = false;
    if (!lines.result.changes.length) return;
    this.#lines = lines;
    this.#old = lines.result.old.split('\n');
    const { kind, text } = doc;
    if (page) { for (const part of page.parts) if (part.filled) this.drawPart(page, part); return; }
    if (kind === 'csv' || kind === 'tsv') lines.offPage = !this.#drawTable(text, kind === 'csv' ? ',' : '\t');
    else if (kind === 'svg' || kind === 'notebook' || (kind === 'code:json' && prettyJSON(text) !== text)) lines.offPage = true;
    else this.#drawLines();
  }

  /** Marks more ranges, and takes some away. Every pane shares the two highlights. */
  #highlight(kind, ranges, away = []) {
    if (!globalThis.CSS?.highlights) return;
    const name = `change-${kind}`;
    const shared = CSS.highlights.get(name) ?? new Highlight();
    for (const range of away) shared.delete(range);
    for (const range of ranges) { shared.add(range); this.#marked[kind].push(range); }
    if (shared.size) CSS.highlights.set(name, shared); else CSS.highlights.delete(name);
    // A page drawn anew loses its marks and gets them back at once.
    if (shared.size) colour(); else setTimeout(colour);
  }

  #insert(node, before, parent = before.parentNode) {
    parent.insertBefore(node, before);
    this.#undo.push(() => node.remove());
    return node;
  }

  #mark(node, className) {
    node.classList.add(className);
    this.#undo.push(() => { node.classList.remove(className); if (!node.className) node.removeAttribute('class'); });
  }

  /** Lines of the earlier text. */
  #was(start, end) { return this.#old.slice(start, end); }

  /** All of some nodes is what was before. */
  #strike(nodes) {
    const words = wordsIn(nodes.map(rangeOf));
    this.#highlight('old', highlight(words, [[0, words.length]]));
  }

  // ---------------------------------------------------------------- Markdown

  /** A part of the page (parts.js) that has just been drawn. */
  drawPart(page, part) {
    if (!this.#lines) return;
    const { from, to } = page.linesOf(part);
    const all = this.#changes;
    const first = all.findIndex((change) => change.end > from || change.start >= from);
    if (first < 0) return;
    const known = this.groups.length;
    let last = first;
    while (last < all.length && all[last].start < to) last++;
    const spans = part.blocks.filter((block) => !block.isNotes).flatMap((block) => block.spans).filter((span) => span.end > span.start).sort((a, b) => a.start - b.start);
    const notes = page.parts.flatMap(({ filled, blocks }) => (filled ? blocks.filter((block) => block.isNotes).flatMap((block) => block.spans) : [])).filter((span) => span.end > span.start);
    for (const group of groupsOf(all.slice(first, last), spans)) {
      const places = group.places.map((place) => place + first);
      if (group.kind !== 'deleted' && group.kind !== 'hidden') { this.#drawBlocks(places, group.kind, spans.slice(group.first, group.last), from); continue; }
      const [change] = places.map((place) => all[place]);
      // Footnotes are written anywhere and stand at the end.
      const note = notes.find((span) => span.start < Math.max(change.end, change.start + 1) && span.end > change.start);
      if (note) { this.#drawBlocks(places, 'modified', [note], from); continue; }
      // Before what comes next, or the list it is the first of; after the last thing on this part of the page.
      let anchor = spans[group.before] && this.#outer(spans[group.before].node);
      while (anchor && anchor.parentNode !== part.element && !anchor.previousElementSibling) anchor = anchor.parentNode;
      const parent = anchor?.parentNode ?? part.element;
      this.#drawGone(places[0], group.kind, (node) => this.#insert(node, anchor ?? null, parent));
    }
    for (const group of this.groups.slice(known)) group.part = part.element;
  }

  /** A table scrolls in a box of its own. */
  #outer(node) { return node.closest('.table-wrap') ?? node; }

  /** One line in place of what was taken out, or of a change that is not to be seen on the page. */
  #drawGone(place, kind, insert) {
    const change = this.#changes[place];
    const key = change.oldStart;
    const open = this.#lines.isOpen(key);
    const line = insert(goneLine(key, t(kind === 'hidden' ? 'Aquí cambió algo que no se ve en la página.' : 'Aquí se quitó un trozo.'), open));
    if (open) {
      const was = this.#was(change.oldStart, change.oldEnd);
      const content = kind === 'hidden' ? element('pre', '', was.join('\n')) : earlierMarkdown(was);
      const box = insert(wasBox(kind === 'hidden' ? t('Antes') : t('Quitado'), content));
      this.#strike([...box.childNodes].slice(1));
    }
    const box = () => line.getBoundingClientRect();
    this.groups.push({ key, kind, places: [place], opens: true, box, units: [{ places: [place], change: null, box }] });
  }

  #drawBlocks(places, kind, blocks, from) {
    const [first] = blocks;
    const key = this.#changes[places[0]].oldStart;
    const box = () => {
      const last = blocks.at(-1);
      return { top: this.#outer(first.node).getBoundingClientRect().top, bottom: last.inner ? last.inner.getBoundingClientRect().top : this.#outer(last.node).getBoundingClientRect().bottom };
    };
    const group = { key, kind, places, opens: false, box, units: [{ places, change: null, box }] };
    this.groups.push(group);
    // The rest of a change that began in the part above: what it was is shown there.
    if (kind === 'added' || this.#changes[places[0]].start < from) return;
    if (blocks.length === 1 && first.node.localName === 'table' && this.#drawRows(group, first)) return;
    group.opens = true;
    const { start, end } = oldLines(this.#changes, places, first.start, blocks.at(-1).end);
    const lines = this.#was(start, end);
    const shown = this.#lines.isOpen(key) ? wasBox(t('Antes'), earlierMarkdown(lines)) : null;
    if (shown) this.#insert(shown, this.#outer(first.node));
    group.words = () => {
      const old = shown ?? wasBox('', earlierMarkdown(lines));
      const own = (span) => {
        const range = rangeOf(span.node);
        if (span.inner) range.setEndBefore(span.inner);
        return range;
      };
      return [wordsIn([...old.childNodes].slice(1).map(rangeOf)), wordsIn(blocks.map(own))];
    };
    group.showsOld = !!shown;
    this.#unread.add(group);
  }

  /** Rows of a table in Markdown. False when its first two lines changed: then it is another table. */
  #drawRows(group, { node, start }) {
    const all = this.#changes;
    if (group.places.some((place) => all[place].start < start + 2)) return false;
    const rows = [...node.rows];
    const [head] = rows;
    const read = (lines) => [...renderMarkdown(`${this.#headOf(head)}\n${lines.join('\n')}`).fragment.querySelectorAll('tr')].slice(1);
    const cells = (row) => [...row.cells].map((cell) => cell.textContent);
    group.units = group.places.flatMap((place) => {
      const change = all[place];
      // The line under the names of the columns has no row.
      const rowAt = (line) => rows[line - start - 1];
      const now = Array.from({ length: change.end - change.start }, (_, i) => ({ line: change.start + i, cells: cells(rowAt(change.start + i)) }));
      const old = read(this.#was(change.oldStart, change.oldEnd)).map((row, i) => ({ line: change.oldStart + i, cells: cells(row) }));
      return this.#compareRows(place, group.key, old, now, rowAt, node.tBodies[0] ?? node);
    });
    group.opens = true;
    return true;
  }

  #headOf(row) { const { length } = row.cells; return `|${' |'.repeat(length)}\n|${' --- |'.repeat(length)}`; }

  // ---------------------------------------------------------------- CSV

  /** False when the columns are others: no row can be found again. */
  #drawTable(text, separator) {
    const rows = [...this.#article.querySelectorAll('tr')];
    const [old, now] = [delimitedRows(this.#lines.result.old, separator), delimitedRows(text, separator)];
    if (!rows.length || !old.length || old[0].cells.length !== now[0].cells.length) return false;
    /** The first row at a line or below. A long table has many places: it is not gone through for each. */
    const from = (list, start) => { let [low, high] = [0, list.length]; while (low < high) { const middle = (low + high) >> 1; if (list[middle].line < start) low = middle + 1; else high = middle; } return low; };
    /** The rows a stretch of lines belongs to: one may take several. */
    const within = (list, start, end) => {
      const [first, stop] = [Math.max(0, from(list, start + 1) - 1), from(list, end)];
      return start === end ? [stop, 0] : [first, stop - first];
    };
    const [oldAt, nowAt] = [old, now].map((list) => new Map(list.map(({ line }, i) => [line, i])));
    /** The rows of a stretch that begins with one of them. */
    const taken = (list, at, start, end) => { const rest = []; for (let i = at.get(start); list[i]?.line < end; i++) rest.push(list[i]); return rest; };
    this.#changes.forEach((change, place) => {
      const [first, count] = within(now, change.start, change.end);
      const [oldFirst, oldCount] = within(old, change.oldStart, change.oldEnd);
      const [own, was] = change.rows
        ? [change.rows.flatMap(({ start, end }) => taken(now, nowAt, start, end)), change.rows.flatMap(({ oldStart, oldEnd }) => taken(old, oldAt, oldStart, oldEnd))]
        : [now.slice(first, first + count), old.slice(oldFirst, oldFirst + oldCount)];
      // Of a long table only the beginning is on the page.
      if (own.some(({ line }) => nowAt.get(line) >= rows.length) || first > rows.length) return;
      const rowAt = (line) => rows[nowAt.get(line) ?? from(now, line)];
      const units = this.#compareRows(place, change.oldStart, was, own, rowAt, this.#article.querySelector('tbody') ?? rows[0].closest('table'));
      if (!units.length) return;
      this.groups.push({ key: change.oldStart, kind: change.kind, places: [place], opens: change.kind !== 'added', units, box: () => ({ top: units[0].box().top, bottom: units.at(-1).box().bottom }) });
    });
    return true;
  }

  /**
   * Marks what is new in the rows `now` of a place, `{ line, cells }` as `old` is, and puts in a line for rows that went.
   * Returns what goes back by itself, in the order of the page.
   */
  #compareRows(place, key, old, now, rowAt, body) {
    const open = this.#lines.isOpen(key);
    const change = this.#changes[place];
    const within = (list, start, end) => list.filter(({ line }) => line >= start && line < end);
    let parts;
    if (change.rows) parts = change.rows.map((row) => ({ row, was: within(old, row.oldStart, row.oldEnd), is: within(now, row.start, row.end) }));
    else {
      const pairs = pairRows(old.map(({ cells }) => cells), now.map(({ cells }) => cells));
      parts = now.map((row, i) => { const from = pairs.find(([, b]) => b === i); return { was: from ? [old[from[0]]] : [], is: [row] }; });
      // Rows that went, by the row that stands where they were.
      const kept = new Set(pairs.map(([a]) => a));
      const cuts = Map.groupBy(old.keys().filter((i) => !kept.has(i)), (i) => pairs.find(([a]) => a > i)?.[1] ?? now.length);
      for (const [at, cut] of [...cuts].toReversed()) parts.splice(at, 0, { was: cut.map((i) => old[i]), is: [], next: now[at]?.line ?? change.end });
    }
    const units = [];
    for (const { row: part, was, is, next = part?.start } of parts) {
      let nodes;
      if (is.length) {
        nodes = is.map(({ line, cells }, i) => { const row = rowAt(line); this.#markRow(place, row, cells, was[i]?.cells, open); return row; });
      } else nodes = this.#cutRows(key, was.map(({ cells }) => cells), rowAt(next), body, open);
      units.push({ places: [place], change: part ?? null, box: () => ({ top: nodes[0].getBoundingClientRect().top, bottom: nodes.at(-1).getBoundingClientRect().bottom }) });
    }
    return units;
  }

  /** `was`: the cells it had; none when it is new. */
  #markRow(place, row, now, was, open) {
    if (!was) { this.#mark(row, 'row-new'); return; }
    [...row.cells].forEach((cell, column) => {
      const before = was[column] ?? '';
      // Two places in one record are the same row.
      if (before === (now[column] ?? '') || cell.dataset.was !== undefined) return;
      this.#mark(cell, 'cell-changed');
      cell.dataset.was = before;
      cell.dataset.place = place;
      this.#undo.push(() => { delete cell.dataset.was; delete cell.dataset.place; });
      if (open) this.#insert(element('span', 'cell-was', `${t('Antes')}: ${before || t('vacío')}`), null, cell);
    });
  }

  /** A line for rows that went, before the row that comes next; after the last one when there is none. */
  #cutRows(key, gone, next, body, open) {
    const line = element('tr', 'row-cut');
    const cell = Object.assign(element('td', 'cut'), { colSpan: Math.max(1, ...gone.map((row) => row.length)) });
    cell.append(goneLine(key, gone.length === 1 ? t('Aquí se quitó una fila.') : t('Aquí se quitaron %d filas.', gone.length), open));
    line.append(cell);
    const lines = [line];
    if (open) for (const row of gone) { const was = element('tr', 'row-was'); was.append(...row.map((value) => element('td', '', value))); lines.push(was); }
    // Rows above the first of the body are the head's.
    const before = next?.parentNode === body || !next ? next ?? null : body.firstChild;
    for (const node of lines) this.#insert(node, before, body);
    return lines;
  }

  // ---------------------------------------------------------------- plain text and code

  /** Text nodes of the page with where each begins, and where each line does. */
  #index(root) {
    const nodes = [];
    const starts = [0];
    let length = 0;
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_ALL, (node) => (node.nodeType === Node.TEXT_NODE ? NodeFilter.FILTER_ACCEPT : node.nodeType === Node.ELEMENT_NODE && node.matches('.was, .gone') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP));
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (!node.data) continue;
      nodes.push({ node, start: length });
      for (let at = node.data.indexOf('\n'); at >= 0; at = node.data.indexOf('\n', at + 1)) starts.push(length + at + 1);
      length += node.data.length;
    }
    // A point at the end of one node and at the start of the next: `after` takes the second.
    const point = (offset, after) => {
      let [low, high] = [0, nodes.length - 1];
      while (low < high) { const middle = (low + high + 1) >> 1; if (after ? nodes[middle].start <= offset : nodes[middle].start < offset) low = middle; else high = middle - 1; }
      return [nodes[low].node, offset - nodes[low].start];
    };
    return {
      empty: !nodes.length,
      length,
      point,
      /** Where a line begins, and where the text above it ends. */
      start: (line) => starts[line] ?? length,
      end: (line) => (line < starts.length ? starts[line] - 1 : length),
      range: (from, to) => { const range = document.createRange(); range.setStart(...point(from, true)); range.setEnd(...point(to, false)); return range; },
    };
  }

  #drawLines() {
    const root = this.#article.querySelector('.plain, .codeblock code');
    let index = this.#index(root);
    if (index.empty) { this.#lines.offPage = true; return; }
    const changes = this.#changes;
    const drawn = new Map();
    // From the end, so what is put in does not move the places still to come.
    let split = false;
    for (let place = changes.length - 1; place >= 0; place--) {
      const { start, oldStart, oldEnd, kind } = changes[place];
      const open = this.#lines.isOpen(oldStart);
      if (kind === 'added' || (kind === 'modified' && !open)) continue;
      const count = oldEnd - oldStart;
      const nodes = [];
      if (kind === 'deleted') nodes.push(goneLine(oldStart, count === 1 ? t('Aquí se quitó una línea.') : t('Aquí se quitaron %d líneas.', count), open));
      if (open) { const was = wasBox('', element('span', '', this.#was(oldStart, oldEnd).join('\n'))); was.firstChild.remove(); nodes.push(was); }
      const at = document.createRange();
      const offset = index.start(start);
      at.setStart(...index.point(offset, offset < index.length));
      for (const node of nodes.reverse()) { at.insertNode(node); this.#undo.push(() => node.remove()); }
      split = true;
      drawn.set(place, nodes.reverse());
    }
    if (split) {
      // Taking them out leaves the text in more pieces than it was.
      this.#undo.unshift(() => root.normalize());
      index = this.#index(root);
    }
    changes.forEach(({ start, end, oldStart, oldEnd, kind }, place) => {
      const own = drawn.get(place);
      if (kind === 'deleted') {
        const box = () => own[0].getBoundingClientRect();
        this.groups.push({ key: oldStart, kind, places: [place], opens: true, box, units: [{ places: [place], change: null, box }] });
        if (own.length > 1) this.#strike([own[1]]);
        return;
      }
      const [from, to] = [index.start(start), index.end(end)];
      const [first, last] = [index.range(from, from + 1), index.range(to - 1, to)];
      const box = () => ({ top: first.getBoundingClientRect().top, bottom: last.getBoundingClientRect().bottom, lines: true });
      const group = { key: oldStart, kind, places: [place], opens: kind !== 'added', box, units: [{ places: [place], change: null, box }] };
      this.groups.push(group);
      if (kind === 'added' || changes.length > MOST_PLACES) return;
      const shown = own?.[0];
      group.showsOld = !!shown;
      group.words = () => [wordsIn([rangeOf(shown ?? element('div', '', this.#was(oldStart, oldEnd).join('\n')))]), wordsIn([index.range(from, to)])];
      this.#unread.add(group);
    });
  }

  // ---------------------------------------------------------------- places

  /** Compares the words of the groups for which `near` holds. */
  paint(near) {
    for (const group of this.#unread) {
      if (!near(group)) continue;
      this.#unread.delete(group);
      const [old, now] = group.words();
      const found = wordDiff(old.map(({ text }) => text), now.map(({ text }) => text));
      if (!found) continue;
      this.#highlight('new', highlight(now, found.now));
      if (group.showsOld) this.#highlight('old', highlight(old, found.old));
    }
  }

  groupOf(place) { return this.groups.find((group) => group.places.includes(place)) ?? null; }

  /** The changed cells of a place. */
  cellsOf(place) { return [...this.#article.querySelectorAll(`[data-place="${place}"]`)]; }
}

/** The text of a code box as the file has it, without the earlier lines shown in it. */
export function codeOf(box) {
  const code = box.querySelector('code');
  if (!code.querySelector('.was, .gone')) return code.textContent;
  const copy = code.cloneNode(true);
  for (const node of copy.querySelectorAll('.was, .gone')) node.remove();
  return copy.textContent;
}

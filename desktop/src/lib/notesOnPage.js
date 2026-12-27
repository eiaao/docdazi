// Remarks and the page: which lines a selection, a cell or a change is about, and the marks where
// remarks belong: words in yellow, a corner on table cells. The numbers beside the text are drawn by
// the view (view.svelte.js), from `pins`.

import { delimitedRows, prettyJSON } from './fileTypes.js';

const NOT_NOW = '.was, .gone, .cell-was, .row-was, .codehead, .diagram';
const separators = { csv: ',', tsv: '\t' };

/** A file remarks can be written on: one on disk whose lines are known. */
export const canNote = (doc) => !!doc?.path && !doc.viewer && !doc.tail && doc.origin !== 'blank';

/** The page shows something else than the lines of the file. */
const hasNoLines = ({ kind, text }) => kind === 'svg' || kind === 'notebook' || (kind === 'code:json' && prettyJSON(text) !== text);

const textNodes = (root) => {
  const nodes = [];
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_ALL, (node) => (node.nodeType === Node.TEXT_NODE ? NodeFilter.FILTER_ACCEPT : node.nodeType === Node.ELEMENT_NODE && node.matches(NOT_NOW) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP));
  for (let node = walker.nextNode(); node; node = walker.nextNode()) nodes.push(node);
  return nodes;
};

/** Some text of the page, `{ nodes, from, to }`: from a place in the first node to one in the last. */
const all = (nodes) => ({ nodes, from: 0, to: nodes.at(-1)?.data.length ?? 0 });

/** Its letters and digits, each with where it is: marks and spaces differ between page and file. */
const isLetter = /[\p{L}\p{N}]/u;
function letters({ nodes, from, to }) {
  const found = [];
  nodes.forEach((node, n) => {
    const end = n === nodes.length - 1 ? to : node.data.length;
    for (let i = n ? 0 : from; i < end; i++) if (isLetter.test(node.data[i])) found.push({ node, at: i });
  });
  return { found, text: found.map(({ node, at }) => node.data[at]).join('') };
}
const lettersOf = (text) => text.split('').filter((c) => isLetter.test(c)).join('');

const newlinesBefore = (nodes, node, offset) => {
  let count = 0;
  for (const own of nodes) {
    const text = own === node ? own.data.slice(0, offset) : own.data;
    count += text.split('\n').length - 1;
    if (own === node) break;
  }
  return count;
};

/** The first and the last text node a range has something of. */
function endsOf(range, root) {
  const own = textNodes(root).filter((node) => range.intersectsNode(node) && !(node === range.endContainer && range.endOffset === 0) && !(node === range.startContainer && range.startOffset === node.data.length));
  if (!own.length) return null;
  const [first, last] = [own[0], own.at(-1)];
  return { own, first, from: first === range.startContainer ? range.startOffset : 0, last, to: last === range.endContainer ? range.endOffset : last.data.length };
}

/** Which one of the same words, counted among the letters of `nodes`. */
function countBefore(stretch, quote, node, offset) {
  const { found, text } = letters(stretch);
  const wanted = lettersOf(quote);
  const at = found.findIndex((letter) => letter.node === node && letter.at >= offset);
  if (!wanted || at < 0) return 0;
  let count = 0;
  for (let i = text.indexOf(wanted); i >= 0 && i < at; i = text.indexOf(wanted, i + 1)) count++;
  return count;
}

const boxOf = (range) => { const { left, top, bottom } = range.getBoundingClientRect(); return { left, top, bottom }; };
/** Newlines in the source of a page mean nothing; between blocks they do. */
const readable = (text) => text.replace(/[^\S\n]+/g, ' ').replace(/ ?\n[\s]*/g, '\n').trim();

// ---------------------------------------------------------------- what is written about

/** The lines of a node of a Markdown page, and what they belong to: the innermost block, or in a code block the line itself. */
function linesAt(page, node, offset) {
  const element = node.parentElement;
  const span = page.spans.find((own) => own.node === element.closest('[data-end]'));
  if (!span) {
    const line = page.lineOf(element.closest('[data-line]') ?? element);
    return { start: line, end: line + 1 };
  }
  const code = element.closest('pre code');
  const row = element.closest('tr');
  if (code && span.node.contains(code) && span.end - span.start > 1) {
    // After the fence, where there is one: indented code and the front matter begin at once.
    const nodes = textNodes(code);
    const fenced = span.end - span.start > code.textContent.replace(/\n$/, '').split('\n').length ? 1 : 0;
    const line = span.start + fenced + newlinesBefore(nodes, node, offset);
    return { start: line, end: line + 1 };
  }
  if (row) { const line = span.start + rowLine(row); return { start: line, end: line + 1 }; }
  return { start: span.start, end: span.end };
}

/** Rows of a Markdown table: the head, the line under it, and one line each. */
function rowLine(row) {
  const rows = [...row.closest('table').rows].filter((other) => !other.matches('.row-cut, .row-was'));
  const at = rows.indexOf(row);
  return at ? at + 1 : 0;
}

const headingAt = (outline, line) => outline.findLast((item) => item.line <= line)?.title ?? '';

function cellTarget(cell, doc, page) {
  const row = cell.parentElement;
  const table = row.closest('table');
  const plain = (node) => readable(textNodes(node).map(({ data }) => data).join(''));
  const box = boxOf(cell);
  const rows = [...table.rows].filter((other) => !other.matches('.row-cut, .row-was'));
  const at = rows.indexOf(row);
  if (at < 0) return null;
  const column = cell.cellIndex;
  let start;
  let end;
  if (page) {
    const span = page.spans.find(({ node }) => node === table);
    if (!span) return null;
    start = span.start + rowLine(row);
    end = start + 1;
  } else {
    const lines = delimitedRows(doc.text, separators[doc.kind]);
    start = lines[at].line;
    end = lines[at + 1]?.line ?? doc.text.replace(/\n$/, '').split('\n').length;
  }
  const about = { column, name: plain(rows[0].cells[column] ?? cell), row: plain(row.cells[0]) };
  return { place: { start, end, quote: plain(cell), nth: 0, heading: '', cell: about }, box };
}

/** The cell alone a range is in. */
const cellOf = (range) => {
  const { commonAncestorContainer: node } = range;
  return (node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement).closest('td:not(.cut), th');
};

/** `{ place, box }` of a cell of a table on the page; null when its lines are not known. */
export const targetOnCell = (cell, tab, page) => cellTarget(cell, tab.doc, page);

/** What is selected on the page: `{ place, box }`, or null when nothing is, or its lines are not known. */
export function targetOnPage(article, tab, page) {
  const selection = window.getSelection();
  if (!selection.rangeCount || selection.isCollapsed) return null;
  const range = selection.getRangeAt(0);
  if (!article.contains(range.commonAncestorContainer)) return null;
  const { doc } = tab;
  if (hasNoLines(doc)) return null;
  const table = article.querySelector('table');
  const cell = (page || doc.kind in separators) && table && cellOf(range);
  if (cell && article.contains(cell)) return cellTarget(cell, doc, page);
  const ends = endsOf(range, article);
  if (!ends) return null;
  const { own, first, from, last, to } = ends;
  const box = boxOf(range);
  if (!page) {
    if (doc.kind in separators) {
      const [a, b] = [first, last].map((node) => cellTarget(node.parentElement.closest('td, th'), doc, null)).filter(Boolean);
      return a && b ? { place: { ...a.place, end: b.place.end, quote: readable(selection.toString()), cell: null }, box } : null;
    }
    const root = article.querySelector('.plain, .codeblock code');
    if (!root) return null;
    const nodes = textNodes(root);
    const [start, end] = [newlinesBefore(nodes, first, from), newlinesBefore(nodes, last, to) + 1];
    const quote = own.map((node) => node.data.slice(node === first ? from : 0, node === last ? to : undefined)).join('').replace(/\n$/, '');
    const lines = linesIn(root, start, end);
    return { place: { start, end, quote, nth: countBefore(lines, quote, first, from), heading: '', cell: null }, box };
  }
  const [head, tail] = [linesAt(page, first, from), linesAt(page, last, Math.max(0, to - 1))];
  const [start, end] = [Math.min(head.start, tail.start), Math.max(head.end, tail.end)];
  // What was before is not part of it, and blocks stand on lines of their own.
  let quote = '';
  let block = null;
  for (const node of own) {
    const around = node.parentElement.closest('p, li, td, th, h1, h2, h3, h4, h5, h6, pre, dt, dd');
    if (quote && around !== block) quote += '\n';
    block = around;
    quote += node.data.slice(node === first ? from : 0, node === last ? to : undefined);
  }
  quote = readable(quote);
  return { place: { start, end, quote, nth: countBefore(nodesOf(page, start, end), quote, first, from), heading: headingAt(tab.outline, start), cell: null }, box };
}

/** What is selected in the source. */
export function targetInSource(editor, tab) {
  const { view } = editor;
  const { from, to } = view.state.selection.main;
  if (from === to) return null;
  const { doc } = view.state;
  const quote = doc.sliceString(from, to);
  const [first, last] = [doc.lineAt(from), doc.lineAt(quote.endsWith('\n') ? to - 1 : to)];
  const [start, end] = [first.number - 1, last.number];
  const nth = doc.sliceString(first.from, from).split(quote).length - 1;
  const [a, b] = [view.coordsAtPos(from), view.coordsAtPos(to)];
  const box = { left: a?.left ?? 0, top: a?.top ?? 0, bottom: b?.bottom ?? a?.bottom ?? 0 };
  return { place: { start, end, quote: quote.trim(), nth, heading: headingAt(tab.outline, start), cell: null }, box };
}

/** A change, by its lines; of one where something went the line it was before. */
export function targetOnChange(change, tab, box) {
  const lines = tab.doc.text.split('\n');
  const [start, end] = [change.start, Math.max(change.end, change.start + 1)];
  return { place: { start, end, quote: change.start === change.end ? '' : lines.slice(start, end).join('\n').trim(), nth: 0, heading: headingAt(tab.outline, start), cell: null }, box };
}

// ---------------------------------------------------------------- where remarks are

/** What of a Markdown page is drawn and has some of the lines. */
const spansIn = (page, start, end) => page.spans.filter((span) => span.start < end && span.end > start && span.node !== span.part.element);

function nodesOf(page, start, end) {
  const nodes = new Set();
  for (const { node } of spansIn(page, start, end)) for (const text of textNodes(node)) if (text.parentElement.closest('[data-end]') === node) nodes.add(text);
  return all([...nodes]);
}

/** Lines of a file shown line by line. */
function linesIn(root, start, end) {
  const own = { nodes: [], from: 0, to: 0 };
  let line = 0;
  for (const node of textNodes(root)) {
    /** Where a line begins in this node; its end when that is further down. */
    const begin = (wanted) => { let at = 0; for (let n = line; n < wanted; n++) { at = node.data.indexOf('\n', at) + 1; if (!at) return node.data.length; } return at; };
    const [from, to] = [line >= start ? 0 : begin(start), begin(end)];
    line += node.data.split('\n').length - 1;
    if (from >= to) continue;
    if (!own.nodes.length) own.from = from;
    own.nodes.push(node);
    own.to = to;
  }
  // Without the end of the last line, which is drawn at the beginning of the next.
  if (own.nodes.at(-1)?.data[own.to - 1] === '\n' && (own.nodes.length > 1 ? own.to > 1 : own.to - 1 > own.from)) own.to--;
  return own;
}

let colours = null;
/** As for changes: only while something is marked. */
function colour() {
  const marked = CSS.highlights.has('note');
  if (marked === !!colours) return;
  if (marked) {
    colours = new CSSStyleSheet();
    colours.replaceSync('::highlight(note) { background-color: var(--noted); }');
    document.adoptedStyleSheets.push(colours);
  } else {
    document.adoptedStyleSheets = document.adoptedStyleSheets.filter((sheet) => sheet !== colours);
    colours = null;
  }
}

export class NotesOnPage {
  /** `{ note, part, box() }`: what a number goes beside. */
  pins = [];
  #ranges = [];
  #cells = [];
  #article;

  constructor(article) { this.#article = article; }

  clear() {
    if (this.#ranges.length) {
      const shared = CSS.highlights.get('note');
      for (const range of this.#ranges) shared?.delete(range);
      if (shared && !shared.size) CSS.highlights.delete('note');
      // A page drawn anew gets its marks back at once.
      setTimeout(colour);
    }
    for (const cell of this.#cells) cell.classList.remove('noted');
    this.#ranges = [];
    this.#cells = [];
    this.pins = [];
  }

  /** `notes` with `places` (Found in place.rs by id) in the text of `doc` that is on the page. */
  draw(notes, places, doc, page) {
    this.clear();
    if (hasNoLines(doc)) return;
    for (const note of notes) {
      const found = places[note.id];
      if (!found || (found.standing !== 'same' && found.standing !== 'changed')) continue;
      const { start, end } = found;
      if (note.place.cell) { this.#drawCell(note, start, doc, page); continue; }
      const root = page ? null : this.#article.querySelector('.plain, .codeblock code');
      if (!page && !root) { if (doc.kind in separators) this.#drawRow(note, start, doc); continue; }
      const stretch = page ? nodesOf(page, start, end) : linesIn(root, start, end);
      if (!stretch.nodes.length) continue;
      const range = found.quoted ? this.#rangeOf(note.place, stretch) : null;
      if (range) this.#mark(range, stretch.nodes);
      const beside = range ?? this.#whole(stretch);
      const part = page ? spansIn(page, start, end)[0].part.element : null;
      this.pins.push({ note, part, box: () => beside.getBoundingClientRect() });
    }
  }

  #whole({ nodes, from, to }) {
    const range = document.createRange();
    range.setStart(nodes[0], from);
    range.setEnd(nodes.at(-1), to);
    return range;
  }

  #rangeOf({ quote, nth }, stretch) {
    const { found, text } = letters(stretch);
    const wanted = lettersOf(quote);
    if (!wanted) return null;
    let at = text.indexOf(wanted);
    for (let i = 0; i < nth; i++) { const next = text.indexOf(wanted, at + 1); if (next < 0) break; at = next; }
    if (at < 0) return null;
    const [first, last] = [found[at], found[at + wanted.length - 1]];
    const range = document.createRange();
    range.setStart(first.node, first.at);
    range.setEnd(last.node, last.at + 1);
    return range;
  }

  /** One mark for each text node: what stands between them, such as an earlier text, is not marked. */
  #mark(range, nodes) {
    if (!globalThis.CSS?.highlights) return;
    const shared = CSS.highlights.get('note') ?? new Highlight();
    for (const node of nodes) {
      if (!range.intersectsNode(node)) continue;
      const own = new StaticRange({ startContainer: node, startOffset: node === range.startContainer ? range.startOffset : 0, endContainer: node, endOffset: node === range.endContainer ? range.endOffset : node.data.length });
      shared.add(own);
      this.#ranges.push(own);
    }
    CSS.highlights.set('note', shared);
    colour();
  }

  #drawCell(note, line, doc, page) {
    let row;
    let part = null;
    if (page) {
      const span = spansIn(page, line, line + 1).findLast(({ node }) => node.localName === 'table');
      row = span && [...span.node.rows].find((own) => !own.matches('.row-cut, .row-was') && span.start + rowLine(own) === line);
      part = span?.part.element;
    } else row = this.#rowAt(line, doc);
    const cell = row?.cells[note.place.cell.column];
    if (!cell) return;
    cell.classList.add('noted');
    this.#cells.push(cell);
    this.pins.push({ note, part, box: () => row.getBoundingClientRect() });
  }

  #rowAt(line, doc) {
    const rows = [...this.#article.querySelectorAll('tr:not(.row-cut, .row-was)')];
    return rows[delimitedRows(doc.text, separators[doc.kind]).findIndex((row) => row.line === line)];
  }

  #drawRow(note, line, doc) {
    const row = this.#rowAt(line, doc);
    if (row) this.pins.push({ note, part: null, box: () => row.getBoundingClientRect() });
  }
}

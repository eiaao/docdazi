// A Markdown page in parts, for the reading view. The document is parsed as a whole, so references,
// footnotes and heading names are those of the whole; then its blocks are made safe and put on the
// page part by part: first those on screen, the others while nothing else is going on. When the text
// changes, blocks that say the same stay as they are.
//
// In a long document the browser lays out only the parts near the screen (styles.css). A part has a
// guessed height until then, and measuring anything inside one lays it out: look for the part first
// (its own box costs nothing), then inside it.

import { drawMarkdown, headingsOf, parseMarkdown, tokensToHTML } from '../render.js';
import { mathLoading, renderMath } from './math.js';

/** Of text, in characters. Shorter documents are drawn and laid out at once. */
const LONG = 40_000;
/** A part ends within these sizes, where its text says so: the parts after a change stay the same. */
const SMALLEST = 2_000;
const LARGEST = 12_000;
/** The rest of the page is drawn in pieces of about this long, in milliseconds: scrolling and typing go in between. */
const SLICE = 24;
/** Text beside a floating image stays in its part. */
const BESIDE_FLOAT = 4_000;

/** Blocks without a margin above. A part begins only with one, as margins do not collapse between parts. */
const starts = new Set(['paragraph_open', 'bullet_list_open', 'ordered_list_open', 'fence', 'code_block', 'blockquote_open', 'table_open', 'math_block']);

const single = /^(area|base|br|col|embed|hr|img|input|link|meta|param|source|track|wbr)$/i;

/** HTML the document has between or inside its blocks. */
const rawHTML = (token) => (token.type === 'html_block' ? token.content
  : token.type === 'inline' && token.content.includes('<') ? token.children.filter((child) => child.type === 'html_inline').map((child) => child.content).join('') : '');

/** Elements opened less those closed. A quick look before `isWhole`. */
function openElements(html) {
  let open = 0;
  for (const [, end, name, self] of html.replace(/<!--[\s\S]*?-->/g, '').matchAll(/<(\/?)([a-z][\w:-]*)(?:"[^"]*"|'[^']*'|[^'">])*?(\/?)>/gi)) {
    if (end) open--; else if (!self && !single.test(name)) open++;
  }
  return open;
}

/** Whether HTML leaves nothing open and closes nothing that was open before it, so what follows can be read without it. */
function isWhole(html) {
  // Closing the box would close what was left open in it, so there is a mark on both sides of its end.
  const { body } = new DOMParser().parseFromString(`<div>${html}<x-end></x-end></div><x-end></x-end>`, 'text/html');
  return body.childNodes.length === 2 && body.firstChild.localName === 'div' && body.firstChild.lastChild.localName === 'x-end' && body.lastChild.localName === 'x-end';
}

/** Room for text in ems: Chinese and the like are square, other letters about half. The column is 41 wide. */
function linesOf(text) {
  let width = 0;
  for (let i = 0; i < text.length; i++) width += text.charCodeAt(i) > 0x2e7f ? 1 : 0.5;
  return Math.max(1, Math.ceil(width / 41));
}

/** How much text the block has, and about how high it is, in ems. */
function measure(tokens) {
  let size = 0;
  let height = 0;
  let inTable = false;
  for (const { type, content } of tokens) {
    size += content.length;
    if (type === 'table_open') inTable = true;
    else if (type === 'table_close') inTable = false;
    else if (type === 'tr_open') height += 2.35;
    else if (type === 'fence' || type === 'code_block') height += 4.5 + 1.24 * content.split('\n').length;
    else if (type === 'math_block') height += 4;
    else if (type === 'heading_open') height += 2;
    else if (type === 'inline' && !inTable) height += 0.6 + 1.65 * linesOf(content);
    else if (type === 'html_block') height += 1.65 * content.split('\n').length;
  }
  return { size, height };
}

/** One block of the document, or several that HTML around them holds together. Lines inside are counted from `start`. */
class Block {
  /** On the page, once drawn: its nodes. */
  nodes = null;
  /** Remote images left out. */
  blocked = 0;
  /** Its headings, once known. */
  headings = null;
  #tokens;
  #env;
  #front;
  #html = null;
  #spans = null;

  constructor(tokens, env, { front = '', raw = '', start = tokens[0]?.map?.[0] ?? 0 } = {}) {
    this.#tokens = tokens;
    this.#env = env;
    this.#front = front;
    this.start = start;
    this.text = tokens.find((token) => token.content)?.content ?? '';
    // A paragraph of HTML alone may be empty, and then has no height to keep its margin apart.
    this.canStart = starts.has(tokens[0]?.type) && !raw;
    /** Footnotes come last, whatever their lines. */
    this.isNotes = tokens[0]?.type === 'footnote_block_open';
    this.floats = /align\s*=\s*["']?(left|right)/i.test(raw);
    Object.assign(this, measure(tokens));
  }

  get html() {
    if (this.#html === null) {
      for (const token of this.start ? this.#tokens : []) {
        for (const name of ['data-line', 'data-end']) if (token.attrGet(name) !== null) token.attrSet(name, String(token.attrGet(name) - this.start));
      }
      this.#html = this.#front + tokensToHTML(this.#tokens, this.#env);
      this.#tokens = null;
      if (!/<h[1-6][\s>]/i.test(this.#html)) this.headings = [];
    }
    return this.#html;
  }

  /** Everything in it with a line of its own, in order. */
  get lined() {
    return this.nodes.filter((node) => node.nodeType === Node.ELEMENT_NODE).flatMap((node) => [...(node.matches('[data-line]') ? [node] : []), ...node.querySelectorAll('[data-line]')]);
  }

  lineOf(node) { return this.start + Number(node.dataset.line); }

  /** `{ node, inner, start, end }` of what the marks of changes go beside: something that holds others has the lines before the first of them, `inner`. */
  get spans() {
    this.#spans ??= this.lined.filter((node) => node.dataset.end).map((node) => {
      const inner = node.querySelector('[data-end]');
      return { node, inner, from: Number(node.dataset.line), to: Math.min(Number(node.dataset.end), Number(inner?.dataset.line ?? Infinity)) };
    });
    return this.#spans.map(({ node, inner, from, to }) => ({ node, inner, start: this.start + from, end: this.start + to }));
  }

  /** Takes what was made from it: `box` has its nodes. */
  fill(box) {
    this.nodes = [...box.childNodes];
    this.headings = headingsOf(box);
    this.blocked = box.querySelectorAll('a.image-chip').length;
  }

  /** Takes what was made from another that says the same. */
  adopt(block) {
    const { nodes, headings, blocked } = block;
    Object.assign(this, { nodes, headings, blocked });
    this.#spans = block.#spans;
  }
}

/** The document's blocks, or null when HTML in it is left open: then it can only be read as a whole. */
function blocksOf({ tokens, env, front }) {
  const blocks = front ? [new Block([], env, { front })] : [];
  /** Where the block being put together begins, and where its last top-level item does. */
  let from = 0;
  let item = 0;
  let depth = 0;
  let open = 0;
  let held = '';
  let tries = 0;
  for (let i = 0; i < tokens.length; i++) {
    depth += tokens[i].nesting;
    if (depth) continue;
    const raw = tokens.slice(item, i + 1).map(rawHTML).join('');
    open += openElements(raw);
    if (open < 0) return null;
    held += raw;
    item = i + 1;
    if (open) continue;
    if (held && !isWhole(tokensToHTML(tokens.slice(from, item), env))) {
      if (++tries > 20) return null;
      continue;
    }
    blocks.push(new Block(tokens.slice(from, item), env, { raw: held }));
    from = item;
    held = '';
  }
  return from === tokens.length ? blocks : null;
}

/** Some blocks in a box of their own on the page. */
class Part {
  filled = false;
  /** Whether formulas in it still wait for the library. */
  waits = false;
  #key = null;

  constructor(blocks) {
    this.blocks = blocks;
    this.element = Object.assign(document.createElement('div'), { className: 'part empty' });
    this.element.style.setProperty('--height', `${blocks.reduce((sum, block) => sum + block.height, 0).toFixed(1)}em`);
  }

  get start() { return this.blocks[0].start; }

  get key() { return (this.#key ??= this.blocks.map((block) => block.html).join('\0')); }

  get lined() { return this.blocks.flatMap((block) => block.lined.map((node) => ({ block, node }))); }

  /** The same blocks, drawn before; only their lines may be others. */
  adopt(part) {
    this.element = part.element;
    this.filled = part.filled;
    this.waits = part.waits;
    this.blocks.forEach((block, i) => block.adopt(part.blocks[i]));
  }
}

/** A number from the beginning of a block, the same wherever the block is. */
function hash(text) {
  let h = 0;
  for (let i = 0; i < Math.min(text.length, 64); i++) h = Math.imul(h ^ text.charCodeAt(i), 0x01000193);
  return (h >>> 8) ^ text.length;
}

function partsOf(parsed) {
  const blocks = blocksOf(parsed);
  if (!blocks) return [Object.assign(new Part([new Block(parsed.tokens, parsed.env, { front: parsed.front, start: 0 })]), { asWhole: true })];
  const parts = [];
  let own = [];
  let size = 0;
  let after = 0;
  for (const block of blocks) {
    if (own.length && block.canStart && size >= after && (size >= LARGEST || (size >= SMALLEST && hash(block.text) % 4 === 0))) {
      parts.push(new Part(own));
      own = [];
      size = 0;
      after = 0;
    }
    own.push(block);
    size += block.size;
    if (block.floats) after = size + BESIDE_FLOAT;
  }
  if (own.length) parts.push(new Part(own));
  return parts;
}

export class Page {
  parts = [];
  long = false;
  #article;
  #reader;
  #drawn;
  #learned;
  #options = {};
  #job = 0;
  /** The part on screen: the ones after it are drawn first. */
  #current = 0;
  #loading = false;
  /** Blocks whose headings are not known. */
  #unread = [];
  #outline = null;
  #spans = null;
  /** How many remote images were left out so far. */
  blocked = 0;

  /** `drawn(element)` is called for each part once its nodes are in; `learned()` when the outline or the count of images left out may be others. */
  constructor(article, reader, { drawn, learned }) {
    this.#article = article;
    this.#reader = reader;
    this.#drawn = drawn;
    this.#learned = learned;
  }

  /** Puts a document on the page. With `keep` it is the same one, changed: what says the same stays. Call `drawNear` once the scroll is where it should be. */
  show(text, options, keep) {
    this.pause();
    const parts = partsOf(parseMarkdown(text));
    if (keep) this.#reuse(parts);
    this.#options = options;
    this.parts = parts;
    this.long = text.length > LONG;
    this.#outline = null;
    this.#spans = null;
    this.blocked = parts.reduce((sum, { blocks }) => blocks.reduce((some, block) => some + block.blocked, sum), 0);
    this.#current = 0;
    this.#article.classList.toggle('long', this.long);
    // Parts that stay are not moved: that would lay them out again.
    const staying = new Set(parts.map((part) => part.element));
    for (const node of [...this.#article.childNodes]) if (!staying.has(node)) node.remove();
    let at = this.#article.firstChild;
    for (const { element } of parts) if (element === at) at = at.nextSibling; else this.#article.insertBefore(element, at);
    this.#unread = this.long ? parts.flatMap((part) => part.blocks.filter((block) => !block.headings)) : [];
    if (!this.long) this.finish();
    // After a small change the outline is there at once.
    else if (this.#unread.length <= 40) this.#readHeadings(this.#unread.splice(0));
  }

  #reuse(parts) {
    // An image that was not there is looked for again.
    const before = this.parts.filter((part) => !part.element.querySelector('.image-chip.missing'));
    const keyed = Map.groupBy(before, (part) => part.key);
    const left = new Set(before);
    for (const part of parts) {
      const same = keyed.get(part.key)?.shift();
      if (!same) continue;
      part.adopt(same);
      left.delete(same);
    }
    const blocks = Map.groupBy([...left].flatMap((part) => part.blocks.filter((block) => block.nodes)), (block) => block.html);
    for (const part of parts) {
      if (part.filled) continue;
      for (const block of part.blocks) {
        const same = block.nodes ? null : blocks.get(block.html)?.shift();
        if (same) block.adopt(same);
      }
    }
  }

  /** Draws parts, cleaned in one go: many small ones take longer. */
  #fill(...parts) {
    this.#spans = null;
    const fresh = parts.flatMap((part) => part.blocks.filter((block) => !block.nodes));
    if (parts[0]?.asWhole) {
      fresh[0]?.fill(drawMarkdown(fresh[0].html, this.#options).fragment);
    } else if (fresh.length) {
      const { fragment } = drawMarkdown(fresh.map((block) => `<div>${block.html}</div>`).join(''), this.#options);
      const boxes = [...fragment.children];
      fresh.forEach((block, i) => block.fill(boxes[i]));
    }
    for (const block of fresh) this.blocked += block.blocked;
    for (const part of parts) {
      part.element.replaceChildren();
      for (const block of part.blocks) for (const node of block.nodes) part.element.append(node);
      part.element.classList.remove('empty');
      part.filled = true;
      if (part.element.querySelector('[data-tex]')) this.#typeset(part);
      this.#drawn(part.element);
    }
  }

  /** Formulas are typeset with their part, or once the library is here: those on screen first, all of a short page. */
  #typeset(part) {
    const loading = mathLoading();
    part.waits = !!loading;
    if (!loading) { renderMath(part.element); return; }
    if (this.#loading) return;
    this.#loading = true;
    loading.then(() => {
      this.#loading = false;
      for (const part of this.long ? this.#near() : this.parts) if (part.waits) this.#typeset(part);
      this.resume();
    });
  }

  /** Index of the part at a height on the screen: the last one that begins above it. */
  #at(y) {
    let low = 0;
    let high = this.parts.length - 1;
    while (low < high) {
      const middle = (low + high + 1) >> 1;
      if (this.parts[middle].element.getBoundingClientRect().top <= y) low = middle; else high = middle - 1;
    }
    return low;
  }

  /** The parts on screen, and `screens` more above and below. */
  #near(screens = 0.5) {
    const { top, bottom, height } = this.#reader.getBoundingClientRect();
    this.#current = this.#at(top);
    return this.parts.slice(this.#at(top - screens * height), this.#at(bottom + screens * height) + 1);
  }

  /** The parts marks are worth measuring in. */
  measured() { return new Set(this.long ? this.#near(1) : this.parts); }

  /** Draws what is on screen, at once, and goes on with the rest. True when something was drawn. */
  drawNear() {
    let drew = false;
    if (this.#reader.clientHeight) {
      // What is drawn may be shorter than was guessed, and bring up more.
      for (let empty; (empty = this.#near().filter((part) => !part.filled)).length;) { this.#fill(...empty); drew = true; }
    }
    this.resume();
    if (drew) this.#learned();
    return drew;
  }

  /** Draws all that is left: something needs the whole text. */
  finish() {
    this.#fill(...this.parts.filter((part) => !part.filled));
    this.#unread = [];
    this.#learned();
  }

  pause() { cancelIdleCallback(this.#job); this.#job = 0; }

  /** Goes on drawing while nothing else is going on: from the part on screen to the end, then what is above. */
  resume() {
    if (this.#job || !this.#next()) return;
    this.#job = requestIdleCallback((idle) => {
      this.#job = 0;
      const start = performance.now();
      do this.#next()?.(); while (idle.timeRemaining() > 2 || performance.now() - start < SLICE);
      this.resume();
    }, { timeout: 200 });
  }

  /** The next piece of work, or null. The outline comes first: it is on screen too. */
  #next() {
    if (this.#unread.length) return () => this.#readHeadings(this.#unread.splice(0, 40));
    const empty = this.parts.find((part, i) => i >= this.#current && !part.filled) ?? this.parts.findLast((part) => !part.filled);
    if (empty) return () => { this.#fill(empty); this.#learned(); };
    const waiting = this.#loading ? null : this.parts.find((part) => part.waits);
    return waiting ? () => this.#typeset(waiting) : null;
  }

  /** The headings of blocks that are not on the page yet. */
  #readHeadings(blocks) {
    const some = blocks.filter((block) => !block.headings && block.html && !block.headings);
    if (some.length) {
      const boxes = drawMarkdown(some.map((block) => `<div>${block.html}</div>`).join(''), this.#options).fragment.children;
      some.forEach((block, i) => { block.headings = headingsOf(boxes[i]); });
    }
    if (!this.#unread.length) this.#learned();
  }

  /** As `renderMarkdown` gives it; null while there are headings not read yet. */
  get outline() {
    if (this.#outline || this.#unread.length) return this.#outline;
    const outline = [];
    let index = 0;
    for (const { blocks } of this.parts) {
      for (const { headings, start } of blocks) {
        for (const heading of headings) {
          if (heading.title) outline.push({ ...heading, index, line: heading.line === null ? 0 : start + heading.line });
          index++;
        }
      }
    }
    return (this.#outline = outline);
  }

  // ---------------------------------------------------------------- lines and places

  /** The lines that belong to a part: up to the next one. */
  linesOf(part) {
    const at = this.parts.indexOf(part);
    return { from: at ? part.start : 0, to: this.parts[at + 1]?.start ?? Infinity };
  }

  /** Draws the part a line belongs to. */
  fillAt(line) {
    const part = this.parts.findLast(({ start }) => start <= line) ?? this.parts[0];
    if (part && !part.filled) { this.#fill(part); this.#learned(); }
  }

  /** The source line of something on the page. */
  lineOf(node) {
    const element = node.closest('.part');
    return this.parts.find((part) => part.element === element).blocks.find((block) => block.nodes.some((own) => own.contains(node))).lineOf(node);
  }

  /** The last thing that begins at or before a line, `{ block, node }`; undefined when the first begins after it. */
  atLine(line) {
    for (let i = this.parts.findLastIndex((part) => part.start <= line); i >= 0; i--) {
      if (!this.parts[i].filled) this.#fill(this.parts[i]);
      const found = this.parts[i].lined.filter(({ block, node }) => !block.isNotes && block.lineOf(node) <= line).at(-1);
      if (found) return found;
    }
    return undefined;
  }

  /** The last thing that begins above a height on the screen. */
  above(y) {
    for (let i = this.#at(y); i >= 0; i--) {
      const found = this.parts[i]?.lined.findLast(({ node }) => node.getBoundingClientRect().top <= y);
      if (found) return found;
    }
    return undefined;
  }

  /** The index, among all headings, of the last one above a height on the screen; null when there is none, undefined while they are still being read. */
  headingAbove(y) {
    if (this.#unread.length) return undefined;
    const at = this.#at(y);
    if (!this.parts[at]?.filled) return null;
    let index = -1;
    for (const { blocks } of this.parts.slice(0, at)) for (const { headings } of blocks) index += headings.length;
    for (const heading of this.parts[at].element.querySelectorAll('h1,h2,h3,h4,h5,h6')) {
      if (heading.getBoundingClientRect().top > y) break;
      index++;
    }
    return index < 0 ? null : index;
  }

  /** The element a link inside the page or the outline names. */
  named(id) {
    const find = () => this.#article.querySelector(`#${CSS.escape(id)}`);
    const part = this.parts.find(({ blocks }) => blocks.some(({ headings }) => headings?.some((heading) => heading.id === id)));
    if (part && !part.filled) this.#fill(part);
    return find() ?? (part ? null : (this.finish(), find()));
  }

  heading(index) {
    for (const part of this.parts) {
      const count = part.blocks.reduce((sum, { headings }) => sum + (headings?.length ?? 0), 0);
      if (index < count) {
        if (!part.filled) this.#fill(part);
        return part.element.querySelectorAll('h1,h2,h3,h4,h5,h6')[index];
      }
      index -= count;
    }
    return null;
  }

  /** What is being read, to be found again on a page drawn anew from the same text: a part, something in it, and how much of that has gone by. */
  place(y) {
    const part = this.#at(y);
    if (!this.parts[part]?.filled) return null;
    const { lined } = this.parts[part];
    if (!lined.length) return null;
    const item = Math.max(0, lined.findLastIndex(({ node }) => node.getBoundingClientRect().top <= y));
    const { top, height } = lined[item].node.getBoundingClientRect();
    return { part, item, passed: (y - top) / height };
  }

  /** The element of a place. */
  placed({ part, item }) {
    const found = this.parts[part];
    if (!found) return undefined;
    if (!found.filled) this.#fill(found);
    return found.lined[item]?.node;
  }

  /**
   * Remembers where what is on screen is, while the page changes. The answer gives how far it moved:
   * by the first thing on screen that is still there, or else by what was above.
   */
  hold() {
    const { top, bottom } = this.#reader.getBoundingClientRect();
    const boxes = this.#near().filter((part) => part.filled).flatMap((part) => part.blocks.flatMap((block) => block.nodes))
      .filter((node) => node.nodeType === Node.ELEMENT_NODE).map((node) => ({ node, box: node.getBoundingClientRect() }));
    const seen = boxes.filter(({ box }) => box.bottom > top && box.top < bottom);
    const others = boxes.filter(({ box }) => box.bottom <= top).reverse();
    return () => {
      const stayed = [...seen, ...others].find(({ node }) => node.isConnected);
      return stayed ? stayed.node.getBoundingClientRect().top - stayed.box.top : 0;
    };
  }

  /** What the marks of changes go beside (Block.spans) and the part it is in, in the order of the lines. A part that is not drawn yet counts as a whole. */
  get spans() {
    return this.#spans ??= this.parts.flatMap((part, i) => (part.filled
      ? part.blocks.flatMap((block) => block.spans.map((span) => ({ ...span, part })))
      : [{ node: part.element, inner: null, start: part.start, end: this.parts[i + 1]?.start ?? Infinity, part }]))
      .filter((span) => span.end > span.start).sort((a, b) => a.start - b.start);
  }
}

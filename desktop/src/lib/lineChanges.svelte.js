// How a document differs from what was seen of it last (seen.rs), and which blocks of the page that is.

import { SvelteSet } from 'svelte/reactivity';
import { merged } from './merged.js';

const kindOfChange = ({ start, end, oldStart, oldEnd }) => (start === end ? 'deleted' : oldStart === oldEnd ? 'added' : 'modified');

export class LineChanges {
  /**
   * `{ version, state, from, why, old, changes, rewritten }` as `compare_seen` gives it, for that version of
   * the text (`loads`: how often that had come from the disk); every change has its `kind`. Null when there is nothing to look at.
   */
  result = $state.raw(null);
  /** The place the user went to last, as an index into `changes`. */
  at = $state(null);
  /** All of the earlier text is shown, or that of the places in `opened` (the line they were at). */
  originals = $state(false);
  opened = new SvelteSet();
  /** The page has no lines of the file to mark: a drawing, a notebook, JSON laid out for reading. */
  offPage = $state(false);
  #wb;

  constructor(doc, workbench) {
    this.doc = doc;
    this.#wb = workbench;
  }

  /** Where the file is, or was. */
  get path() { return this.doc.path ?? this.doc.earlier?.path ?? null; }

  refresh = merged(async () => {
    const { folder, prefs, changes } = this.#wb;
    const { doc, path } = this;
    if (doc.earlier) {
      const entry = doc.earlier.gone ? changes.of(path) : null;
      this.#take(entry?.state === 'deleted' ? { state: 'deleted', from: null, why: entry.why, old: doc.text, changes: [], rewritten: false, loads: doc.loads } : null);
      return;
    }
    if (!path || !doc.baseline || !prefs.values.trackChanges || !folder?.contains(path)) { this.#take(null); return; }
    const { version, loads, dirty, text, baseline } = doc;
    const found = await this.#wb.invoke('compare_seen', { folder: folder.path, path, hash: baseline.hash, text: dirty ? text : null });
    // Saved under another name or typed in meanwhile, or the file went on: that asks again. The last marks stay until then.
    if (path !== doc.path || version !== doc.version || found.moved) return;
    // The list was looked at again, and nothing about this file is new.
    if (this.result && found.hash && ['hash', 'state', 'from', 'old'].every((key) => found[key] === this.result[key]) && this.result.version === version && this.result.loads === loads) return;
    this.take(found);
  });

  /** What `compare_seen` says of the text the document has now. */
  take(found) { this.#take(found.state === 'same' || found.state === 'unknown' ? null : { ...found, loads: this.doc.loads }); }

  #take(found) {
    if (!found) { this.clear(); return; }
    const before = this.result?.changes[this.at];
    const changes = found.changes.map((change) => ({ ...change, kind: kindOfChange(change) }));
    this.result = { ...found, changes, version: this.doc.version };
    // The earlier text is the same until the file is seen: the place is known by where it was in that.
    if (before) {
      const at = changes.findLastIndex((change) => change.oldStart <= before.oldStart);
      this.at = changes.length ? Math.max(0, at) : null;
    }
  }

  clear() {
    this.result = null;
    this.at = null;
    this.originals = false;
    this.opened.clear();
  }

  /** After typing pauses. */
  async catchUp() { if (this.result ? this.result.version !== this.doc.version : this.doc.dirty) await this.refresh(); }

  /** Opens or closes the earlier text of a place. */
  toggle(key) {
    if (this.originals) {
      // The others stay open, one by one.
      for (const { oldStart } of this.result.changes) this.opened.add(oldStart);
      this.originals = false;
    }
    if (!this.opened.delete(key)) this.opened.add(key);
  }

  isOpen(key) { return this.originals || this.opened.has(key); }
}

/**
 * Which blocks of the page the changes touch. `blocks` are `{ start, end }` lines in order. Changes
 * that touch the same block are one group: `{ kind, first, last, places }`, blocks `first` to before
 * `last`, `added` only when all of them are new. What was taken out between blocks is `deleted`, and
 * a change no block has (a comment, the address of a link) `hidden`: both sit `before` a block, or
 * after the last one.
 */
export function groupsOf(changes, blocks) {
  const groups = [];
  let first = 0;
  changes.forEach(({ start, end, oldStart, oldEnd }, place) => {
    // Blocks that end before this change cannot meet it or any later one.
    while (first < blocks.length && blocks[first].end <= start) first++;
    let last = first;
    if (start === end) { if (blocks[first]?.start < start) last++; } else while (last < blocks.length && blocks[last].start < end) last++;
    if (last === first) { groups.push({ kind: start === end ? 'deleted' : 'hidden', before: first, places: [place] }); return; }
    const together = groups.at(-1);
    if (together?.last > first) {
      together.last = last;
      together.kind = 'modified';
      together.places.push(place);
      return;
    }
    const added = oldStart === oldEnd && blocks.slice(first, last).every((block) => start <= block.start && block.end <= end);
    groups.push({ kind: added ? 'added' : 'modified', first, last, places: [place] });
  });
  return groups;
}

/** The lines the text now at `start` to `end` had before; `places` are the changes that touch it. */
export function oldLines(changes, places, start, end) {
  const [first, last] = [changes[places[0]], changes[places.at(-1)]];
  return {
    start: first.start <= start ? first.oldStart : first.oldStart - (first.start - start),
    end: last.end >= end ? last.oldEnd : last.oldEnd + (end - last.end),
  };
}

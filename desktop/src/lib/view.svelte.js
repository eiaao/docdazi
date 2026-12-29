// One pane on screen: a CodeMirror view and a reader shared by the pane's tabs.
// Each tab keeps its own editor state, mode and scroll; showing a tab swaps them in.

import { undoDepth } from '@codemirror/commands';
import { createEditor, ownerOf, serializeState, withSelectionOf, withText } from '../editor.js';
import { follower } from './caret.js';
import { outlineOf, renderDiagrams } from '../render.js';
import { Page } from './parts.js';
import { drawFile, renderDocument, resolveImages } from './page.js';
import { renderMath } from './math.js';
import { allowedMode, hasNoText } from './fileTypes.js';
import { ChangesOnPage } from './changesOnPage.js';
import { canNote, NotesOnPage, targetInSource, targetOnCell, targetOnChange, targetOnPage } from './notesOnPage.js';
import { currentLanguage, t } from '../i18n.svelte.js';

/** Of a button that puts a place back (styles.css). */
const BACK_HEIGHT = 24;

const darkQuery = window.matchMedia('(prefers-color-scheme: dark)');
let systemDark = $state(darkQuery.matches);
darkQuery.addEventListener('change', () => { systemDark = darkQuery.matches; });

export function isDark(theme) { return theme === 'dark' || (theme === 'system' && systemDark); }

/** Marks this pane's find hit in the highlight all panes share (styles.css names it once). */
function setHighlight(range, previous) {
  const highlight = CSS.highlights.get('find') ?? new Highlight();
  if (previous) highlight.delete(previous);
  if (range) highlight.add(range);
  if (highlight.size) CSS.highlights.set('find', highlight); else CSS.highlights.delete('find');
}

export class PaneView {
  currentHeading = $state(null);
  progress = $state(0);
  findOpen = $state(false);
  findStatus = $state('');
  /** Bumped each time find is asked for: the box takes the focus even when it is already open. */
  findRequests = $state(0);
  shown = null;
  #renderTimer;
  #restTimer = null;
  #loading = false;
  /** What the page was drawn from. While it is the same, the page is kept. */
  #drawn = null;
  /** A Markdown page (parts.js); null while a file of another kind is shown. */
  page = null;
  /** What changed since the file was seen last, on the page. */
  #changes = null;
  /** The remarks on the page, and whether they are to be drawn anew before the next frame. */
  #notes = null;
  #noting = 0;
  /** A table cell that was clicked with what it was, `{ was, now, box }`, while that is shown (CellWas.svelte). */
  cell = $state.raw(null);
  /** The buttons that put a place back (Reader.svelte), `{ id, unit, top, place }`: at the place gone to, under the pointer, and where the focus is. */
  backs = $state.raw([]);
  /** Where on the page each of these is, from the top of the layer of marks: `{ id, unit, top, bottom }`. */
  #spots = [];
  #pointed = null;
  #focused = null;
  /** Counts what the page was scrolled to; a new one, or the user scrolling, ends the one before. */
  #bringing = 0;
  /** The part of a long page that was scrolled to last. */
  #brought = null;

  constructor(workbench) {
    this.wb = workbench;
  }

  get dark() { return isDark(this.wb.prefs.values.theme); }

  get tab() { return this.shown; }

  /** Called once the pane's elements exist. */
  mount({ editorHost, reader, article, marks }) {
    this.reader = reader;
    this.article = article;
    this.marksLayer = marks;
    this.#changes = new ChangesOnPage(article);
    this.#notes = new NotesOnPage(article);
    // Images, diagrams, folds and the pane's width move the blocks the marks belong to.
    this.resized = new ResizeObserver(() => { this.page?.drawNear(); this.#markPage(); });
    this.resized.observe(article);
    this.resized.observe(reader);
    for (const event of ['wheel', 'pointerdown', 'keydown']) reader.addEventListener(event, () => { this.#bringing++; }, { passive: true });
    // Copied text is whole, also when some of it is still to be drawn.
    reader.addEventListener('copy', () => this.page?.finish());
    this.editor = createEditor(editorHost, {
      onChange: (owner, update) => {
        if (!owner) return;
        owner.stamp(this.editor.depth, update.transactions.some((tr) => tr.isUserEvent('undo')));
        owner.edited(update.state.doc.toString());
        // The state may have come from the other pane, with this callback in it.
        this.wb.panes.find((pane) => pane.view.shown?.doc === owner)?.view.textEdited();
      },
      onWiki: (owner, target) => this.wb.act(this.wb.openWikiLink(target, this.wb.tabs.find((tab) => tab.doc === owner))),
      onImage: (owner, file, insert) => this.wb.act(this.wb.pasteImage(owner, file).then(insert)),
    });
    let tracking = false;
    const onScroll = () => {
      if (tracking) return;
      tracking = true;
      requestAnimationFrame(() => { tracking = false; this.trackPosition(); });
    };
    reader.addEventListener('scroll', () => {
      // Before the next frame, so nothing empty is seen.
      if (this.page?.drawNear() || this.page?.long) this.#markPage();
      this.cell = null;
      onScroll();
      this.#rested();
      if (this.shown && !this.#loading) {
        this.shown.readerScroll = reader.scrollTop;
        this.shown.followsEnd = reader.scrollTop + reader.clientHeight >= reader.scrollHeight - 40;
      }
    }, { passive: true });
    let syncing = false;
    this.editor.view.scrollDOM.addEventListener('scroll', () => {
      onScroll();
      this.#rested();
      // Kept as it happens: by the time another tab is shown the editor may already be hidden.
      // Hiding the editor also scrolls it to the top; that is not the user's position.
      if (this.shown && !this.#loading && this.editor.view.scrollDOM.clientHeight) this.shown.editorScroll = this.editor.topPosition();
      if (this.shown?.mode !== 'split' || syncing) return;
      syncing = true;
      const tab = this.shown;
      requestAnimationFrame(() => {
        syncing = false;
        if (this.shown === tab && tab.mode === 'split') this.scrollReaderToLine(this.editor.topLine());
      });
    }, { passive: true });
  }

  /** The pane is closed. */
  unmount() {
    this.leave();
    this.page?.pause();
    this.clearFindHit();
    this.#changes.clear();
    this.#clearNotes();
    this.resized.disconnect();
    this.editor.destroy();
  }

  focus() { if (this.shown.history) this.shown.history.focus(); else if (this.shown.mode === 'read') this.reader.focus({ preventScroll: true }); else this.editor.focus(); }

  textEdited() { if (!this.#loading) this.scheduleRender(); }

  /** Once scrolling pauses, the place is kept for the next time the file is opened. */
  #rested() {
    clearTimeout(this.#restTimer);
    this.#restTimer = setTimeout(() => { this.#rememberPlace(); this.wb.reportLayout(); }, 800);
  }

  #rememberPlace() {
    clearTimeout(this.#restTimer);
    this.#restTimer = null;
    const tab = this.shown;
    if (!tab?.doc.path || tab.doc.readOnly) return;
    const line = tab.mode === 'read' ? this.readerTopLine() : this.editor.topLine();
    this.wb.act(this.wb.invoke('remember_position', { path: tab.doc.path, offset: line }));
  }

  /** Keeps the shown tab's editor state and place, for wherever it is shown next. */
  #stash() {
    const tab = this.shown;
    if (this.#restTimer) this.#rememberPlace();
    tab.editorState = this.editor.state;
    if (tab.mode !== 'read') return;
    tab.readerScroll = this.reader.scrollTop;
    tab.readingPlace = { ...this.#place(), width: this.reader.clientWidth };
  }

  /** The block at the top of the page and how much of it has gone by; without lines, the share of the page. */
  #place() {
    const { top } = this.reader.getBoundingClientRect();
    if (this.page) return this.page.place(top) ?? { passed: this.reader.scrollTop / this.reader.scrollHeight };
    const blocks = [...this.article.querySelectorAll('[data-line]')];
    const block = blocks.findLast((node) => node.getBoundingClientRect().top <= top) ?? blocks[0];
    if (!block) return { passed: this.reader.scrollTop / this.reader.scrollHeight };
    const box = block.getBoundingClientRect();
    return { block: blocks.indexOf(block), passed: (top - box.top) / box.height };
  }

  #returnTo(place) {
    const { block, passed } = place;
    const node = place.part === undefined ? null : this.page?.placed(place);
    if (node) { this.#bring(() => { const { top, height } = node.getBoundingClientRect(); return top + passed * height; }, 0); return; }
    if (block === undefined) { this.reader.scrollTop = passed * this.reader.scrollHeight; return; }
    const box = this.article.querySelectorAll('[data-line]')[block].getBoundingClientRect();
    this.reader.scrollTop += box.top + passed * box.height - this.reader.getBoundingClientRect().top;
  }

  /** The shown tab moves to the other pane, or this pane closes. */
  leave() {
    if (!this.shown) return;
    this.#stash();
    clearTimeout(this.#renderTimer);
    this.#changes.clear();
    this.#clearNotes();
    this.#drawn = null;
    this.shown = null;
  }

  /** A tab's editor state to send to another window; null when it was never edited or shown here. */
  pack(tab) {
    if (tab === this.shown) this.#stash();
    if (tab.doc.readOnly) return null;
    return tab.editorState ? serializeState(tab.editorState) : tab.savedEditor;
  }

  /** Puts a tab on screen, keeping the previous one's editor state and scroll. */
  show(tab) {
    if (tab === this.shown) return;
    if (this.shown) this.#stash();
    this.shown = tab;
    this.currentHeading = null;
    this.findOpen = false;
    this.findStatus = '';
    this.#findHit = null;
    this.cell = null;
    this.#loading = true;
    if (!tab.editorState && tab.savedEditor) {
      tab.editorState = this.editor.revive(tab.savedEditor, tab.doc);
      // Typed in another window, before anything here.
      tab.doc.typed = Array(undoDepth(tab.editorState)).fill(0);
    }
    tab.editorState ??= this.#editorStateOf(tab);
    this.editor.restore(tab.editorState, tab.mode === 'read' ? tab.lastEditMode : tab.mode);
    // Only a real position is put back: a pending "top" would undo the first scroll the user makes
    // once a hidden editor shows.
    if (tab.editorScroll) this.editor.scrollToPosition(tab.editorScroll);
    this.render({ keepScroll: false });
    const place = tab.readingPlace;
    tab.readingPlace = null;
    if (!this.#follows(tab)) {
      // In a pane of another width the same distance from the top is another part of the text.
      // So it is while the heights above are guessed.
      if (tab.mode === 'read' && tab.readerScroll && place && (place.width !== this.reader.clientWidth || this.page?.long)) this.#returnTo(place);
      else this.reader.scrollTop = tab.readerScroll;
    }
    if (tab.goTo) this.goTo(tab.goTo);
    tab.goTo = null;
    this.page?.drawNear();
    this.#loading = false;
    this.trackPosition();
  }

  /** A log never shows the editor, so its text does not go there. */
  #editorStateOf(tab) { return this.editor.createState(tab.doc.readOnly ? '' : tab.doc.text, tab.doc); }

  #follows(tab) { return tab.doc.kind === 'log' && tab.followsEnd; }

  /** Saved as another kind of file: the undo history stays. */
  kindChanged() {
    this.editor.setKind(this.shown.doc.kind);
    if (this.shown.mode !== 'read') this.editor.setMode(this.shown.mode);
    this.render();
  }

  /** The document's text was replaced (reload, external change): a fresh editor state, no history, and the caret where it was in the text. */
  documentReplaced(tab, how) {
    if (how) { this.#putBack(tab, how.editor); if (!how.compared) this.wb.act(tab.lines.catchUp()); return; }
    const { state } = this.editorOf(tab);
    tab.doc.typed = [];
    tab.editorState = state && withSelectionOf(this.#editorStateOf(tab), state);
    tab.savedEditor = null;
    tab.fitMode();
    if (tab !== this.shown) return;
    this.#showReplaced(tab);
    this.wb.act(tab.lines.catchUp());
  }

  /**
   * A place, or all of the file, was put back: undo still takes back what was typed before that. `before` is what
   * `editorOf` gave before the step that is being taken back.
   */
  #putBack(tab, before) {
    const { doc } = tab;
    tab.fitMode();
    const { state } = this.editorOf(tab);
    if (before?.state?.doc.toString() === doc.text) {
      // The file may have been closed and opened again since.
      tab.editorState = ownerOf(before.state) === doc ? withSelectionOf(before.state, state) : this.editor.revive(serializeState(before.state), doc);
      doc.typed = before.typed;
    }
    else tab.editorState = state && !doc.readOnly ? withText(state, doc.text) : null;
    if (tab === this.shown) this.#showReplaced(tab);
  }

  /** The state with the new text takes the place of the one on screen, and the same lines stay in view. */
  #showReplaced(tab) {
    tab.editorState ??= this.#editorStateOf(tab);
    const top = tab.mode === 'read' ? 0 : follower(this.editor.text, tab.editorState.doc.toString())(this.editor.topPosition());
    this.#loading = true;
    this.editor.restore(tab.editorState, tab.mode === 'read' ? tab.lastEditMode : tab.mode);
    if (top) this.editor.scrollToPosition(top);
    this.#loading = false;
    this.render();
  }

  /** A file that was removed is back, in a new tab: what was typed in it before can be undone again. */
  resume(tab, before) { if (before.state?.doc.toString() === tab.doc.text) this.#putBack(tab, before); }

  /** The editor of a tab as it is, to go back to. */
  editorOf(tab) { return { state: tab === this.shown ? this.editor.state : tab.editorState, typed: [...tab.doc.typed] }; }

  // ---------------------------------------------------------------- rendering

  render({ keepScroll = true } = {}) {
    const tab = this.shown;
    if (!tab) return;
    clearTimeout(this.#renderTimer);
    // The page is hidden: only the outline follows the text. setMode draws the page when it shows.
    if (tab.mode === 'edit' || tab.mode === 'source') {
      this.page?.pause();
      tab.outline = tab.doc.kind === 'markdown' ? outlineOf(tab.doc.text, { allowRemote: tab.remote }) : [];
      return;
    }
    if (this.#isDrawn(tab)) { this.page?.drawNear(); this.#markPage(); return; }
    // Of another document, marks go at once. Of this one they stay until the new text was compared.
    if (this.#drawn?.doc !== tab.doc) this.#changes.clear();
    this.#clearNotes();
    if (tab.doc.kind === 'markdown') this.#drawPage(tab, keepScroll); else this.#drawFile(tab, keepScroll);
    if (this.#shownChanges) this.#drawChanges(); else { this.#noteNow(); this.#markPage(); }
  }

  #drawPage(tab, keepScroll) {
    const before = this.#drawn;
    this.#drawn = this.#drawnFrom(tab);
    const { version: _, text, ...how } = this.#drawn;
    const sameHow = !!before && Object.keys(how).every((key) => how[key] === before[key]);
    const { scrollTop } = this.reader;
    // At the very top what comes in above is to be seen.
    const keeps = keepScroll && scrollTop > 0 && before?.doc === tab.doc && this.page && this.reader.clientHeight;
    const moved = keeps && sameHow ? this.page.hold() : null;
    const place = keeps && !sameHow && before.text === text ? this.#place() : null;
    this.page ??= new Page(this.article, this.reader, {
      drawn: (element) => {
        this.wb.act(resolveImages(element, this.#drawn.path, this.wb));
        this.wb.act(renderDiagrams(element, this.#drawn.dark));
        if (this.#shownChanges) this.#changes.drawPart(this.page, this.page.parts.find((part) => part.element === element));
        this.drawNotes();
      },
      learned: () => this.#pageLearned(),
    });
    this.page.show(text, { allowRemote: tab.remote, canRun: this.#drawn.canRun, base: tab.doc.link }, sameHow);
    if (place) this.#returnTo(place);
    else if (moved) this.#bring(() => this.reader.getBoundingClientRect().top + moved(), 0);
    else if (keepScroll) this.reader.scrollTop = scrollTop;
    // Without the scroll to keep, the caller sets it first.
    if (keepScroll) this.page.drawNear();
  }

  /** The outline and the banner, as far as the page has been read. */
  #pageLearned() {
    const tab = this.shown;
    if (tab?.doc !== this.#drawn.doc) return;
    const { outline, blocked } = this.page;
    if (outline && outline !== tab.outline) tab.outline = outline;
    tab.blocked = blocked;
  }

  #drawFile(tab, keepScroll) {
    this.page?.pause();
    this.page = null;
    this.#changes.clear();
    this.#drawn = this.#drawnFrom(tab);
    const scroll = this.reader.scrollTop;
    const { fragment, outline, blocked } = renderDocument(tab.doc, { allowRemote: tab.remote, canRun: this.#drawn.canRun });
    this.article.classList.remove('long');
    this.article.replaceChildren(fragment);
    // At once when the library is here, so the page is as long as it was before the scroll is put back.
    renderMath(this.article);
    tab.outline = outline;
    tab.blocked = blocked;
    if (this.#follows(tab)) this.reader.scrollTop = this.reader.scrollHeight;
    else if (keepScroll) this.reader.scrollTop = scroll;
    resolveImages(this.article, tab.doc.path, this.wb);
    renderDiagrams(this.article, this.dark);
    drawFile(this.article, tab.doc);
  }

  /** Everything the page depends on, except what styles alone change. The welcome page has another text in another language, not another version. */
  #drawnFrom({ doc, remote }) {
    return { doc, version: doc.version, text: doc.text, kind: doc.kind, path: doc.path, link: doc.link, remote, canRun: this.wb.canRun(doc), dark: this.dark, language: currentLanguage() };
  }

  /** An image that was not there is looked for again. */
  #isDrawn(tab) {
    const now = this.#drawnFrom(tab);
    return !!this.#drawn && Object.keys(now).every((key) => now[key] === this.#drawn[key]) && !this.article.querySelector('.image-chip.missing');
  }

  // ---------------------------------------------------------------- what changed since it was seen

  get #lineChanges() { return this.wb.prefs.values.lineChanges ? this.shown?.lines.result : null; }

  /** The changes, while the page shows the text they were found in. */
  get #shownChanges() {
    const result = this.#lineChanges;
    return result && this.#drawn?.doc === this.shown.doc && result.version === this.#drawn.version ? result : null;
  }

  /** New marks, or none. Each side takes them only while it shows the text they were made from; until then it keeps its own. */
  markLines() {
    const { doc } = this.shown;
    const result = this.#lineChanges;
    // A log is never in the editor.
    if (!doc.readOnly && (!result || result.version === doc.version)) this.editor.setLineMarks(result?.changes ?? []);
    if (!result || this.#shownChanges) this.#drawChanges();
  }

  /** Draws the changes anew; what is being read stays where it is. At the very top what comes in above is to be seen. */
  #drawChanges() {
    this.cell = null;
    const place = this.reader.scrollTop > 0 && this.reader.clientHeight ? this.#held() : null;
    if (this.#shownChanges) this.#changes.draw(this.shown.lines, this.#drawn.doc, this.page); else this.#changes.clear();
    if (place) { const moved = place(); if (moved) this.reader.scrollTop += moved; }
    // What was put in or taken out cut the text in other pieces.
    this.#noteNow();
    this.#markPage();
  }

  // ---------------------------------------------------------------- remarks

  #clearNotes() {
    cancelAnimationFrame(this.#noting);
    this.#noting = 0;
    this.#notes.clear();
  }

  /** The remarks on the shown document, once it is known where they are in the text on the page. */
  #noteNow() {
    this.#clearNotes();
    const doc = this.shown?.doc;
    if (!canNote(doc) || this.#drawn?.doc !== doc || !this.wb.notes.mine.length) return;
    const places = this.wb.notes.placesIn(doc.path, this.#drawn.text);
    if (places) this.#notes.draw(this.wb.notes.mine.filter(({ id, state }) => state !== 'solved' && places[id]), places, doc, this.page);
  }

  /** Before the next frame: parts of a long page come one after another. */
  drawNotes() {
    if (this.#noting || !this.wb.notes.mine.length) return;
    this.#noting = requestAnimationFrame(() => { this.#noting = 0; this.#noteNow(); this.#markPage(); });
  }

  /** They are others, or somewhere else. */
  notesChanged() {
    if (!this.wb.notes.mine.length && !this.#notes.pins.length) return;
    this.#noteNow();
    this.#markPage();
  }

  /** What a remark would be about: the selection, or the change the user went to. Null when that is nothing. */
  get noteTarget() {
    const tab = this.shown;
    if (!canNote(tab.doc)) return null;
    const inPage = tab.mode === 'read' || (tab.mode === 'split' && this.article.contains(window.getSelection().anchorNode));
    const selected = inPage ? targetOnPage(this.article, tab, this.page) : targetInSource(this.editor, tab);
    if (selected) return selected;
    const { lines } = tab;
    const change = lines.at === null || !this.#shownChanges || tab.mode !== 'read' ? null : lines.result.changes[lines.at];
    if (!change) return null;
    const { left } = this.article.getBoundingClientRect();
    const { top, bottom } = this.#changes.groupOf(lines.at)?.box() ?? this.reader.getBoundingClientRect();
    return targetOnChange(change, tab, { left: left + 40, top, bottom });
  }

  noteOnCell(cell) { return canNote(this.shown.doc) ? targetOnCell(cell, this.shown, this.page) : null; }

  /** Remembers where the text at the top is; the answer gives how far it moved. */
  #held() {
    if (this.page) return this.page.hold();
    const { left, top, width } = this.reader.getBoundingClientRect();
    const caret = document.caretPositionFromPoint?.(left + width / 2, top + 8);
    if (!caret || !this.article.contains(caret.offsetNode)) return null;
    // A range moves along when text around it is cut in pieces.
    const range = document.createRange();
    range.setStart(caret.offsetNode, caret.offset);
    const at = () => (range.getClientRects()[0] ?? range.startContainer.parentElement.getBoundingClientRect()).top;
    const before = at();
    return () => at() - before;
  }

  /** Opens or closes the earlier text of a place, by a click on its bar or its line. */
  toggleChange(key) {
    const { lines } = this.shown;
    lines.toggle(key);
    this.#drawChanges();
  }

  toggleOriginals() {
    const { lines } = this.shown;
    lines.originals = !lines.originals;
    lines.opened.clear();
    this.#drawChanges();
  }

  /** Enter, at the place the user went to. */
  openChange() {
    const { lines } = this.shown;
    const group = lines.at === null || !this.#shownChanges ? null : this.#changes.groupOf(lines.at);
    if (!group?.opens) return false;
    const [cell] = this.#changes.cellsOf(lines.at);
    if (cell && !lines.isOpen(group.key)) this.showCell(cell); else this.toggleChange(group.key);
    return true;
  }

  showCell(cell) {
    const { left, top, bottom } = cell.getBoundingClientRect();
    const now = [...cell.childNodes].filter((node) => !node.classList?.contains('cell-was')).map((node) => node.textContent).join('');
    this.cell = { was: cell.dataset.was, now, box: { left, top, bottom }, element: cell };
  }

  /** Shows a change and marks it as the one looked at. `next`: after the one before it was put back. */
  goToChange(place, { next = false } = {}) {
    const tab = this.shown;
    // Beside the source only the mark moves on.
    if (next && tab.mode !== 'read') { tab.lines.at = place; this.#markPage(); return; }
    if (tab.mode !== 'read') { this.setMode('read', () => this.goToChange(place)); return; }
    const { lines } = tab;
    this.reader.focus({ preventScroll: true });
    const change = lines.result?.changes[place];
    if (!change || lines.offPage) return;
    lines.at = place;
    // Its part of a long page may still be to draw.
    this.page?.fillAt(change.start);
    const group = this.#changes.groupOf(place);
    if (!group) { this.#markPage(); this.wb.notify(t('Este cambio no está en la vista de lectura. Míralo en el código fuente.')); return; }
    const view = this.reader.getBoundingClientRect();
    this.#layOut(group.part);
    const { top, bottom } = group.box();
    if (top < view.top + 40 || bottom > view.bottom - 40) this.#bring(() => group.box().top, Math.max(40, (view.height - (bottom - top)) / 3), group.part);
    this.#markPage();
    const [cell] = next ? [] : this.#changes.cellsOf(place);
    // Once the page has come to rest there.
    if (cell && !lines.isOpen(group.key)) requestAnimationFrame(() => requestAnimationFrame(() => { if (this.shown === tab && lines.at === place && cell.isConnected) this.showCell(cell); }));
  }

  /** In the source, where every change has a line. */
  showInSource() {
    const { lines } = this.shown;
    const line = lines.result.changes[lines.at ?? 0]?.start ?? 0;
    this.setMode('source', () => this.editor.scrollToLine(line, true));
  }

  /** Draws the bars beside what changed, the lines of code in their colour, and the place looked at. */
  #markPage() {
    const lines = this.#shownChanges && this.shown.lines;
    const groups = lines && this.article.clientHeight ? this.#changes.groups : [];
    const pins = this.article.clientHeight ? this.#notes.pins : [];
    this.#spots = [];
    if (!groups.length && !pins.length) { this.marksLayer.replaceChildren(); this.#placeBacks(); return; }
    const origin = this.marksLayer.getBoundingClientRect();
    const { left, right } = this.article.getBoundingClientRect();
    const { paddingLeft, paddingRight } = getComputedStyle(this.article);
    const [from, to] = [left + parseFloat(paddingLeft) - origin.left, right - parseFloat(paddingRight) - origin.left];
    const measured = this.page?.long ? new Set([...this.page.measured()].map((part) => part.element)) : null;
    const view = this.reader.getBoundingClientRect();
    const nodes = [];
    const near = new Set();
    const restorable = lines && this.wb.changes.canRestore(lines.result);
    const put = (node, className, x, width, top, bottom) => {
      node.className = className;
      Object.assign(node.style, { left: `${x}px`, top: `${top - origin.top}px`, height: `${bottom - top}px`, ...(width && { width: `${width}px` }) });
      nodes.push(node);
    };
    for (const group of groups) {
      if (measured && !measured.has(group.part)) continue;
      const { top, bottom, lines: whole } = group.box();
      const here = lines.at !== null && group.places.includes(lines.at);
      if (bottom > view.top - view.height && top < view.bottom + view.height) near.add(group);
      if (restorable) for (const unit of group.units) {
        const box = unit.box === group.box ? { top, bottom } : unit.box();
        const { oldStart, start } = unit.change ?? this.shown.lines.result.changes[unit.places[0]];
        this.#spots.push({ id: `${group.key} ${oldStart} ${start}`, unit, top: box.top - origin.top, bottom: box.bottom - origin.top });
      }
      if (group.kind === 'deleted' || group.kind === 'hidden') { if (here) put(document.createElement('div'), 'change-here', from - 6, to - from + 12, top, bottom); continue; }
      if (whole) put(document.createElement('div'), `change-lines change-lines-${group.kind}`, from, to - from, top, bottom);
      if (here) put(document.createElement('div'), 'change-here', from - 6, to - from + 12, top, bottom);
      const bar = document.createElement(group.opens ? 'button' : 'div');
      if (group.opens) {
        const open = lines.isOpen(group.key);
        Object.assign(bar, { type: 'button', tabIndex: -1 });
        bar.dataset.key = group.key;
        bar.dataset.tip = t(open ? 'Ocultar el texto anterior' : 'Ver el texto anterior');
        bar.setAttribute('aria-label', bar.dataset.tip);
        bar.setAttribute('aria-expanded', open);
      }
      put(bar, `git-mark git-mark-${group.kind}`, from - 9, 0, top, bottom);
    }
    this.#side = to;
    this.#pinned = pins.map(({ box }) => box().top - origin.top);
    /** How many numbers stand at a height already. */
    const beside = new Map();
    for (const { note, part, box } of pins) {
      if (measured && !measured.has(part)) continue;
      const { top } = box();
      const row = Math.round(top / 20);
      const before = beside.get(row) ?? 0;
      beside.set(row, before + 1);
      const pin = Object.assign(document.createElement('button'), { type: 'button', tabIndex: -1, textContent: note.id });
      pin.dataset.note = note.id;
      pin.dataset.tip = t('Ver esta nota');
      pin.setAttribute('aria-label', t('Nota %d', note.id));
      put(pin, this.wb.notes.open && this.wb.notes.current === note.id ? 'note-pin current' : 'note-pin', to + 6 + before * 20, 0, top, top + 18);
    }
    this.marksLayer.replaceChildren(...nodes);
    this.#placeBacks();
    if (near.size) this.#changes.paint((group) => near.has(group));
  }

  // ---------------------------------------------------------------- putting a place back

  /** Where the text ends at the right, and the tops of the numbers of remarks beside it. */
  #side = 0;
  #pinned = [];

  /** The spot gone to with F8: of a table its first row that is still to be looked at. */
  get #current() {
    const at = this.shown?.lines.at ?? null;
    return at === null ? null : this.#spots.find(({ unit }) => unit.places.includes(at)) ?? null;
  }

  #spotAt(clientY) {
    const y = clientY - this.marksLayer.getBoundingClientRect().top;
    return this.#spots.find(({ top, bottom }) => top <= y && y <= bottom) ?? null;
  }

  #placeBacks() {
    const known = (id) => this.#spots.find((spot) => spot.id === id);
    const shown = new Set([this.#current, known(this.#pointed), known(this.#focused)].filter(Boolean));
    const at = this.shown?.lines.at ?? null;
    const backs = [...shown].sort((a, b) => a.top - b.top).map(({ id, unit, top, bottom }) => {
      // In the middle of a line or a row, at the top of anything higher; under the number of a remark.
      let y = bottom - top < 64 ? (top + bottom - BACK_HEIGHT) / 2 : top + 2;
      for (const pin of this.#pinned) if (y < pin + 20 && y + BACK_HEIGHT > pin) y = pin + 21;
      const place = unit.places.includes(at) ? at : unit.places[0];
      return { id, unit, place, left: this.#side + 9, top: y };
    });
    if (backs.length || this.backs.length) this.backs = backs;
  }

  /**
   * The pointer is at a height of the page, or away (null). The place it was on is remembered, not where it is: when the
   * text moves under it, the button goes along with its place instead of standing for another one.
   */
  pointAt(clientY) {
    // Until the marks are made again after typing.
    if (clientY !== null && !this.#spots.length) return;
    const id = clientY === null ? null : this.#spotAt(clientY)?.id ?? null;
    if (id === this.#pointed) return;
    this.#pointed = id;
    this.#placeBacks();
  }

  /** The focus is on something in the page, on the button of a place, or elsewhere (null). */
  focusAt(node) {
    const id = node?.dataset.back ?? (node && this.article.contains(node) ? this.#spotAt(node.getBoundingClientRect().top + 2)?.id : null) ?? null;
    if (id === this.#focused) return;
    this.#focused = id;
    this.#placeBacks();
  }

  /** The place under the pointer, or without one that gone to: `{ unit, place, key, opens, box }`; null where nothing changed. */
  placeAt(clientY = null) {
    const spot = clientY === null ? this.#current : this.#spotAt(clientY);
    if (!spot) return null;
    const { unit } = spot;
    const { at } = this.shown.lines;
    const place = unit.places.includes(at) ? at : unit.places[0];
    const { key, opens } = this.#changes.groupOf(place);
    return { unit, place, key, opens: opens && !unit.change && !this.#changes.cellsOf(place).length, box: unit.box() };
  }

  scheduleRender() {
    clearTimeout(this.#renderTimer);
    const mode = this.shown.mode;
    this.#renderTimer = setTimeout(() => this.render(), mode === 'read' ? 30 : mode === 'split' ? 140 : 280);
  }

  showRemoteImages() {
    this.shown.remote = true;
    this.render();
  }

  // ---------------------------------------------------------------- modes and navigation

  /** Files that are not Markdown have no line numbers on the page; their text is laid out evenly. */
  readerTopLine(below = 16) {
    if (this.shown.doc.kind !== 'markdown') return Math.round(this.reader.scrollTop / this.reader.scrollHeight * this.editor.view.state.doc.lines);
    const found = this.page?.above(this.reader.getBoundingClientRect().top + below);
    return found ? found.block.lineOf(found.node) : 0;
  }

  /**
   * Scrolls until what `top` measures is `offset` below the reader's edge. The far parts of a long
   * text have a guessed height until they are near the screen (styles.css, .chunk and .part): what
   * comes into view moves it, for a few frames. `node`: what is brought, or something around it.
   */
  #bring(top, offset, node = null) {
    const tab = this.shown;
    const turn = ++this.#bringing;
    this.#layOut(node);
    const scroll = () => { this.reader.scrollTop += top() - this.reader.getBoundingClientRect().top - offset; };
    scroll();
    if (this.page?.drawNear()) scroll();
    if (!this.page?.long && tab.doc.kind !== 'text' && tab.doc.kind !== 'log') return;
    let frames = 6;
    const follow = () => {
      if (this.shown !== tab || this.#bringing !== turn) return;
      scroll();
      if (--frames) requestAnimationFrame(follow);
    };
    requestAnimationFrame(follow);
  }

  /** Before anything in it is measured: inside of a part that only has its guessed height, places are not where they will be seen. */
  #layOut(node) {
    this.#brought?.classList.remove('laid-out');
    this.#brought = this.page?.long ? node?.closest('.part') : null;
    this.#brought?.classList.add('laid-out');
  }

  #bringNode(node, offset) { this.#bring(() => node.getBoundingClientRect().top, offset, node); }

  scrollReaderToLine(line, offset = 20) {
    if (this.shown.doc.kind !== 'markdown') { this.reader.scrollTop = line / this.editor.view.state.doc.lines * this.reader.scrollHeight; return; }
    const target = this.page?.atLine(line);
    if (target) this.#bringNode(target.node, offset);
    else { this.#bringing++; this.reader.scrollTop = 0; }
  }

  /** Shows a line (see `Tab.goTo`): one to look at is brought up exactly, also in files without line numbers on the page. */
  goTo({ line, exact }) {
    if (this.shown.mode !== 'read') { this.editor.scrollToLine(line, exact); return; }
    if (exact) { this.#bring(() => this.#topOf(line), 20, this.shown.doc.kind === 'markdown' ? this.page.atLine(line)?.node : null); return; }
    // Within what `readerTopLine` takes for the top, or each visit would begin a block earlier.
    this.scrollReaderToLine(line, 12);
  }

  /** Where a line of the source begins on the page. */
  #topOf(line) {
    const { kind } = this.shown.doc;
    if (kind === 'markdown') {
      const found = this.page.atLine(line);
      if (!found) return this.article.getBoundingClientRect().top;
      const { top, height } = found.node.getBoundingClientRect();
      const { line: from, end = Number(from) + 1 } = found.node.dataset;
      const share = (line - found.block.lineOf(found.node)) / (end - from);
      // A long block, such as code, is gone into.
      return height > this.reader.clientHeight / 2 ? top + Math.min(share, 1) * height : top;
    }
    if (kind === 'csv' || kind === 'tsv') return ([...this.article.querySelectorAll('tr')].at(line) ?? this.article).getBoundingClientRect().top;
    // A drawing or a document: its lines are not on the page.
    if (kind === 'svg' || kind === 'notebook') return this.article.getBoundingClientRect().top;
    // Its first character, in the block of lines it belongs to: the ones around it may have a guessed height.
    const walker = document.createTreeWalker(this.article.querySelector('.plain, .codeblock code'), NodeFilter.SHOW_TEXT);
    let before = line;
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      let at = 0;
      while (before && at < node.data.length) {
        const end = node.data.indexOf('\n', at);
        if (end < 0) break;
        before--;
        at = end + 1;
      }
      if (before || at >= node.data.length) continue;
      const range = document.createRange();
      range.setStart(node, at);
      range.setEnd(node, at + 1);
      return range.getBoundingClientRect().top;
    }
    return this.article.getBoundingClientRect().top;
  }

  /** Puts Markdown at the caret; from the reading view, at the line being read. */
  insert(markdown) {
    const tab = this.shown;
    if (tab.mode === 'read') this.setMode('edit');
    requestAnimationFrame(() => { if (this.shown === tab) this.editor.insert(markdown); });
  }

  /** The whole text gives way to another, as one step that can be undone. */
  replaceText(text) {
    this.editor.replace(text);
    this.render();
  }

  /** `then`: instead of going to where reading was, once the mode is on screen. */
  setMode(next, then = null) {
    const tab = this.shown;
    next = allowedMode(tab.doc.kind, next, tab.doc.fixed);
    // A blank tab has nothing to show in another way.
    if (next === tab.mode || hasNoText(tab.doc)) return;
    const anchor = tab.mode === 'read' ? this.readerTopLine() : this.editor.topLine();
    const previous = tab.mode;
    tab.mode = next;
    if (next === 'edit' || next === 'source') tab.lastEditMode = next;
    if (next !== 'read') this.editor.setMode(next);
    if (next === 'read' || next === 'split') this.render();
    requestAnimationFrame(() => {
      // Another tab came on screen within the frame: this place belongs to the one that left.
      if (this.shown !== tab) return;
      if (then) then();
      else if (next === 'read') {
        this.scrollReaderToLine(anchor);
        this.reader.focus({ preventScroll: true });
      } else {
        if (previous === 'read') this.editor.scrollToLine(anchor);
        if (next === 'split') this.scrollReaderToLine(this.editor.topLine());
        this.editor.focus();
      }
    });
    this.wb.reportLayout();
  }

  toggleEditing() {
    const tab = this.shown;
    if (tab.doc.kind !== 'markdown' || tab.doc.fixed) { this.setMode(tab.mode === 'read' ? 'source' : 'read'); return; }
    this.setMode(tab.mode === 'edit' || tab.mode === 'source' ? 'read' : tab.lastEditMode);
  }

  format(action) {
    if (hasNoText(this.shown.doc)) return;
    if (action === 'undo') return this.editor.undo();
    if (action === 'redo') return this.editor.redo();
    const tab = this.shown;
    if (tab.doc.kind !== 'markdown' || tab.doc.fixed) return;
    if (tab.mode === 'read') this.setMode('edit');
    // Only on the tab it was asked for (the frozen check is the editor's own, see editor.js).
    requestAnimationFrame(() => { if (this.shown === tab) this.editor.format(action); });
  }

  /** A new note opens in edit mode with the caret at the end. */
  startNote() {
    this.editor.view.dispatch({ selection: { anchor: this.editor.view.state.doc.length } });
    this.editor.focus();
  }

  navigate(item) {
    const mode = this.shown.mode;
    this.currentHeading = item.index;
    if (mode === 'read' || mode === 'split') {
      this.page.atLine(item.line);
      const target = (item.id && this.page.named(item.id)) || this.page.heading(item.index);
      if (target) this.#bringNode(target, 18);
    }
    if (mode !== 'read') {
      this.editor.scrollToLine(item.line);
      this.editor.focus();
    }
  }

  /** Follows a link inside the page. */
  goToName(id) {
    const find = (name) => (this.page ? this.page.named(name) : this.article.querySelector(`[id="${CSS.escape(name)}"]`));
    const target = find(id) ?? find(id.toLowerCase());
    if (target) this.#bringNode(target, 18);
  }

  navigateRelative(delta) {
    const outline = this.shown.outline;
    if (!outline.length) return;
    const index = this.currentHeading ?? (delta > 0 ? -1 : outline.length);
    this.navigate(outline[Math.min(outline.length - 1, Math.max(0, index + delta))]);
  }

  trackPosition() {
    const tab = this.shown;
    if (!tab) return;
    let active = null;
    let progress = 0;
    if (tab.mode === 'read') {
      // Just past where a jump to a heading puts it.
      const above = this.page ? this.page.headingAbove(this.reader.getBoundingClientRect().top + 30) : null;
      active = above === undefined ? this.currentHeading : above;
      const max = this.reader.scrollHeight - this.reader.clientHeight;
      progress = max > 1 ? this.reader.scrollTop / max : 1;
    } else {
      const line = this.editor.topLine();
      tab.outline.forEach((item) => { if (item.line <= line) active = item.index; });
      progress = this.editor.progress();
    }
    if (active === null && tab.outline.length) active = tab.outline[0].index;
    this.progress = progress;
    this.currentHeading = active;
  }

  toggleTask(line) {
    if (this.shown.doc.earlier) return;
    this.editor.toggleTask(line);
    this.render();
  }

  // ---------------------------------------------------------------- find

  showFind() {
    if (this.shown.history) { this.shown.history.find(); return; }
    if (this.shown.doc.origin === 'blank' || this.shown.doc.viewer) return;
    if (this.shown.mode !== 'read') { this.editor.find(); return; }
    this.findOpen = true;
    this.findRequests++;
  }

  /** The last reading-mode hit: its offset, valid for the same term in the same text of this tab. */
  #findHit = null;
  /** The range marked for that hit. */
  #findRange = null;

  /**
   * Finds `term` in the page, after (or before) the last hit, wrapping around. The page is
   * searched itself: window.find also matches the find box, which comes first in the document.
   */
  findInReader(term, backwards = false) {
    this.clearFindHit();
    if (!term) { this.findStatus = ''; return false; }
    this.page?.finish();
    const nodes = [];
    let text = '';
    // Not in what the text was before.
    const walker = document.createTreeWalker(this.article, NodeFilter.SHOW_TEXT, (node) => (node.parentElement.closest('.was, .gone, .cell-was, .row-was') ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT));
    for (let node = walker.nextNode(); node; node = walker.nextNode()) { nodes.push({ node, start: text.length }); text += node.data; }
    // Matched on the text itself, so offsets and lengths are the page's even where case folding
    // changes a character's length (İ).
    const pattern = new RegExp(term.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'giu');
    const matches = [...text.matchAll(pattern)].map((match) => ({ start: match.index, end: match.index + match[0].length }));
    if (!matches.length) { this.findStatus = t('Sin resultados'); return false; }
    const last = this.#findHit?.text === text && this.#findHit.term === term ? this.#findHit.start : null;
    const match = backwards
      ? (last === null ? matches.at(-1) : matches.findLast((m) => m.start < last) ?? matches.at(-1))
      : (last === null ? matches[0] : matches.find((m) => m.start > last) ?? matches[0]);
    this.#findHit = { text, term, start: match.start };
    // The text node a match starts in, and the one its last character is in.
    const point = (offset, within) => {
      const { node, start: from } = nodes.findLast((item) => (within ? item.start < offset : item.start <= offset));
      return [node, offset - from];
    };
    const range = document.createRange();
    range.setStart(...point(match.start, false));
    range.setEnd(...point(match.end, true));
    // A highlight survives the focus going back to the find box; a selection would not.
    if (globalThis.CSS?.highlights) { setHighlight(range, this.#findRange); this.#findRange = range; }
    else { const selection = window.getSelection(); selection.removeAllRanges(); selection.addRange(range); }
    const box = range.getBoundingClientRect();
    const view = this.reader.getBoundingClientRect();
    if (box.top < view.top || box.bottom > view.bottom) this.#bring(() => range.getBoundingClientRect().top, view.height / 3, range.startContainer.parentElement);
    this.findStatus = '';
    return true;
  }

  /** Takes the last hit's mark away (no result, a new search, the find bar closed). */
  clearFindHit() {
    if (globalThis.CSS?.highlights) { setHighlight(null, this.#findRange); this.#findRange = null; }
    else if (this.article?.contains(window.getSelection()?.anchorNode)) window.getSelection().removeAllRanges();
  }

  findNext(backwards = false) {
    if (this.shown.mode === 'read') { this.findInReader(this.findTerm, backwards); return; }
    if (backwards) this.editor.findPrevious(); else this.editor.findNext();
  }

  findTerm = $state('');
}

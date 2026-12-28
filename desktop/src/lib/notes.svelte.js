// Remarks on documents and handing them to an AI (inbox.rs keeps them): what is written, where each
// belongs in the text as it is now, who can take them, and what became of the last ones handed on.

import { tick } from 'svelte';
import { currentLanguage, t } from '../i18n.svelte.js';
import { fileName } from './fileTypes.js';
import { merged } from './merged.js';

/** After this long without a sign from the AI something is said, ms. */
export const PATIENCE = { taken: 30_000, confirmed: 180_000, working: 600_000 };
/** What came to rest just now may still say that it received something. */
const JUST = 10_000;

const nameOf = (path) => (/^[a-z]:|^\\\\/i.test(path) ? path.replaceAll('/', '\\').toLowerCase() : path);
export const samePath = (a, b) => !!a && !!b && nameOf(a) === nameOf(b);
const within = (path, folder) => samePath(path, folder) || nameOf(path).startsWith(nameOf(folder).replace(/[\\/]$/, '') + (nameOf(folder).includes('\\') ? '\\' : '/'));

export const isPending = ({ state }) => state === 'sent' || state === 'got';

/**
 * What became of the remarks that were handed on, from what is known now: null when none are under way.
 * `kind`: 'sending' (nobody took it yet, one waits), 'queued' (it takes it when its work is done),
 * 'taken' (it has it and has not said so), 'working', and what has to be told: 'missed' (nobody took
 * it), 'unconfirmed' (taken, but never said to be received), 'stopped' (received, then it stopped),
 * 'quiet' (no sign for long). Received is only what the AI said it received.
 */
export function progressOf(notes, sessions, untaken, now) {
  const pending = notes.filter(isPending);
  if (!pending.length) return null;
  const [first] = pending;
  const session = sessions.find(({ key }) => key === first.to);
  const presence = session?.presence ?? 'away';
  const since = Math.max(...notes.filter(({ batch }) => batch === first.batch).map(({ at }) => at));
  const left = { left: pending.length, name: first.toName, ids: pending.map(({ id }) => id) };
  const isWaiting = untaken.includes(first.batch);
  if (presence === 'unknown') return { kind: 'looking', ...left };
  if (isWaiting) {
    if (presence === 'away') return { kind: 'missed', ...left };
    if (presence === 'busy') return { kind: 'queued', ...left };
    return { kind: now - Math.max(since, session.at) > PATIENCE.taken ? 'missed' : 'sending', ...left };
  }
  const received = pending.some(({ state }) => state === 'got') || notes.some((note) => note.batch === first.batch && !isPending(note));
  // It came to rest again after it had them.
  const rested = presence === 'waiting' && session.at > since && now - session.at > JUST;
  if (presence === 'away' || rested) return { kind: received ? 'stopped' : 'unconfirmed', ...left };
  if (!received) return { kind: now - Math.max(since, session.at) > PATIENCE.confirmed ? 'unconfirmed' : 'taken', ...left };
  return { kind: now - since > PATIENCE.working ? 'quiet' : 'working', ...left };
}

/** Kinds of progress after which it is up to the user. */
export const hasFailed = (kind) => ['missed', 'unconfirmed', 'stopped', 'quiet'].includes(kind);

/**
 * Who gets the remarks: the one chosen for the folder while it is there; the only one there is when it
 * works in this folder; otherwise nobody, and the user chooses.
 */
export function targetOf(sessions, chosen, folder) {
  const there = sessions.filter(({ presence }) => presence === 'waiting' || presence === 'busy');
  const own = there.find(({ key }) => key === chosen);
  if (own) return own;
  const [only] = there;
  return there.length === 1 && !!folder && (within(only.cwd, folder) || within(folder, only.cwd)) ? only : null;
}

const none = { rev: 0, connected: false, notes: [], draft: null, targets: {}, sessions: [], untaken: [] };

export class Notes {
  book = $state.raw(none);
  /** The column beside the text is open. */
  open = $state(false);
  /** The remark gone to last. */
  current = $state(null);
  /** The one being written: where its window goes, `{ left, top, bottom }`; null while it is closed. */
  writing = $state.raw(null);
  /** By file: `{ text, places, missing }`, where its remarks are in that text. */
  #found = $state.raw(new Map());
  /** Counts on while something is under way, for what is told after a while. */
  now = $state(Date.now());
  /** How to connect an AI is shown. */
  connecting = $state(false);
  #saving = null;
  /** What was typed last, `{ words, kept }`: a look at the book that began before it was kept does not put older words back. */
  #typed = null;
  #wb;

  constructor(workbench) { this.#wb = workbench; }

  get lang() { return currentLanguage() === 'zh-Hans' ? 'zh' : 'en'; }

  /** Those of the open folder and of the files on screen; the others wait until their folder is open. */
  mine = $derived.by(() => {
    const { folder, tabs } = this.#wb;
    return this.book.notes.filter(({ file }) => (folder && within(file, folder.path)) || tabs.some(({ doc }) => samePath(doc.path, file)));
  });
  elsewhere = $derived(this.book.notes.filter((note) => note.state !== 'solved').length - this.mine.filter((note) => note.state !== 'solved').length);
  drafts = $derived(this.mine.filter(({ state }) => state === 'draft'));
  /** Not solved: the number on the button. */
  count = $derived(this.mine.filter(({ state }) => state !== 'solved').length);
  answered = $derived(this.mine.filter(({ state }) => state === 'replied').length);
  progress = $derived(progressOf(this.mine, this.book.sessions, this.book.untaken, this.now));
  sessions = $derived(this.book.sessions.filter(({ presence }) => presence === 'waiting' || presence === 'busy'));
  /** What a session is called; of several with one name also since when they are open. */
  nameOf({ name, since }) {
    if (this.sessions.filter((other) => other.name === name).length < 2) return name;
    return t('%s, abierta a las %s', name, new Date(since).toLocaleTimeString(currentLanguage(), { hour: '2-digit', minute: '2-digit' }));
  }
  /** Sessions from before the app started: whether they are still there is known in a moment. */
  looking = $derived(!this.sessions.length && this.book.sessions.some(({ presence }) => presence === 'unknown'));
  /** What an AI is chosen for. */
  folder = $derived(this.#wb.folder?.path ?? (this.mine[0]?.file.replace(/[\\/][^\\/]*$/, '') || null));
  target = $derived(targetOf(this.book.sessions, this.book.targets[this.folder], this.folder));
  /** The user has to do with an AI: only then something shows by itself. */
  engaged = $derived(this.book.connected || this.book.notes.length > 0 || !!this.book.draft || this.#wb.changes.files.length > 0);
  /** There is something for the column to show. */
  any = $derived(this.mine.length > 0 || !!this.book.draft?.words.trim());

  refresh = merged(async () => {
    // What is found from here on has the words that were kept.
    if (this.#typed?.kept) this.#typed = null;
    const book = await this.#wb.invoke('notes_overview', { lang: this.lang });
    if (!book.draft) this.#typed = null;
    if (this.#typed) book.draft.words = this.#typed.words;
    if (JSON.stringify(book) !== JSON.stringify(this.book)) this.book = book;
    this.now = Date.now();
    await this.locate();
  });

  // ---------------------------------------------------------------- where they are now

  /** Where the remarks of a file are in `text`; null until that was looked up. */
  placesIn(path, text) {
    const found = this.#found.get(nameOf(path));
    return found?.text === text ? found.places : null;
  }

  /** What is known of one remark: where it is and what stands there, or that the file is gone. */
  placeOf({ id, file }) {
    const found = this.#found.get(nameOf(file));
    return found?.missing ? { missing: true } : found?.places[id] ?? null;
  }

  /** Looks up every remark in the text its file has: the one on screen, or the one on disk. */
  locate = merged(async () => {
    const files = Map.groupBy(this.mine.filter(({ state }) => state !== 'solved'), ({ file }) => nameOf(file));
    const next = new Map();
    for (const [name, [{ file }]] of files) {
      const before = this.#found.get(name);
      const doc = this.#wb.tabs.find((tab) => samePath(tab.doc.path, file))?.doc;
      let text;
      if (doc?.missing) { next.set(name, { text: null, places: {}, missing: true }); continue; }
      try {
        text = doc ? doc.text : await this.#wb.invoke('read_text', { path: file });
      } catch (error) {
        // It is not a text any more, or cannot be read: as good as gone, until it changes.
        next.set(name, { text: null, places: {}, missing: true });
        continue;
      }
      next.set(name, { text, places: before?.text === text && before.rev === this.book.rev ? before.places : await this.#wb.invoke('locate_notes', { path: file, text }), missing: false, rev: this.book.rev });
    }
    if (next.size || this.#found.size) this.#found = next;
  });

  // ---------------------------------------------------------------- writing one

  /** `target` as `targetOn` gives it (notesOnPage.js). */
  async write(tab, target) {
    const { doc } = tab;
    const started = this.book.draft?.words.trim();
    if (!started) {
      await this.#wb.invoke('begin_note', { path: doc.path, text: doc.text, place: target.place });
      await this.refresh();
    } else if (!samePath(this.book.draft.file, doc.path) || this.book.draft.place.start !== target.place.start) this.#wb.notify(t('Termina primero la nota que tenías a medias.'));
    this.writing = target.box;
  }

  /** What is typed is kept while it is typed. */
  type(words) {
    this.book = { ...this.book, draft: { ...this.book.draft, words } };
    this.#typed = { words, kept: false };
    clearTimeout(this.#saving);
    this.#saving = setTimeout(() => this.#wb.act(this.keep()), 300);
  }

  /** Words that could not be kept are kept the next time. */
  async keep() {
    clearTimeout(this.#saving);
    const typed = this.#typed;
    if (!typed || typed.kept) return;
    await this.#wb.invoke('keep_note_draft', { words: typed.words });
    typed.kept = true;
  }

  #forgetTyped() {
    clearTimeout(this.#saving);
    this.#typed = null;
  }

  /** Closes the window; words stay as a draft. */
  async close() {
    if (!this.writing) return;
    this.writing = null;
    if (this.book.draft?.words.trim()) await this.keep(); else await this.drop();
  }

  async drop() {
    this.#forgetTyped();
    this.writing = null;
    await this.#wb.invoke('drop_note_draft');
    await this.refresh();
  }

  async add() {
    const words = this.book.draft?.words.trim();
    if (!words) return false;
    clearTimeout(this.#saving);
    const { id } = await this.#wb.invoke('add_note', { words });
    this.#forgetTyped();
    this.writing = null;
    this.current = id;
    await this.refresh();
    return true;
  }

  // ---------------------------------------------------------------- one that is there

  /** Waits for something to be done, and shows how it is then. */
  async #then(done) {
    const result = await done;
    await this.refresh();
    return result;
  }

  edit(id, words) { return this.#then(this.#wb.invoke('edit_note', { id, words })); }

  askAgain(id, words) { return this.#then(this.#wb.invoke('ask_again', { id, words })); }

  async solve(id) {
    await this.#then(this.#wb.invoke('solve_note', { id, solved: true }));
    this.#wb.notify(t('Nota %d resuelta', id), { label: t('Deshacer'), run: () => this.reopen(id) });
  }

  reopen(id) { return this.#then(this.#wb.invoke('solve_note', { id, solved: false })); }

  async remove(id) {
    const note = await this.#then(this.#wb.invoke('remove_note', { id }));
    this.#wb.notify(t('Nota borrada'), { label: t('Deshacer'), run: () => this.#then(this.#wb.invoke('restore_note', { note })) });
  }

  /** Shows the place in the document. */
  async goTo(note) {
    this.current = note.id;
    const place = this.placeOf(note);
    if (place?.missing) { this.#wb.notify(t('El archivo ya no está')); return; }
    const known = place && place.standing !== 'lost';
    await this.#wb.openPath(note.file, known ? { line: place.start } : {});
    await tick();
    const tab = this.#wb.tabs.find(({ doc }) => samePath(doc.path, note.file));
    if (tab) this.#wb.paneOf(tab)?.view?.drawNotes();
  }

  /** Shows a remark in the column. */
  show(id) {
    this.open = true;
    this.current = id;
  }

  // ---------------------------------------------------------------- handing on

  choose(key) { return this.#then(this.#wb.invoke('choose_ai', { folder: this.folder, session: key })); }

  /** What the AI reads is the file: what was typed here is saved first. False when that was called off. */
  async #saved(ids) {
    for (const { file } of this.mine.filter(({ id }) => ids.includes(id))) {
      const tab = this.#wb.tabs.find(({ doc }) => samePath(doc.path, file));
      if (tab?.doc.dirty && (!(await this.#wb.save(tab)) || tab.doc.dirty)) return false;
    }
    return true;
  }

  /** The main button: to the AI, or to the clipboard when there is none. After a failure once more. */
  async send() {
    const { progress, drafts, target, sessions } = this;
    if (progress && !hasFailed(progress.kind)) return;
    const ids = progress ? progress.ids : drafts.map(({ id }) => id);
    if (!ids.length) { if (this.any) this.open = true; return; }
    this.open = true;
    if (!sessions.length) { if (!progress) await this.copy(); return; }
    if (!target) { this.#wb.notify(t('Elige primero a qué IA')); return; }
    if (!(await this.#saved(ids))) return;
    await this.#then(this.#wb.invoke('hand_over', { ids, to: target.key, lang: this.lang }));
  }

  async copy() {
    const { progress, drafts } = this;
    const ids = progress ? progress.ids : drafts.map(({ id }) => id);
    if (!ids.length || !(await this.#saved(ids))) return;
    await navigator.clipboard.writeText(await this.#wb.invoke('notes_as_text', { ids, lang: this.lang }));
    await this.#then(this.#wb.invoke('notes_copied', { ids }));
    this.#wb.notify(ids.length === 1 ? t('1 nota copiada: pégala en tu IA') : t('%d notas copiadas: pégalas en tu IA', ids.length));
  }

  // ---------------------------------------------------------------- what an AI asks for

  /** `docdazi open`: who is typing here is not interrupted. `front`: the user is in this window. */
  async openForAi({ path, front }) {
    const { tab } = this.#wb;
    if (samePath(tab?.doc.path, path)) return;
    await this.#wb.openPath(path, { newTab: true, behind: front });
    if (front) this.#wb.notify(t('La IA abrió %s', fileName(path)), { label: t('Ver'), run: () => this.#wb.openPath(path) });
  }
}

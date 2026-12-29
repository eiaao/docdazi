// The files of the working folder that other programs changed since the user looked at them (seen.rs),
// going through their changes one by one, saying "seen", and putting them back to how they were.
//
// "Seen" and whatever is put back are steps that can be taken back, the last one first (`steps`, seen/steps.rs). Ctrl+Z
// takes back what was done last, a step or something typed in the document on screen: both know when they were made.

import { halfWritten } from './document.svelte.js';
import { tick } from 'svelte';
import { t } from '../i18n.svelte.js';
import { fileName, kindOf, knownNames } from './fileTypes.js';
import { generatedFolders } from './folder.svelte.js';
import { merged } from './merged.js';

/** The text of a file goes along with "seen" up to this length; of longer ones none is kept. */
const KEPT = 1 << 20;

const troubles = {
  damaged: () => t('No se pudo leer lo que habías visto de esta carpeta. Se ha apartado y se empieza de nuevo desde ahora.'),
  unwritten: () => t('No se pudo anotar que ya viste lo que guardaste. Puede aparecer como un cambio.'),
  secret: () => t('No se pudo borrar el texto guardado antes de un archivo con claves. Se intentará al volver a abrir la carpeta.'),
  unread: () => t('El texto anterior de un archivo está dañado y no se puede mostrar.'),
};

/** Why only that a file changed can be told, not what it was. */
export const reasonOf = (why) => ({
  secret: t('Puede contener claves, así que no se guarda su texto'),
  large: t('Ocupa más de 1 MB, así que no se guarda su texto'),
  full: t('Las copias de esta carpeta ya ocupan 100 MB'),
  binary: t('No es texto'),
  unread: t('No se pudo leer'),
})[why] ?? '';

/** What the button for the whole file, and the menu of the list, say. Null where there is nothing to go back to. */
export function wholeOf(state, why) {
  if (state === 'new') return t('Eliminar este archivo');
  if (state === 'renamed') return t('Devolverle su nombre');
  if (why) return null;
  return state === 'deleted' ? t('Recuperar este archivo') : t('Restaurar todo el archivo');
}

/** Why something was not put back. Nothing was changed then. */
function refusal({ code, message, readOnly }, path) {
  const name = fileName(path);
  if (code === 'conflict') return t('%s acaba de cambiar otra vez, así que no se tocó. Míralo de nuevo.', name);
  if (code === 'already-exists') return t('%s no se tocó: ya hay otro archivo con ese nombre.', name);
  if (code === 'no-trash') return t('Aquí no hay papelera de reciclaje, así que %s no se eliminó.', name);
  if (code === 'not-trashed') return t('No se pudo mover %s a la papelera de reciclaje, así que sigue en su sitio.', name);
  if (code === 'in-use') return t('Otro programa está usando %s, así que no se tocó.', name);
  if (code === 'half-written') return halfWritten(message);
  if (code === 'permission-denied') return readOnly ? t('%s es de solo lectura, así que no se tocó.', name) : t('No tienes permiso para escribir en %s, así que no se tocó.', name);
  if (code === 'not-in-trash') return t('%s ya no está en la papelera de reciclaje.', name);
  if (code === 'unencodable') return t('El texto anterior de %s tiene caracteres que no existen en su codificación, así que no se tocó.', name);
  return `${t('No se pudo cambiar %s', name)}: ${message}`;
}

export class Changes {
  /** `{ path, state, from, count, why, hash }` in the tree's order. */
  files = $state.raw([]);
  /** Another branch was checked out since everything was seen. */
  switched = $state(false);
  /** The last of them was seen just now. */
  finished = $state(false);
  /** What can be taken back: `{ id, at, path, kind, line, editor, to }`; `line` is where in the earlier text, `editor` what the editor was before, `to` where the file went. */
  steps = [];
  /** Steps are made and taken back one after the other. */
  #turn = Promise.resolve();
  #waiting = 0;
  #byPath = $derived(new Map(this.files.map((file) => [file.path, file])));
  /** The last failure shown: a full disk is not told again with every change. */
  #told = null;
  #wb;

  constructor(workbench) { this.#wb = workbench; }

  of(path) { return this.#byPath.get(path) ?? null; }

  reset() {
    this.files = [];
    this.switched = false;
    this.finished = false;
  }

  refresh = merged(async () => {
    const { folder, prefs } = this.#wb;
    if (!folder || !prefs.values.trackChanges) { this.reset(); return; }
    let found;
    try {
      found = await this.#wb.invoke('unseen_files', { folder: folder.path, names: { ...knownNames, generated: generatedFolders } });
    } catch (error) {
      if (this.#wb.folder !== folder || error.code === 'not-found') return;
      const text = `${t('No se pueden seguir los cambios de esta carpeta')}: ${error.message}`;
      if (text !== this.#told) this.#wb.notify(text);
      this.#told = text;
      return;
    }
    this.#told = null;
    if (this.#wb.folder !== folder) return;
    if (found.trouble) this.#wb.notify(`${troubles[found.trouble.code]()} (${found.trouble.message})`);
    if (found.files.length) this.finished = false;
    this.switched = found.switched;
    // The same: nothing that lists them starts over.
    if (JSON.stringify(found.files) !== JSON.stringify(this.files)) this.files = found.files;
  });

  /** The one after (or before) a file, around the end; null when there is no other. */
  beside(path, by = 1) {
    const { files } = this;
    const at = files.findIndex((file) => file.path === path);
    if (at < 0) return (by > 0 ? files[0] : files.at(-1)) ?? null;
    return files.length > 1 ? files[(at + by + files.length) % files.length] : null;
  }

  #tabOf(path) { return this.#wb.tabs.find((tab) => tab.lines.path === path && (tab.doc.path || tab.doc.earlier.gone)); }

  /** Shows a file at its first change, or its last with `end: -1`. One that is gone shows what it was. `asked`: see `Workbench.ask`. */
  async open({ path, state }, { end = 0, line = null, asked = this.#wb.ask() } = {}) {
    if (this.#wb.wentOn(asked)) return;
    if (state === 'deleted') await this.#openGone(path, asked); else await this.#wb.openPath(path, { asked });
    const tab = this.#tabOf(path);
    // Open in another window, or it could not be read: that was said.
    if (!tab || this.#wb.tab !== tab) return;
    await tab.lines.refresh();
    await tick();
    const { view } = this.#wb.paneOf(tab) ?? {};
    if (view?.shown !== tab || !tab.lines.result) return;
    const { changes } = tab.lines.result;
    view.goToChange(line !== null ? Math.max(0, changes.findLastIndex(({ oldStart }) => oldStart <= line)) : end < 0 ? Math.max(0, changes.length - 1) : 0, { next: line !== null });
  }

  async #openGone(path, asked) {
    const open = this.#tabOf(path);
    if (open) { this.#wb.select(open, asked); return; }
    const { old } = await this.#wb.invoke('compare_seen', { folder: this.#wb.folder.path, path, hash: '', text: null });
    if (!this.#wb.wentOn(asked)) this.#showEarlier(path, old ?? '', true, asked);
  }

  #showEarlier(path, text, gone, asked) {
    this.#wb.place(this.#wb.makeTab({ origin: 'earlier', text, kind: kindOf(path, text), earlier: { path, gone } }), { asked });
  }

  /** The whole earlier text of a file that was written anew. */
  showOld(tab) { this.#showEarlier(tab.doc.path, tab.lines.result.old, false); }

  /** The next change, or the one before; after the last of a file the next file. */
  async step(by) {
    const asked = this.#wb.ask();
    const { tab } = this.#wb;
    const { lines } = tab;
    if (!this.#wb.prefs.values.lineChanges) await this.#wb.prefs.update({ lineChanges: true });
    if (lines.result) {
      const count = lines.offPage ? 0 : lines.result.changes.length;
      const to = lines.at === null ? (count && by > 0 ? 0 : -1) : lines.at + by;
      if (to >= 0 && to < count) { this.#wb.paneOf(tab).view.goToChange(to); return; }
    }
    const next = this.beside(lines.path, by);
    if (next) await this.open(next, { end: by > 0 ? 0 : -1, asked });
    else this.#wb.notify(t(!lines.result ? 'No hay cambios sin ver' : by > 0 ? 'Es el último cambio' : 'Es el primer cambio'));
  }

  /** What is on screen of the shown file was seen; on to the next. What another program writes meanwhile stays to be seen. */
  async see(tab = this.#wb.tab) {
    const asked = this.#wb.ask();
    const { doc, lines } = tab;
    if (tab.mode !== 'read' || !lines.result) return;
    if (doc.path && doc.dirty && (!(await this.#wb.save(tab)) || doc.dirty)) return;
    // The file was read again and the marks are still to come: they are looked at first. What was typed here needs none.
    if (lines.result?.loads !== doc.loads) { await lines.refresh(); return; }
    const { path } = lines;
    const next = this.beside(path);
    const text = doc.viewer || doc.text.length > KEPT ? null : doc.text;
    await this.#mark([lines.result.state === 'deleted' ? { path, hash: null, text: null } : { path, hash: doc.baseline.hash, text }], path);
    this.#say(this.finished ? t('Ya viste todos los cambios') : t('Visto: %s', fileName(path)));
    if (next) await this.open(next, { asked });
  }

  /** All files in the list, as they are listed. */
  async seeAll() {
    const count = this.files.length;
    await this.#mark(this.files.map(({ path, hash }) => ({ path, hash, text: null })), null);
    this.#say(count === 1 ? t('1 archivo marcado como visto') : t('%d archivos marcados como vistos', count));
  }

  async #mark(files, path) {
    let id;
    try {
      id = await this.#wb.invoke('mark_seen', { files });
    } catch (error) {
      // Of many, the others may have been noted.
      this.#wb.act(this.refresh());
      throw error;
    }
    this.#made({ id, path, kind: 'seen' });
    this.#leave(files.map((file) => file.path));
  }

  /** Files that are done with. */
  #leave(paths) {
    const done = new Set(paths);
    this.files = this.files.filter(({ path }) => !done.has(path));
    this.finished = !this.files.length;
    for (const { lines } of this.#wb.tabs) if (done.has(lines.path)) lines.clear();
    this.#wb.act(this.refresh());
  }

  // ---------------------------------------------------------------- putting it back

  #made(step) { this.steps.push({ at: performance.now(), line: null, editor: null, ...step }); }

  /** What was just done, with the way back. */
  #say(text) {
    const step = this.steps.at(-1);
    this.#wb.notify(text, { label: t('Deshacer'), run: () => this.#inTurn((asked) => this.#takeBack(step, asked)) });
  }

  /** `op` gets what `Workbench.ask` gave when this was called. */
  #inTurn(op) {
    this.#waiting++;
    const asked = this.#wb.ask();
    const run = this.#turn.then(() => op(asked)).finally(() => { this.#waiting--; });
    // The chain only orders the steps; the caller still receives its failure through `run`.
    this.#turn = run.catch(() => {});
    return run;
  }

  /** Whether single places of a document can go back. */
  canRestore(result) { return result.state === 'changed' && !result.why; }

  /** Puts a place back, or `row`, one of its rows in a table. */
  restore(tab, place, row = null) { return this.#inTurn((asked) => this.#restore(tab, place, row, asked)); }

  async #restore(tab, place, row, asked) {
    const { doc, lines } = tab;
    const { path, result } = lines;
    const change = result?.changes[place];
    if (!change || doc.frozen) return;
    let spot = row ?? change;
    // Typed in since the marks were made: the place may have moved.
    if (result.version !== doc.version && result.loads === doc.loads) {
      await lines.refresh();
      const places = lines.result?.version === doc.version ? lines.result.changes : [];
      const same = (row ? places.flatMap(({ rows }) => rows ?? []) : places).filter((other) => other.oldStart === spot.oldStart && other.oldEnd === spot.oldEnd);
      [spot] = same.length === 1 ? same : [null];
    }
    // The marks belong to another text than the one that is there now.
    if (!spot || lines.result?.loads !== doc.loads) { await this.#lookAgain(tab, path); return; }
    const { start, end, oldStart, oldEnd } = spot;
    const editor = this.#wb.paneOf(tab).view?.editorOf(tab);
    const restored = await this.#attempt(tab, path, () => doc.rewrite(({ hash, encoding }) => (
      this.#wb.invoke('restore_place', { folder: this.#wb.folder.path, path, hash, encoding, place: { start, end, oldStart, oldEnd } })), {}));
    if (!restored) return;
    this.#made({ id: restored.step, path, kind: 'place', line: oldStart, editor });
    if (!lines.result) { await this.#leaveFor(path, t('%s: todo restaurado', fileName(path)), asked); return; }
    const { changes, rewritten, hash } = lines.result;
    this.files = this.files.map((file) => (file.path === path ? { ...file, hash, count: rewritten ? null : changes.length } : file));
    this.#say(t('Cambio restaurado'));
    // The one after it, or from the top again.
    const below = start + oldEnd - oldStart;
    const next = changes.findIndex((other) => other.start >= below || other.end > below);
    const { view } = this.#wb.paneOf(tab) ?? {};
    if (view?.shown === tab && changes.length) view.goToChange(Math.max(0, next), { next: true });
    this.#wb.act(this.refresh());
  }

  /** Puts a whole file back that is shown as `state`. */
  restoreFile(path, state) { return this.#inTurn((asked) => this.#restoreFile(path, state, asked)); }

  async #restoreFile(path, state, asked) {
    const file = this.of(path);
    const tab = this.#tabOf(path);
    if (!file || tab?.doc.frozen) return;
    if (file.state !== state) { await this.#lookAgain(tab, path); return; }
    const name = fileName(path);
    const open = tab?.doc.path ? tab : null;
    if (open?.lines.result && open.lines.result.loads !== open.doc.loads) { await this.#lookAgain(open, path); return; }
    const editor = open && this.#wb.paneOf(open).view?.editorOf(open);
    const ask = ({ hash, encoding }) => this.#wb.invoke('restore_file', { folder: this.#wb.folder.path, path, hash, encoding, listed: state });
    // One that is gone may still be open.
    const restored = await this.#attempt(open, path, () => (open && state !== 'deleted' ? open.doc.rewrite(ask, {}) : ask({ hash: file.hash, encoding: null })));
    if (!restored) return;
    this.#made({ id: restored.step, path, kind: state, editor, to: restored.path });
    if (state === 'deleted' && tab && !open) await this.#wb.exchange(tab, path, asked);
    if (state === 'renamed' && open) await this.#wb.exchange(open, restored.path, asked);
    const done = { new: t('%s está en la papelera de reciclaje', name), deleted: t('%s: recuperado', name), renamed: t('%s vuelve a llamarse %s', name, fileName(restored.path ?? '')) }[state] ?? t('%s: restaurado', name);
    await this.#leaveFor(path, done, asked);
    if (state === 'new' && open) await this.#wb.closeTab(open);
  }

  /** Off the list, and on to the next file. */
  async #leaveFor(path, text, asked) {
    const next = this.beside(path);
    this.#leave([path]);
    this.#say(text);
    if (next) await this.open(next, { asked });
  }

  /** What went wrong is said, and the page follows what the file is now. Null then, or when the user decides first what becomes of what was typed. */
  async #attempt(tab, path, run) {
    try {
      return await run();
    } catch (error) {
      if (error?.code === undefined) throw error;
      if (error.code === 'conflict') await this.#lookAgain(tab, path); else this.#wb.notify(refusal(error, path));
      return null;
    }
  }

  async #lookAgain(tab, path) {
    if (tab?.doc.path) {
      await tab.doc.externalChange(await this.#wb.invoke('stat_document', { path: tab.doc.path }));
      await tab.lines.refresh();
    }
    await this.refresh();
    this.#wb.notify(refusal({ code: 'conflict' }, path));
  }

  // ---------------------------------------------------------------- taking a step back

  /** Whether Ctrl+Z is for `undo`. Without a step the editor sees to it. */
  get undoes() { return this.steps.length > 0 || this.#waiting > 0; }

  /** Takes back what was done last: a step, or something typed in the document on screen. */
  undo() {
    const { doc } = this.#wb;
    return this.#inTurn(async (asked) => {
      const step = this.steps.at(-1);
      const wentOn = this.#wb.wentOn(asked);
      const typed = (wentOn ? doc : this.#wb.doc).typed.at(-1);
      if (step && !(typed > step.at)) await this.#takeBack(step, asked);
      else if (typed !== undefined && !wentOn) this.#wb.view.format('undo');
    });
  }

  async #takeBack(step, asked) {
    if (!this.steps.includes(step)) return;
    const { path, kind, line } = step;
    const file = step.to ?? path;
    const tab = ['seen', 'new'].includes(kind) ? null : this.#wb.tabs.find(({ doc }) => doc.path === file);
    if (tab?.doc.frozen) return;
    const ask = () => this.#wb.invoke('undo_step', { step: step.id });
    let undone;
    try {
      undone = await (tab ? tab.doc.rewrite(ask, { editor: step.editor }) : ask());
    } catch (error) {
      if (error?.code === undefined) throw error;
      // What came after it stands in the way for good: the steps before it can still be taken back.
      if (['conflict', 'stale'].includes(error.code) && step === this.steps.at(-1)) this.steps.pop();
      if (error.code === 'conflict') await this.#lookAgain(tab, file); else this.#wb.notify(refusal(error, file));
      return;
    }
    if (!undone) return;
    this.steps = this.steps.filter((other) => other !== step);
    this.#wb.message = null;
    const there = undone.path ?? path;
    // The file is gone again, or has the other name again.
    if (kind === 'deleted' && tab) await this.#wb.closeTab(tab);
    if (kind === 'renamed' && tab) await this.#wb.exchange(tab, there, asked);
    await this.refresh();
    const back = there && this.of(there);
    if (!back) return;
    await this.open(back, { line, asked });
    const again = this.#tabOf(there);
    if (kind === 'new' && again && step.editor) this.#wb.paneOf(again).view?.resume(again, step.editor);
  }

  /** Forgets all that was seen, in every folder. This one starts again from how it is now. */
  async forget() {
    await this.#wb.invoke('clear_seen');
    this.steps = [];
    await this.refresh();
    this.finished = false;
  }
}

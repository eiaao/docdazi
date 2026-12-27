// The files of the working folder that other programs changed since the user looked at them (seen.rs),
// going through their changes one by one, and saying "seen".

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

export class Changes {
  /** `{ path, state, from, count, why, hash }` in the tree's order. */
  files = $state.raw([]);
  /** Another branch was checked out since everything was seen. */
  switched = $state(false);
  /** The last of them was seen just now. */
  finished = $state(false);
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

  /** Shows a file at its first change, or its last with `end: -1`. One that is gone shows what it was. */
  async open({ path, state }, { end = 0 } = {}) {
    if (state === 'deleted') await this.#openGone(path); else await this.#wb.openPath(path);
    const tab = this.#tabOf(path);
    // Open in another window, or it could not be read: that was said.
    if (!tab || this.#wb.tab !== tab) return;
    await tab.lines.refresh();
    await tick();
    const { view } = this.#wb.paneOf(tab) ?? {};
    if (view?.shown === tab && tab.lines.result) view.goToChange(end < 0 ? Math.max(0, tab.lines.result.changes.length - 1) : 0);
  }

  async #openGone(path) {
    const open = this.#tabOf(path);
    if (open) { this.#wb.select(open); return; }
    const { old } = await this.#wb.invoke('compare_seen', { folder: this.#wb.folder.path, path, hash: '', text: null });
    this.#showEarlier(path, old ?? '', true);
  }

  #showEarlier(path, text, gone) {
    this.#wb.place(this.#wb.makeTab({ origin: 'earlier', text, kind: kindOf(path, text), earlier: { path, gone } }));
  }

  /** The whole earlier text of a file that was written anew. */
  showOld(tab) { this.#showEarlier(tab.doc.path, tab.lines.result.old, false); }

  /** The next change, or the one before; after the last of a file the next file. */
  async step(by) {
    const { tab } = this.#wb;
    const { lines } = tab;
    if (!this.#wb.prefs.values.lineChanges) await this.#wb.prefs.update({ lineChanges: true });
    if (lines.result) {
      const count = lines.offPage ? 0 : lines.result.changes.length;
      const to = lines.at === null ? (count && by > 0 ? 0 : -1) : lines.at + by;
      if (to >= 0 && to < count) { this.#wb.paneOf(tab).view.goToChange(to); return; }
    }
    const next = this.beside(lines.path, by);
    if (next) await this.open(next, { end: by > 0 ? 0 : -1 });
    else this.#wb.notify(t(!lines.result ? 'No hay cambios sin ver' : by > 0 ? 'Es el último cambio' : 'Es el primer cambio'));
  }

  /** What is on screen of the shown file was seen; on to the next. What another program writes meanwhile stays to be seen. */
  async see(tab = this.#wb.tab) {
    const { doc, lines } = tab;
    if (tab.mode !== 'read' || !lines.result) return;
    if (doc.path && doc.dirty && (!(await this.#wb.save(tab)) || doc.dirty)) return;
    // The file was read again and the marks are still to come: they are looked at first. What was typed here needs none.
    if (lines.result?.loads !== doc.loads) { await lines.refresh(); return; }
    const { path } = lines;
    const next = this.beside(path);
    const text = doc.viewer || doc.text.length > KEPT ? null : doc.text;
    await this.#mark([lines.result.state === 'deleted' ? { path, hash: null, text: null } : { path, hash: doc.baseline.hash, text }]);
    this.#wb.notify(this.finished ? t('Ya viste todos los cambios') : t('Visto: %s', fileName(path)), { label: t('Deshacer'), run: () => this.#undo(path) });
    if (next) await this.open(next);
  }

  /** All files in the list, as they are listed. */
  async seeAll() {
    const count = this.files.length;
    await this.#mark(this.files.map(({ path, hash }) => ({ path, hash, text: null })));
    this.#wb.notify(count === 1 ? t('1 archivo marcado como visto') : t('%d archivos marcados como vistos', count), { label: t('Deshacer'), run: () => this.#undo() });
  }

  async #mark(files) {
    try {
      await this.#wb.invoke('mark_seen', { folder: this.#wb.folder.path, files });
    } catch (error) {
      // Of many, the others may have been noted.
      this.#wb.act(this.refresh());
      throw error;
    }
    const seen = new Set(files.map(({ path }) => path));
    this.files = this.files.filter(({ path }) => !seen.has(path));
    this.finished = !this.files.length;
    for (const { lines } of this.#wb.tabs) if (seen.has(lines.path)) lines.clear();
    this.#wb.act(this.refresh());
  }

  async #undo(path) {
    await this.#wb.invoke('undo_seen', { folder: this.#wb.folder.path });
    await this.refresh();
    const back = path && this.of(path);
    if (back) await this.open(back);
  }

  /** Forgets all that was seen, in every folder. This one starts again from how it is now. */
  async forget() {
    await this.#wb.invoke('clear_seen');
    await this.refresh();
    this.finished = false;
  }
}

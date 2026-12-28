// The Git history of the working folder, as its tab shows it (git_log.rs has the answers). It is only looked at.
// What was asked last counts: an answer to anything before it is let go, and Rust ends the programs that were still at it.

import { SvelteMap } from 'svelte/reactivity';
import { t } from '../i18n.svelte.js';
import { extensionOf, fileName, kindOf, kindOfName, viewerOf } from './fileTypes.js';
import { merged } from './merged.js';
import { linkedPath } from './paths.js';

/** Commits asked for at a time. */
const STRETCH = 200;
/** What was shown before stays this long while the next is on its way, in milliseconds. */
const PATIENCE = 250;
/** More commits than a file has. */
const EVERYTHING = 1_000_000;
/** Typing pauses this long before a search. */
const PAUSE = 120;

/** What stands for the files as they are now. */
export const WORK = 'work';

/** Rises with every request; from the clock, so that a window that starts anew goes on from there. */
let turns = Date.now();

/** Nobody waits for this answer any more. */
const LATE = Symbol('late');

export const shortId = (id) => id.slice(0, 7);
export const nameOf = (commit) => commit.subject || shortId(commit.id);

function reason(error) {
  if (error?.code === 'no-git') return t('No se encontró Git. Instálalo para ver el historial.');
  if (error?.code === 'git') return `${t('Git no pudo responder.')} ${error.message}`;
  return error?.message ?? String(error);
}

export class GitHistory {
  /** The last answer about the repository; undefined until there is one, null outside a repository. */
  repository = $state.raw(undefined);
  /** Why nothing can be shown, in words. */
  problem = $state.raw(null);
  /** The branch the user chose, `{ name, remote }`; null: what is checked out. */
  #picked = $state.raw(null);
  /** The commits of its line so far, and what comes after them. `choice` is another whenever the user chose a branch. */
  line = $state.raw({ choice: 0, from: null, commits: [], next: null, cut: false });
  #choice = 0;
  /** How many commits a merge brought in. */
  counts = $state.raw({});
  /** What the merges brought in that are open: `{ commits, next }`. */
  opened = new SvelteMap();
  /** The files that were not committed, or null while that is not known. */
  work = $state.raw(null);

  /** What is searched for; null while the field is closed. */
  query = $state(null);
  /** The answer: `{ query, commits, next }`. */
  found = $state.raw(null);
  /** The history of one file: `{ path, commits, next, cut, back }`; `commits` are null until they are there. */
  only = $state.raw(null);
  /** `{ from, to, own }`; the sides are `{ branch }`, `{ commit }` or `{ work: true }`. */
  comparison = $state.raw(null);

  /** The id of the commit that is looked at, or WORK. */
  selected = $state(null);
  /** What changed in it or in the comparison: `{ of, files, cut, apart, problem }`. */
  changed = $state.raw(null);
  /** The path of the file that is looked at, and whether the keys went to it. */
  file = $state(null);
  onFile = $state(false);
  /** The right side: `{ entry, kind, versions, url, note }`; null while there is nothing. */
  page = $state.raw(null);
  /** Lines instead of the page. */
  source = $state(false);

  /** What moves on the page: `step(by)`, once it is there. */
  viewer = null;
  /** Puts the keyboard in the list. */
  focus = () => {};
  /** Opens the search. */
  find = () => {};
  /** The tab is on screen. What happens while it is not is looked at when it is again. */
  #shown = false;
  #missed = true;
  #latest = new Map();
  #typing;
  #wb;

  constructor(workbench) { this.#wb = workbench; }

  get folder() { return this.#wb.folder; }

  /** Ends what is still running for this tab. */
  close() {
    clearTimeout(this.#typing);
    this.#latest.clear();
    if (this.repository !== undefined) this.#wb.act(this.#wb.invoke('git_stop', { of: this.#name('') }));
  }

  id = crypto.randomUUID();
  #name(what) { return `${this.id}:${what}`; }

  /** The answer, or LATE when something was asked for in the same place since. */
  async #ask(command, what, args) {
    const no = ++turns;
    this.#latest.set(what, no);
    const late = () => this.#latest.get(what) !== no;
    try {
      const answer = await this.#wb.invoke(command, { turn: { of: this.#name(what), no }, folder: this.folder.path, ...args });
      return late() ? LATE : answer;
    } catch (error) {
      if (late() || error?.code === 'stale') return LATE;
      throw error;
    }
  }

  /** An answer on its way there is not waited for any more. */
  #drop(...places) { for (const what of places) this.#latest.delete(what); }

  /** What the commit changed that is likely to be looked at next, asked for beside the line: `{ commit, answer }`, where null is what is checked out. */
  #ahead = null;
  #lookAhead(commit) {
    // One that fails is asked about again when it is shown, and says so then.
    this.#ahead = { commit, answer: this.#ask('git_commit', 'files', { commit, show: true, path: null }).catch(() => LATE) };
  }

  /** What a commit changed, with both versions of the file that is shown. */
  async #changesOf(commit, path) {
    const ahead = this.#ahead;
    this.#ahead = null;
    if (ahead && !path && (ahead.commit ?? commit) === commit) {
      const answer = await ahead.answer;
      if (answer !== LATE && answer.shown.commit === commit) return answer;
      if (this.selected !== commit || this.comparison) return LATE;
    }
    return this.#ask('git_commit', 'files', { commit, show: true, path });
  }

  // ------------------------------------------------------------ the repository

  /** The branch on screen: `{ name, remote, id }`; what is checked out when the chosen one was deleted. Without a name a commit is checked out; without an id there is none yet. */
  tip = $derived.by(() => {
    const { repository } = this;
    if (!repository) return null;
    const picked = this.#picked;
    return (picked && repository.branches.find(({ name, remote }) => name === picked.name && remote === picked.remote)) ?? { name: repository.branch, remote: false, id: repository.head };
  });

  /** What was not committed belongs on top of what is checked out. */
  #here = $derived(!!this.tip?.id && !this.tip.remote && this.tip.name === this.repository.branch);

  /** Whether that is anything. Until Git has said so, what the file tree knows decides, so that nothing moves later. */
  hasWork = $derived(this.#here && (this.work ? this.work.length > 0 : [...this.folder?.git?.entries.values() ?? []].some((state) => state !== 'ignored')));

  shows(shown) {
    this.#shown = shown;
    if (shown && this.#missed) this.#wb.act(this.refresh());
  }

  /** Another program did something in the folder. */
  follow() { if (this.#shown) this.#wb.act(this.refresh()); else this.#missed = true; }

  /** Looks at the repository again. As long as that took nothing is looked at anew, so that a program that keeps writing never keeps the disk busy. */
  refresh = merged(async () => {
    if (!this.folder) return;
    this.#missed = false;
    const start = performance.now();
    await this.#look();
    const took = performance.now() - start;
    if (took > 50) this.#rest = new Promise((resolve) => setTimeout(resolve, took));
    await this.#rest;
  });
  #rest = null;

  async #look() {
    // The first time the line is asked for at once: mostly it is that of what is checked out.
    const early = this.repository === undefined ? this.#ask('git_line', 'line', { from: null, path: null, count: STRETCH }).catch(() => LATE) : null;
    if (early) this.#lookAhead(null);
    let found;
    try {
      found = await this.#ask('git_repository', 'repository', {});
    } catch (error) {
      this.problem = reason(error);
      return;
    }
    if (found === LATE) return;
    this.problem = found ? null : t('Esta carpeta no está en un repositorio de Git.');
    const same = JSON.stringify(found) === JSON.stringify(this.repository);
    if (!same) this.repository = found;
    if (!this.tip?.id) {
      this.line = { choice: this.#choice, from: null, commits: [], next: null, cut: false };
      this.selected = null;
      this.page = null;
      return;
    }
    await Promise.all([this.tip.id === this.line.from ? null : this.#loadLine(await early), this.#askWork()]).then(([, work]) => this.#takeWork(work));
    if (!same && this.comparison) await this.#show({ again: true });
  }

  async #askWork() {
    if (!this.#here) return { files: [] };
    try {
      return await this.#ask('git_compare', 'work', { from: this.repository.head, to: null, own: false });
    } catch (error) {
      this.work = [];
      throw error;
    }
  }

  /** Once the line is there: what was looked at may be a commit now. */
  async #takeWork(answer) {
    if (answer === LATE) return;
    this.work = answer.files;
    if (this.comparison?.to.work) await this.#show({ again: true });
    if (this.selected !== WORK || this.comparison) return;
    if (this.hasWork) await this.#show({ again: true }); else this.select(this.line.commits[0]?.id ?? null);
  }

  /** The line of the branch from its latest commit. What was known of it stays, and with it the place. */
  async #loadLine(early) {
    const { id } = this.tip;
    const answer = early && early !== LATE && early.commits[0]?.id === id ? early : await this.#ask('git_line', 'line', { from: id, path: null, count: STRETCH });
    if (answer === LATE) return;
    const { commits, next, cut } = answer;
    const { line } = this;
    const known = line.commits.length ? commits.findIndex((commit) => commit.id === line.commits[0].id) : -1;
    const choice = this.#choice;
    this.line = known < 0 ? { choice, from: id, commits, next, cut } : { ...line, choice, from: id, commits: [...commits.slice(0, known), ...line.commits] };
    // A folder of a larger repository may have none.
    if (commits.length) this.#wb.act(this.#countMerges(commits, next));
    if (!this.only && this.query === null && !this.comparison && !(this.selected === WORK && this.hasWork) && !this.#has(this.selected)) this.select(commits[0]?.id ?? null);
  }

  #has(id) { return this.line.commits.some((commit) => commit.id === id) || [...this.opened.values()].some(({ commits }) => commits.some((commit) => commit.id === id)); }

  async #countMerges(commits, next) {
    if (!commits.some(({ parents }) => parents.length > 1)) return;
    const counts = await this.#ask('git_merges', `merges:${commits[0].id}`, { from: commits[0].id, until: next?.from ?? null });
    if (counts !== LATE) this.counts = { ...this.counts, ...counts };
  }

  /** Shows the line of another branch. */
  pick({ name, remote }) {
    this.#picked = name === this.repository.branch && !remote ? null : { name, remote };
    this.#choice++;
    this.query = this.found = this.only = null;
    this.#drop('search', 'only');
    this.opened.clear();
    this.selected = null;
    this.work = null;
    this.#lookAhead(this.tip.id);
    this.#wb.act(Promise.all([this.#loadLine(), this.#askWork()]).then(([, work]) => this.#takeWork(work)));
  }

  /** What is listed: the line, what was found, or the history of a file. Null while that is on its way. */
  commits = $derived.by(() => {
    const words = (this.query ?? '').trim().toLowerCase();
    if (this.only) return words ? this.only.commits?.filter((commit) => `${commit.message}\n${commit.author}`.toLowerCase().includes(words) || commit.id.startsWith(words)) : this.only.commits;
    return words && this.found ? this.found.commits : this.line.commits;
  });
  /** One commit after another, without a line beside them. */
  flat = $derived(!!this.only || !!(this.query?.trim() && this.found));
  /** The history that is here ends where it does because the rest was not fetched. */
  cut = $derived(this.only ? this.only.cut : !this.flat && !this.line.next && this.line.cut);

  /** The end of the list is near. */
  more() {
    if (this.comparison) return;
    this.#wb.act(this.only ? this.#moreOfFile() : this.flat ? this.#moreFound() : this.#moreOfLine());
  }

  #loading = new Set();
  /** Asks for the stretch that comes after `end`, once. What is shown then may ask for the next at once. */
  async #next(end, command, what, args) {
    if (this.#loading.has(end)) return LATE;
    this.#loading.add(end);
    try { return await this.#ask(command, what, args); } finally { this.#loading.delete(end); }
  }

  async #moreOfLine() {
    const { next } = this.line;
    if (!next) return;
    const answer = await this.#next(next, 'git_line', 'more', { ...next, count: STRETCH });
    if (answer === LATE || this.line.next !== next) return;
    this.line = { ...this.line, commits: [...this.line.commits, ...answer.commits], next: answer.next, cut: answer.cut };
    await this.#countMerges(answer.commits, answer.next);
  }

  /** Opens what a merge brought in, or closes it. */
  toggle(id) {
    if (this.opened.delete(id)) return;
    this.#wb.act(this.moreOfMerge(id));
  }

  async moreOfMerge(id) {
    const { commits, next } = this.opened.get(id) ?? { commits: [], next: 0 };
    if (next === null) return;
    const answer = await this.#next(id, 'git_merged', `merged:${id}`, { commit: id, skip: next, count: STRETCH });
    if (answer !== LATE) this.opened.set(id, { commits: [...commits, ...answer.commits], next: answer.next });
  }

  // ------------------------------------------------------------ search

  toggleSearch() {
    this.query = this.query === null ? '' : null;
    if (this.query === null) this.#endSearch();
  }

  #endSearch() {
    clearTimeout(this.#typing);
    this.#drop('search');
    this.found = null;
  }

  search(query) {
    this.query = query;
    if (!query.trim()) { this.#endSearch(); return; }
    clearTimeout(this.#typing);
    this.#typing = setTimeout(() => this.#wb.act(this.only ? this.#moreOfFile(true) : this.#search(query)), PAUSE);
  }

  async #search(query) {
    const answer = await this.#ask('git_search', 'search', { from: this.tip.id, query, skip: 0, count: STRETCH });
    if (answer !== LATE) this.found = { query, ...answer };
  }

  async #moreFound() {
    const { found } = this;
    if (found.next === null) return;
    const answer = await this.#next(found, 'git_search', 'search', { from: this.tip.id, query: found.query, skip: found.next, count: STRETCH });
    if (answer !== LATE && this.found === found) this.found = { ...found, commits: [...found.commits, ...answer.commits], next: answer.next };
  }

  /** Commits to choose from: those of the line, or what is found. */
  async commitsLike(query) {
    if (!query.trim()) return this.line.commits;
    const answer = await this.#ask('git_search', 'choose', { from: this.tip.id, query, skip: 0, count: STRETCH });
    return answer === LATE ? null : answer.commits;
  }

  // ------------------------------------------------------------ the history of a file

  /** `path` from the folder, with `/`. */
  async historyOf(path) {
    // Asked for before the tab was ever shown.
    if (!this.repository) await this.refresh();
    if (!this.tip?.id) return;
    const back = this.only?.back ?? { selected: this.selected, file: this.file };
    this.comparison = null;
    this.query = null;
    this.#endSearch();
    this.only = { path, commits: null, next: { from: this.tip.id, path }, cut: false, back };
    this.selected = null;
    this.changed = null;
    this.page = null;
    this.#drop('files', 'file', 'only');
    await this.#moreOfFile();
    if (this.only?.path === path && !this.selected) this.select(this.only.commits?.[0]?.id ?? null);
  }

  /** `all`: to search them. It takes the place of a stretch that is on its way. */
  async #moreOfFile(all = false) {
    const { only } = this;
    if (!only.next) return;
    if (all) this.#loading.delete(only.next);
    const answer = await this.#next(only.next, 'git_line', 'only', { ...only.next, count: all ? EVERYTHING : STRETCH });
    if (answer !== LATE && this.only?.next === only.next) this.only = { ...only, commits: [...(only.commits ?? []), ...answer.commits], next: answer.next, cut: answer.cut };
  }

  // ------------------------------------------------------------ two versions

  compare(from, to) {
    this.comparison = { from, to, own: true };
    this.file = null;
    this.onFile = false;
    this.#wb.act(this.#show());
  }

  /** From what is checked out to the branch on screen; when that is the same, to the one worked on last, or to the files as they are now. */
  compareBranches() {
    const { branches, branch } = this.repository;
    const local = (name) => branches.find((one) => !one.remote && one.name === name);
    const from = local(branch) ?? branches.find((one) => one.id === this.tip.id) ?? this.tip;
    const same = (one) => one.name === from.name && one.remote === from.remote;
    const to = !same(this.tip) ? this.tip : branches.filter((one) => !one.remote && !same(one)).sort((a, b) => b.time - a.time)[0];
    this.compare(this.#side(from), to ? this.#side(to) : { work: true });
  }

  #side = ({ name, remote, id }) => (name ? { branch: { name, remote } } : { commit: { id, subject: '' } });

  change(side) { this.compare(side.from ?? this.comparison.from, side.to ?? this.comparison.to); }

  toggleOwn() {
    this.comparison = { ...this.comparison, own: !this.comparison.own };
    this.#wb.act(this.#show());
  }

  labelOf({ work, branch, commit }) { return work ? t('Archivos actuales') : branch ? branch.name : nameOf(commit); }

  #idOf({ branch, commit }) { return commit?.id ?? this.repository.branches.find(({ name, remote }) => name === branch.name && remote === branch.remote)?.id ?? null; }

  /** Two different branches: then it can be only what the second did itself. */
  twoBranches = $derived.by(() => {
    const { from, to } = this.comparison ?? {};
    return !!from?.branch && !!to?.branch && this.#idOf(from) !== this.#idOf(to);
  });

  /** One step back. False when there is none. */
  back() {
    if (this.comparison) {
      this.comparison = null;
      this.file = null;
      this.onFile = false;
      this.#wb.act(this.#show());
    } else if (this.only) {
      const { back } = this.only;
      this.only = null;
      this.#drop('only');
      this.select(back.selected ?? this.line.commits[0]?.id ?? null, back.file);
    } else if (this.query !== null) this.toggleSearch();
    else return false;
    return true;
  }

  // ------------------------------------------------------------ a commit and its files

  select(id, file = null) {
    this.selected = id;
    this.file = file;
    this.onFile = false;
    this.#wb.act(this.#show());
  }

  selectFile(path) {
    this.file = path;
    this.onFile = true;
    this.#wb.act(this.#showFile());
  }

  /** Lets go of what is shown when the next is slow to come. */
  #patience;
  #expect(show) {
    clearTimeout(this.#patience);
    this.#patience = setTimeout(show, PATIENCE);
  }

  /** The files of what is looked at, and the one in front. `again`: it is the same, asked about anew, and the file stays. */
  async #show({ again = false } = {}) {
    const { comparison, selected } = this;
    const of = comparison ?? selected;
    this.#drop('file');
    if (!of) { this.#drop('files'); this.changed = null; this.page = null; return; }
    if (!again) this.#expect(() => { this.page = null; });
    let answer;
    try {
      if (comparison) {
        const [from, to] = [this.#idOf(comparison.from), comparison.to.work ? null : this.#idOf(comparison.to)];
        // A branch that was deleted meanwhile.
        if (!from || (!to && !comparison.to.work)) { this.back(); return; }
        answer = await this.#ask('git_compare', 'files', { from, to, own: this.twoBranches && comparison.own });
      } else if (selected === WORK) {
        this.#drop('files');
        answer = { files: this.work ?? [] };
        // It is still being looked for, and shows itself.
        if (!this.work) return;
      } else answer = await this.#changesOf(selected, this.#wanted);
    } catch (error) {
      answer = { files: [], problem: reason(error) };
    }
    if (answer === LATE) return;
    this.changed = { cut: false, apart: false, problem: null, ...answer, of };
    const { files } = this.changed;
    const path = this.#wanted;
    this.file = (files.find((file) => file.path === path) ?? files[0])?.path ?? null;
    await this.#showFile(again);
  }

  /** The file to show of what is looked at, when it is there. */
  get #wanted() { return this.only?.commits?.find(({ id }) => id === this.selected)?.path ?? this.file; }

  /** The files on the disk are the new side. */
  #onDisk = () => (this.comparison ? !!this.comparison.to.work : this.selected === WORK);

  async #showFile(again = false) {
    const { changed } = this;
    clearTimeout(this.#patience);
    const entry = changed.files.find(({ path }) => path === this.file);
    if (!entry) {
      this.#drop('file');
      this.page = { note: changed.problem ?? (changed.cut ? t('Aquí empieza la parte del historial que se descargó. No se sabe qué cambió.') : changed.apart ? t('Las dos ramas no tienen un comienzo común.') : t('No hay diferencias.')) };
      return;
    }
    const kind = kindOfName(entry.path);
    if (entry.kind === 'submodule') { this.#drop('file'); this.page = { entry, note: t('Es un submódulo. Solo se sabe que cambió.') }; return; }
    if (!again) this.#expect(() => { this.page = null; });
    let page;
    try {
      page = ['image', 'pdf'].includes(viewerOf(kind)) ? await this.#picture(entry, kind) : await this.#versions(entry);
    } catch (error) {
      page = { entry, note: reason(error) };
    }
    if (page === LATE) return;
    clearTimeout(this.#patience);
    // Nothing else: the place on it stays.
    if (again && JSON.stringify(page) === JSON.stringify(this.page)) return;
    this.page = page;
  }

  async #versions(entry) {
    const disk = this.#onDisk() && entry.state !== 'deleted';
    const { shown } = this.changed;
    // Those of the first file came with the list.
    if (shown?.path === entry.path && shown.versions) this.#drop('file');
    const versions = shown?.path === entry.path && shown.versions ? shown.versions : await this.#ask('git_file', 'file', { path: entry.path, old: entry.old, new: entry.new, disk });
    if (versions === LATE) return LATE;
    if (versions.why) return { entry, note: versions.why === 'large' ? t('Ocupa más de 1 MB. Solo se sabe que cambió.') : t('No es texto. Solo se sabe que cambió.') };
    if (!versions.rewritten && !versions.changes.length) {
      return { entry, note: entry.state === 'renamed' ? t('Cambió de nombre: antes era %s. El contenido es el mismo', entry.from) : versions.old || versions.new ? t('Solo cambiaron espacios o líneas en blanco') : t('El archivo está vacío.') };
    }
    return { entry, versions, kind: entry.kind === 'link' ? 'text' : kindOf(entry.path, versions.new || versions.old) };
  }

  /** The new one; of a file that went, the last. */
  async #picture(entry, kind) {
    const said = { added: t('Archivo nuevo'), deleted: t('Este archivo se eliminó. Esto es lo que tenía') }[entry.state] ?? t('Cambió. Esta es la versión nueva.');
    if (this.#onDisk() && entry.state !== 'deleted') {
      const path = this.pathOf(entry.path);
      const { baseline } = await this.#wb.invoke('read_document', { path });
      return { entry, kind, said, url: this.#wb.platform.assetURL(path, baseline.hash) };
    }
    const bytes = await this.#ask('git_bytes', 'file', { object: entry.new ?? entry.old });
    if (bytes === LATE) return LATE;
    return { entry, kind, said, bytes };
  }

  step(by) { this.viewer?.step(by); }

  // ------------------------------------------------------------ menus

  /** Where a file of the folder is on the disk. */
  pathOf(path) { return linkedPath(`${this.folder.path}/.`, path); }

  openNow({ path }) { return this.#wb.openPath(this.pathOf(path), { newTab: true }); }

  async copyId(id) {
    await navigator.clipboard.writeText(id);
    this.#wb.notify(t('Copiado: %s', shortId(id)));
  }

  /** The earlier of two commits is the one it is compared from. */
  compareCommits(one, other) {
    const place = (commit) => this.line.commits.findIndex(({ id }) => id === commit.id);
    const later = one.time === other.time ? place(one) < place(other) : one.time > other.time;
    this.compare({ commit: later ? other : one }, { commit: later ? one : other });
  }

  /** Asks where to. Without one of its own name nothing is replaced unasked: the system asks about a file that is there, and one that is open is left alone. */
  async saveVersion(entry) {
    const object = entry.new ?? entry.old;
    const onDisk = this.#onDisk() && entry.state !== 'deleted';
    const extension = extensionOf(entry.path);
    const stem = extension ? entry.path.slice(0, -extension.length - 1) : entry.path;
    const of = this.comparison ? (this.comparison.to.work ? null : this.#idOf(this.comparison.to)) : this.selected === WORK ? null : this.selected;
    const offered = `${stem}${of ? ` ${shortId(of)}` : ''}${extension && `.${extension}`}`;
    const to = await this.#wb.platform.saveDialog(this.pathOf(offered), extension);
    if (!to) return;
    try {
      if (onDisk && await this.#isOpen(to)) throw { code: 'owned' };
      if (onDisk) await this.#wb.invoke('copy_file', { from: this.pathOf(entry.path), to });
      else await this.#wb.invoke('git_save_version', { folder: this.folder.path, object, to, windowLabel: this.#wb.windowLabel });
    } catch (error) {
      if (error?.code !== 'owned') throw error;
      throw new Error(t('%s está abierto. Elige otro nombre.', fileName(to)));
    }
    this.#wb.notify(t('Guardado: %s', fileName(to)));
    this.#wb.act(this.#wb.refreshWorkspace());
  }

  async #isOpen(path) {
    const others = await this.#wb.invoke('other_windows', { windowLabel: this.#wb.windowLabel });
    return this.#wb.tabs.some(({ doc }) => doc.path === path) || others.some(({ snapshot }) => snapshot.panes.some(({ tabs }) => tabs.some((tab) => tab.path === path)));
  }
}

// The working folder: its file tree, the filter and the search in it, and what Git says about its files.

import { untrack } from 'svelte';
import { kindOfName, knownNames, viewerOf } from './fileTypes.js';
import { contentOf, isOn, noFilter } from './filters.js';
import { merged } from './merged.js';

export const folderName = (path) => path.split(/[\\/]/).filter(Boolean).pop() ?? path;
export const parentOf = (path) => path.replace(/[\\/]+[^\\/]*[\\/]*$/, '');

/** Left out while only supported files are shown, and closed at first when all are. */
export const generatedFolders = ['node_modules', '.git', '.build', 'build', 'dist', 'DerivedData', 'Pods', '.next', 'target', 'vendor', '.venv', 'venv', '__pycache__', '.swiftpm', 'Carthage'];

/** The folder's name, with where it is when another in the list has the same name. */
export function folderTitle(path, list) {
  const name = folderName(path);
  return list.filter((other) => folderName(other) === name).length > 1 ? `${name} — ${parentOf(path)}` : name;
}

/** For files of one list that have the same name: as much of their folders, from the end, as tells them apart. By path, with `/`; one at the top has none. */
export function foldersApart(paths) {
  const result = new Map();
  for (const group of Map.groupBy(paths, (path) => path.slice(path.lastIndexOf('/') + 1)).values()) {
    let left = group.length > 1 ? group.map((path) => ({ path, folders: path.split('/').slice(0, -1) })) : [];
    for (let depth = 1; left.length; depth++) {
      const tail = ({ folders }) => folders.slice(-depth).join('/');
      const alike = Map.groupBy(left, tail);
      left = left.filter((one) => {
        const apart = alike.get(tail(one)).length === 1 || one.folders.length <= depth;
        if (apart && one.folders.length) result.set(one.path, tail(one));
        return !apart;
      });
    }
  }
  return result;
}

/** Told to Rust with each list of files, so an answer is never about another one (filter.rs). */
let lists = 0;

export class Folder {
  /** As scanned: `{ name, path, children }` for folders, `{ name, path, open }` for files (folder.rs). */
  #scanned = $state.raw([]);
  scanning = $state(false);
  /** Null outside a Git repository. */
  git = $state.raw(null);
  /** Whether files changed, not only Git's records, since the tree was last read for it. */
  #filesChanged = false;
  #wb;
  #end;

  /** Without the filter: everything outside a repository, in a folder that is itself ignored, or without Git. */
  whole = $derived.by(() => {
    const { hideIgnored, allFiles } = this.#wb.prefs.values;
    return hideIgnored && this.git?.canHideIgnored ? withoutIgnored(this.#scanned, this.git, allFiles) : this.#scanned;
  });

  /** Its files, `{ node, folder }`, in the tree's order. */
  all = $derived(filesOf(this.whole));

  /** The name of the saved filter in use, or null. */
  saved = $derived.by(() => {
    const { savedFilters, folderFilters } = this.#wb.prefs.values;
    const name = folderFilters[this.path]?.saved;
    return savedFilters.some((filter) => filter.name === name) ? name : null;
  });

  /** As text, so that preferences written again are not another filter. */
  #filter = $derived.by(() => {
    const { savedFilters, folderFilters } = this.#wb.prefs.values;
    const used = folderFilters[this.path];
    const filter = used?.saved === undefined ? used : savedFilters.find(({ name }) => name === used.saved);
    return JSON.stringify(contentOf(filter ?? noFilter));
  });
  /** What the funnel says (filters.js); `filtered` when that leaves anything out. */
  filter = $derived(JSON.parse(this.#filter));
  filtered = $derived(isOn(this.filter));

  /** The last answer about the filter: `{ tree, count, wrong, whole, filter }`. */
  #sifted = $state.raw({ tree: [], count: 0, wrong: false, whole: null, filter: null });
  /** An answer is on its way; what was shown stays meanwhile. */
  filtering = $derived(this.filtered && (this.#sifted.whole !== this.whole || this.#sifted.filter !== this.filter));

  /** What is shown. */
  tree = $derived(this.filtered ? this.#sifted.tree : this.whole);
  /** How many files that is, of all there are. */
  count = $derived(this.filtered ? this.#sifted.count : this.all.length);
  /** The rule cannot be read: only one that was not written here. */
  wrong = $derived(this.filtered && this.#sifted.wrong);

  constructor(path, workbench) {
    this.path = path;
    this.#wb = workbench;
    this.#end = $effect.root(() => {
      $effect(() => {
        const { whole, filter } = this;
        if (this.filtered && whole.length) untrack(() => this.#wb.act(this.#sift()));
        // Nothing to ask about, or where the next filter starts from.
        else this.#sifted = { tree: whole, count: 0, wrong: false, whole, filter };
      });
    });
  }

  /** The window went to another folder. */
  close() { this.#end(); }

  #sift = merged(async () => {
    const { whole, filter, all } = this;
    if (!this.filtered) return;
    const { files, answer } = await this.ask('filter_files', { filter });
    // Of another tree meanwhile: that one is being asked about.
    if (files !== all) return;
    const kept = new Set((answer.files ?? []).map((at) => all[at].node));
    this.#sifted = { tree: only(whole, kept), count: kept.size, wrong: !!answer.wrong, whole, filter };
  });

  /** `{ files, version }`: the list Rust has, or is being given. */
  #list = { files: null, version: null };

  /** Asks filter.rs about the files of the folder: `{ files, answer }`, the places in the answer being those in `files`. */
  async ask(command, args) {
    const files = this.all;
    if (this.#list.files !== files) {
      const version = ++lists;
      const paths = files.map(({ node, folder }) => (folder ? `${folder}/${node.name}` : node.name));
      this.#list = { files, version: this.#wb.invoke('list_files', { list: this.#wb.windowLabel, version, files: paths }).then(() => version) };
    }
    const list = this.#list;
    try {
      return { files, answer: await this.#wb.invoke(command, { list: this.#wb.windowLabel, version: await list.version, ...args }) };
    } catch (error) {
      // The files changed while it was asked: about those, then.
      if (error?.code === 'unknown-list' && list !== this.#list) return this.ask(command, args);
      if (list === this.#list) this.#list = { files: null, version: null };
      throw error;
    }
  }

  /** The filter from now on; without one the folder forgets it. `{ saved: name }` is one of the user's own. */
  use(filter) {
    const { [this.path]: _, ...others } = this.#wb.prefs.values.folderFilters;
    return this.#wb.prefs.update({ folderFilters: filter && (filter.saved !== undefined || isOn(filter)) ? { ...others, [this.path]: filter } : others });
  }

  /** On top of what is chosen, which is then the folder's own. */
  change(patch) { return this.use({ ...this.filter, ...patch }); }

  /** Leaves a folder in it out of the tree. */
  hide(path) { return this.change({ hidden: [...this.filter.hidden, this.relative(path)] }); }

  refresh = merged(async () => {
    const { allFiles, showHidden, hideIgnored } = this.#wb.prefs.values;
    this.scanning = true;
    try {
      const scanned = await this.#wb.invoke('scan_folder', { path: this.path, filter: { allFiles, showHidden }, names: { ...knownNames, generated: generatedFolders } });
      const git = this.refreshGit();
      this.#wb.act(git);
      const status = Promise.all([git, this.#wb.changes.refresh()]);
      status.catch(() => {}); // Git's failure is told above.
      // Shown once Git has answered, so ignored files do not flash by.
      if (hideIgnored) await Promise.allSettled([git]);
      // The same files: nothing that lists them starts over.
      if (JSON.stringify(scanned) !== JSON.stringify(this.#scanned)) this.#scanned = scanned;
      return { status };
    } finally {
      this.scanning = false;
    }
  });

  /** After every scan and save. */
  refreshGit = merged(async () => {
    const status = await this.#wb.invoke('git_status', { path: this.path });
    this.git = status && new GitStatus(status);
  });

  /**
   * Another program changed something here (folder_watch.rs). Reading a large folder and asking Git
   * can take seconds: changes meanwhile share one more look, and as long as a look took nothing is
   * looked at again, so a program that keeps writing never keeps the disk busy.
   */
  changed({ files }) {
    this.#filesChanged ||= files;
    return this.#look();
  }

  #look = merged(async () => {
    const start = performance.now();
    const files = this.#filesChanged;
    this.#filesChanged = false;
    if (files) await (await this.#wb.refreshWorkspace())?.status; else await this.refreshGit();
    const took = performance.now() - start;
    await new Promise((resolve) => setTimeout(resolve, took));
  });

  /** Every file shown that can be read here, in the tree's order. */
  files = $derived(readerFiles(this.tree));

  /** Those with text in them, to search. */
  texts = $derived(textFiles(this.files));

  /** The texts a link can lead to and come from: a filter breaks none. */
  linked = $derived(this.filtered ? textFiles(readerFiles(this.whole)) : this.texts);

  contains(path) { return path.startsWith(this.path) && /^[\\/]/.test(path.slice(this.path.length)); }

  /** The path inside the folder, with "/", as Git writes it. */
  relative(path) { return path.slice(this.path.length).replaceAll('\\', '/').replace(/^\//, ''); }
}

export class GitStatus {
  constructor({ entries, dirtyFolders }) {
    this.entries = new Map(Object.entries(entries));
    this.dirtyFolders = new Set(dirtyFolders);
  }

  /** Not when the working folder is itself ignored: whoever opens it wants to see what is inside. */
  get canHideIgnored() { return this.entries.get('') !== 'ignored'; }

  /** The item's own state, or that of the nearest untracked or ignored folder around it ("" is the working folder itself). */
  stateOf(path) {
    const own = this.entries.get(path) ?? this.entries.get(`${path}/`);
    if (own) return own;
    for (let at = path; at;) {
      at = at.slice(0, Math.max(0, at.lastIndexOf('/')));
      const around = this.entries.get(at && `${at}/`);
      if (around) return around;
    }
    return null;
  }

  /** Git reports an untracked folder once, so the folders inside it count through their own state. */
  containsChanges(folder) {
    const state = this.stateOf(folder);
    return this.dirtyFolders.has(folder) || (state !== null && state !== 'ignored');
  }
}

/**
 * The tree without what Git ignores. `keepEmpty` is for the listing of all files; supported files are
 * listed without the folders that have none.
 */
export function withoutIgnored(tree, git, keepEmpty) {
  const ignored = (path) => (git.entries.get(path) ?? git.entries.get(`${path}/`)) === 'ignored';
  // From the top down, so an ignored folder takes everything inside with it.
  const walk = (nodes, inside) => nodes.flatMap((node) => {
    const path = inside + node.name;
    if (ignored(path)) return [];
    if (!node.children) return [node];
    const children = walk(node.children, `${path}/`);
    return keepEmpty || children.length ? [{ ...node, children }] : [];
  });
  return walk(tree, '');
}

const filesOf = (nodes, folder = '') => nodes.flatMap((node) => (node.children ? filesOf(node.children, folder ? `${folder}/${node.name}` : node.name) : [{ node, folder }]));

/** The tree with only these files, without the folders that have none. */
const only = (tree, kept) => tree.flatMap((node) => {
  if (!node.children) return kept.has(node) ? [node] : [];
  const children = only(node.children, kept);
  return children.length ? [{ ...node, children }] : [];
});

const textFiles = (paths) => paths.filter((path) => !viewerOf(kindOfName(path)));

/** The files of a tree that open in the reader. */
export const readerFiles = (tree) => tree.flatMap((node) => (node.children ? readerFiles(node.children) : node.open === 'reader' ? [node.path] : []));

export const gitLabels = {
  modified: ['M', 'Modificado'], added: ['A', 'Añadido'], untracked: ['U', 'Sin seguimiento'], conflicted: ['!', 'Conflicto'], ignored: ['', 'Ignorado'],
};

/** For comparing text without case or accents. */
export const fold = (text) => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();

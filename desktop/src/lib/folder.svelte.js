// The working folder: its file tree, the search in it, and what Git says about its files.

import { kindOfName, knownNames, viewerOf } from './fileTypes.js';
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

export class Folder {
  /** As scanned: `{ name, path, children }` for folders, `{ name, path, open }` for files (folder.rs). */
  #scanned = $state.raw([]);
  scanning = $state(false);
  /** Null outside a Git repository. */
  git = $state.raw(null);
  /** Whether files changed, not only Git's records, since the tree was last read for it. */
  #filesChanged = false;
  #wb;

  /** What is shown of the folder: everything outside a repository, in a folder that is itself ignored, or without Git. */
  tree = $derived.by(() => {
    const { hideIgnored, allFiles } = this.#wb.prefs.values;
    return hideIgnored && this.git?.canHideIgnored ? withoutIgnored(this.#scanned, this.git, allFiles) : this.#scanned;
  });

  constructor(path, workbench) {
    this.path = path;
    this.#wb = workbench;
  }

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

  /** Every file that can be read here, in the tree's order. */
  files = $derived(readerFiles(this.tree));

  /** Those with text in them, to search and to link to. */
  texts = $derived(this.files.filter((path) => !viewerOf(kindOfName(path))));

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

/** The files of a tree that open in the reader. */
export const readerFiles = (tree) => tree.flatMap((node) => (node.children ? readerFiles(node.children) : node.open === 'reader' ? [node.path] : []));

export const gitLabels = {
  modified: ['M', 'Modificado'], added: ['A', 'Añadido'], untracked: ['U', 'Sin seguimiento'], conflicted: ['!', 'Conflicto'], ignored: ['', 'Ignorado'],
};

/** For comparing text without case or accents. */
export const fold = (text) => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();

/** Files whose name has the text, then those whose path has it; each group in the tree's order. */
export function searchFiles(query, tree) {
  const needle = fold(query.trim()).replaceAll('\\', '/');
  if (!needle) return [];
  const names = [];
  const paths = [];
  const walk = (nodes, folder) => {
    for (const node of nodes) {
      if (node.children) walk(node.children, folder ? `${folder}/${node.name}` : node.name);
      else if (fold(node.name).includes(needle)) names.push({ node, folder });
      else if (folder && fold(`${folder}/${node.name}`).includes(needle)) paths.push({ node, folder });
    }
  };
  walk(tree, '');
  return names.concat(paths);
}

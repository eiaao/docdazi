// A Git repository for the in-memory stand-in: it answers as git_log.rs does, which the cases in tests/git-cases.json hold
// both to. Contents are texts; one with a NUL in it stands for a file that is not text.

const TEXT_LIMIT = 1 << 20;
const FULL = /^[0-9a-f]{40}$/;

function idOf(text) {
  let id = '';
  for (let seed = 0; id.length < 40; seed++) {
    let h = 0x811c9dc5 ^ Math.imul(seed + 1, 0x9e3779b1);
    for (let i = 0; i < text.length; i++) { h ^= text.charCodeAt(i); h = Math.imul(h, 0x01000193); }
    id += (Math.imul(h ^ (h >>> 15), 0x85ebca6b) >>> 0).toString(16).padStart(8, '0');
  }
  return id;
}

const fail = (code, message = code) => Object.assign(new Error(message), { code, message });
const plain = (text) => text.replace(/^\ufeff/, '').replaceAll('\r\n', '\n');

/** `root`: the folder of the repository; `disk`: the files on it by path, as memory.js has them; `compare`: that of compare.rs. */
export class MemoryGit {
  commits = new Map();
  blobs = new Map();
  /** Ids by name; remote ones as `origin/main`. */
  refs = new Map();
  remotes = new Map();
  tags = new Map();
  /** The branch that is checked out, or the commit. */
  branch = 'main';
  detached = null;
  /** Commits whose parents were not fetched. */
  shallow = new Set();
  /** Set to make every request fail with it. */
  broken = null;
  /** The latest request by what it is for. */
  #turns = new Map();
  #made = 0;

  constructor(root, disk, compare) { Object.assign(this, { root, disk, compare }); }

  // ------------------------------------------------ what a test or the preview does

  #store(text) { const id = idOf(`blob ${text}`); this.blobs.set(id, text); return id; }

  get head() { return this.detached ?? this.refs.get(this.branch) ?? null; }

  /** `files` are those that change: a text, or null for one that goes. */
  commit(message, files = {}, { author = '你', time = 1_700_000_000 + this.#made * 60, parents = this.head ? [this.head] : [], tags = [] } = {}) {
    const tree = new Map(parents[0] ? this.commits.get(parents[0]).tree : []);
    for (const [path, text] of Object.entries(files)) if (text === null) tree.delete(path); else tree.set(path, this.#store(text));
    const id = idOf(`commit ${++this.#made} ${message}`);
    this.commits.set(id, { id, parents, message, author, time, tree });
    if (this.detached) this.detached = id; else this.refs.set(this.branch, id);
    if (tags.length) this.tags.set(id, tags);
    return id;
  }

  checkout(branch, { from = null } = {}) {
    if (from !== null) this.refs.set(branch, FULL.test(from) ? from : this.refs.get(from));
    this.branch = branch;
    this.detached = null;
  }

  /** What the others changed since they parted from the branch that is checked out, put together. */
  merge(branches, message, options = {}) {
    const others = branches.map((name) => this.refs.get(name));
    const files = {};
    for (const other of others) {
      const base = this.commits.get(this.#base(this.head, other)).tree;
      const { tree } = this.commits.get(other);
      for (const path of new Set([...base.keys(), ...tree.keys()])) if (tree.get(path) !== base.get(path)) files[path] = tree.has(path) ? this.blobs.get(tree.get(path)) : null;
    }
    return this.commit(message, files, { ...options, parents: [this.head, ...others] });
  }

  // ------------------------------------------------ reading it

  #get(id) {
    if (!FULL.test(id)) throw fail('invalid-argument', id);
    const commit = this.commits.get(id);
    if (!commit) throw fail('git', `fatal: bad object ${id}`);
    return commit;
  }

  #parents(commit) { return this.shallow.has(commit.id) ? [] : commit.parents; }

  /** Everything reachable, the newest first. */
  #reachable(...ids) {
    const found = new Set();
    const waiting = [...ids];
    while (waiting.length) {
      const id = waiting.pop();
      if (found.has(id)) continue;
      found.add(id);
      waiting.push(...this.#parents(this.#get(id)));
    }
    const order = [...this.commits.keys()];
    return [...found].map((id) => this.commits.get(id)).sort((a, b) => b.time - a.time || order.indexOf(b.id) - order.indexOf(a.id));
  }

  #base(a, b) {
    const of = new Set(this.#reachable(a).map(({ id }) => id));
    return this.#reachable(b).find(({ id }) => of.has(id))?.id ?? null;
  }

  /** The path of the folder in the repository, ending with `/`, or nothing. */
  #prefix(folder) { return folder === this.root ? '' : `${folder.slice(this.root.length + 1)}/`; }

  #tell(commit, path) {
    const message = commit.message.trim();
    const subject = message.split('\n\n')[0].split('\n').map((line) => line.trim()).join(' ');
    return { id: commit.id, parents: this.#parents(commit), subject, message, author: commit.author, time: commit.time, tags: this.tags.get(commit.id) ?? [], ...(path !== undefined && { path }) };
  }

  #entries(before, after, prefix) {
    const inside = (tree) => new Map([...tree].filter(([path]) => path.startsWith(prefix)).map(([path, id]) => [path.slice(prefix.length), id]));
    const [old, now] = [inside(before), inside(after)];
    const files = [...new Set([...old.keys(), ...now.keys()])].filter((path) => old.get(path) !== now.get(path))
      .map((path) => ({ path, from: null, state: !old.has(path) ? 'added' : !now.has(path) ? 'deleted' : 'modified', kind: 'file', old: old.get(path) ?? null, new: now.get(path) ?? null }));
    // The same file under another name: all of it, or at least half.
    const lines = (id) => this.blobs.get(id).split('\n').filter(Boolean);
    for (const added of files.filter(({ state }) => state === 'added')) {
      const gone = files.filter(({ state }) => state === 'deleted');
      const share = ({ old: id }) => { if (id === added.new) return 1; const [a, b] = [lines(id), lines(added.new)]; return a.filter((line) => b.includes(line)).length / Math.max(1, a.length, b.length); };
      const best = gone.sort((a, b) => share(b) - share(a))[0];
      if (!best || share(best) < 0.5) continue;
      Object.assign(added, { state: 'renamed', from: best.path, old: best.old });
      files.splice(files.indexOf(best), 1);
    }
    return files.sort((a, b) => (a.path < b.path ? -1 : 1));
  }

  #filesOf(commit, prefix) { const [parent] = this.#parents(commit); return this.#entries(parent ? this.#get(parent).tree : new Map(), commit.tree, prefix); }

  #work(folder) {
    const tree = new Map();
    for (const [path, { text, data }] of this.disk) if (path.startsWith(`${this.root}/`)) tree.set(path.slice(this.root.length + 1), this.#store(data ?? plain(text)));
    return { tree, prefix: this.#prefix(folder) };
  }

  // ------------------------------------------------ the requests

  answer(command, { turn, folder, ...args }) {
    if (this.isLate({ turn })) throw fail('stale');
    if (this.broken) throw fail(this.broken.code, this.broken.message);
    return this[command](folder, args);
  }

  take({ of, no }) { this.#turns.set(of, Math.max(no, this.#turns.get(of) ?? 0)); }

  /** Whether a later request took the turn of one that was held back. */
  isLate({ turn }) { return !!turn && this.#turns.get(turn.of) > turn.no; }

  git_repository(folder) {
    const list = (refs, remote) => [...refs].sort(([a], [b]) => (a < b ? -1 : 1)).map(([name, id]) => ({ name, remote, id, time: this.commits.get(id).time }));
    return { branch: this.detached ? null : this.branch, head: this.head, branches: [...list(this.refs, false), ...list(this.remotes, true)], whole: folder === this.root };
  }

  git_line(folder, { from, path, count }) {
    const prefix = this.#prefix(folder);
    const commits = [];
    let commit = this.#get(from ?? this.head ?? '');
    let name = path;
    let last = null;
    while (commit && commits.length <= count) {
      const files = path === null && !prefix ? null : this.#filesOf(commit, prefix);
      const own = path === null ? null : files.find((file) => file.path === name || file.from === name);
      if (path === null ? !files || files.length : own) { last = commit; commits.push(this.#tell(commit, path === null ? undefined : name)); }
      if (own?.state === 'renamed' && own.path === name && commits.length <= count) name = own.from;
      [commit] = this.#parents(commit).map((id) => this.#get(id));
    }
    const next = commits.length > count ? commits.pop() : null;
    return { commits, next: next && { from: next.id, path: next.path ?? null }, cut: !next && !!last && this.shallow.has(last.id) };
  }

  #brought(folder, id) {
    const commit = this.#get(id);
    const [first, ...others] = this.#parents(commit);
    const known = new Set(this.#reachable(first).map((one) => one.id));
    const prefix = this.#prefix(folder);
    return this.#reachable(...others).filter((one) => !known.has(one.id) && (!prefix || (one.parents.length < 2 && this.#filesOf(one, prefix).length)));
  }

  git_merges(folder, { from, until }) {
    const counts = {};
    for (let id = from; id && id !== until; [id] = this.#parents(this.#get(id))) if (this.#parents(this.#get(id)).length > 1) counts[id] = this.#brought(folder, id).length;
    return counts;
  }

  git_merged(folder, { commit, skip, count }) {
    const all = this.#brought(folder, commit);
    return { commits: all.slice(skip, skip + count).map((one) => this.#tell(one)), next: all.length > skip + count ? skip + count : null };
  }

  git_search(folder, { from, query, skip, count }) {
    const words = query.trim().toLowerCase();
    const prefix = this.#prefix(folder);
    const all = this.#reachable(from).filter((commit) => !prefix || this.#filesOf(commit, prefix).length);
    const commits = [];
    for (let at = skip; at < all.length; at++) {
      const { id, message, author } = all[at];
      if (id.startsWith(words) || message.toLowerCase().includes(words) || author.toLowerCase().includes(words)) commits.push(this.#tell(all[at]));
      if (commits.length === count) return { commits, next: at + 1 };
    }
    return { commits, next: null };
  }

  git_commit(folder, { commit: id, show = false, path = null }) {
    const commit = this.#get(id ?? this.head ?? '');
    const told = (shown) => show && { shown: { commit: commit.id, path: null, versions: null, ...shown } };
    if (this.shallow.has(commit.id)) return { files: [], cut: true, ...told() };
    const files = this.#filesOf(commit, this.#prefix(folder));
    const file = files.find((one) => one.path === path) ?? files[0];
    return { files, cut: false, ...told(file && { path: file.path, versions: this.git_file(folder, { ...file, disk: false }) }) };
  }

  git_compare(folder, { from, to, own }) {
    if (to === null) {
      const { tree, prefix } = this.#work(folder);
      const files = this.#entries(this.#get(from).tree, tree, prefix);
      return { files: files.map((file) => ({ ...file, new: null })), base: from, apart: false };
    }
    const base = own ? this.#base(from, to) : from;
    if (!base) return { files: [], base: null, apart: true };
    return { files: this.#entries(this.#get(base).tree, this.#get(to).tree, this.#prefix(folder)), base, apart: false };
  }

  #blob(id) {
    if (!FULL.test(id)) throw fail('invalid-argument', id);
    if (!this.blobs.has(id)) throw fail('not-found', `${id} missing`);
    return this.blobs.get(id);
  }

  git_file(folder, { path, old, new: now, disk }) {
    const file = disk ? this.disk.get(`${folder}/${path}`) : null;
    if (disk && !file) throw fail('not-found', path);
    const sides = [old ? this.#blob(old) : '', disk ? file.data ?? file.text : now ? this.#blob(now) : ''];
    const nothing = { old: '', new: '', changes: [], rewritten: false };
    if (sides.some((text) => new TextEncoder().encode(text).length > TEXT_LIMIT)) return { why: 'large', ...nothing };
    if (sides.some((text) => text.includes('\0') || text.startsWith('data:'))) return { why: 'binary', ...nothing };
    const [before, after] = sides.map(plain);
    return { why: null, old: before, new: after, ...this.compare(before, after) };
  }

  /** A picture is kept as a `data:` address. */
  git_bytes(_, { object }) {
    const text = this.#blob(object);
    const [, base64] = text.split(';base64,');
    return base64 === undefined ? new TextEncoder().encode(text).buffer : Uint8Array.from(atob(base64), (c) => c.charCodeAt(0)).buffer;
  }

  text(object) { return this.#blob(object); }
}

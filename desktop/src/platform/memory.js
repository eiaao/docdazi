// In-memory stand-in for the Rust side (contract.md), for the browser preview and the tests.
// It keeps files, ownership, recovery records, preferences and the close/quit coordinator the
// way the native side does, and lets a test hold any command to prove the order of operations.

import { diffArrays } from 'diff';
import { kindOfName, viewerOf } from '../lib/fileTypes.js';
import { fold } from '../lib/folder.svelte.js';
import { MemoryGit } from './git.js';
import { allBack, covers, placeBack, rowsOf } from './restore.js';
import { countsOf, findIn, listOf, shownOf } from './filter.js';

const MAX_SIZE = 5_000_000;

function fail(code, extra = {}) {
  return Object.assign({ code, message: code }, extra);
}

function hash(text) {
  let h = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) { h ^= text.charCodeAt(i); h = Math.imul(h, 0x01000193); }
  return (h >>> 0).toString(16).padStart(8, '0') + text.length.toString(16);
}

function normalize(path) {
  const parts = [];
  for (const part of path.replace(/\\/g, '/').split('/')) {
    if (part === '..') parts.pop();
    else if (part !== '.' && part !== '') parts.push(part);
  }
  return '/' + parts.join('/');
}

function dirname(path) { return path.replace(/\/[^/]*$/, '') || '/'; }

function deferred() {
  let resolve;
  const promise = new Promise((r) => { resolve = r; });
  return { promise, resolve };
}

/** As compare.rs, for texts in which hardly anything stayed only by their words' lines. */
export function compareTexts(old, now) {
  const { changes, rewritten } = compareWithEdges(old, now);
  return { changes, rewritten };
}

/** `edges`: each stretch that differs with the blank lines around it. */
function compareWithEdges(old, now) {
  const lines = (text) => text.split('\n').map((line) => line.trimEnd());
  const [before, after] = [lines(old), lines(now)];
  const changes = [];
  let [a, c, joined] = [0, 0, false];
  for (const { added, removed, value } of diffArrays(before, after)) {
    if (!added && !removed) { a += value.length; c += value.length; joined = false; continue; }
    if (!joined) changes.push({ start: c, end: c, oldStart: a, oldEnd: a });
    joined = true;
    if (removed) changes.at(-1).oldEnd = a += value.length; else changes.at(-1).end = c += value.length;
  }
  const edges = changes.map((change) => ({ ...change }));
  for (const change of changes) {
    while (change.start < change.end && !after[change.end - 1]) change.end--;
    while (change.start < change.end && !after[change.start]) change.start++;
    while (change.oldStart < change.oldEnd && !before[change.oldEnd - 1]) change.oldEnd--;
    while (change.oldStart < change.oldEnd && !before[change.oldStart]) change.oldStart++;
  }
  const kept = changes.filter(({ start, end, oldStart, oldEnd }) => start < end || oldStart < oldEnd);
  const written = (list) => list.filter(Boolean).length;
  const rewritten = Math.min(written(before), written(after)) >= 10
    && kept.reduce((sum, { start, end }) => sum + written(after.slice(start, end)), 0) > written(after) * 0.8;
  return { changes: rewritten ? [] : kept, rewritten, edges };
}

export function createMemoryPlatform({ windowLabel = 'doc-memory', files = {}, prefs = {}, recent = [], recentFolders = [], session = null, recovery = [], peer = null, adopt = null } = {}) {
  // What the native side shares between windows; `peer` is the platform of another window.
  const core = peer?.core ?? { clock: 1, ids: 1, disk: new Map(), registry: new Map(), records: new Map(), windows: new Map(), moves: new Map(), openWindow: null,
    recent: { rev: 1, files: [...recent], folders: [...recentFolders], favorites: [] }, folderTabs: new Map(), versions: new Map(), seen: new Map(), steps: new Map(),
    notes: { rev: 0, last: 0, connected: false, notes: [], draft: null, targets: {} }, noteTexts: new Map(), sessions: new Map(), untaken: new Set(), lists: new Map(), repositories: [] };
  const { disk, registry, records } = core;
  for (const record of recovery) records.set(record.docId, record);
  const watchers = new Map();
  const listeners = new Map();
  const positions = new Map();
  const holds = new Map();
  const failures = new Map();
  let dropHandlers = null;
  const waiting = new Map();
  let prefState = { rev: 1, values: { ...prefs } };
  const own = { layout: { seq: -1, snapshot: session } };
  let lifecycleId = 0;
  let quitting = false;

  const state = {
    calls: [],
    replies: [],
    closed: false,
    quit: false,
    pendingOpens: [],
    floating: false,
    /** What `window_under_pointer` answers. */
    underPointer: null,
    /** What Git answers. */
    gitStatus: null,
    /** What `unseen_files` says besides the files. */
    switched: false,
    trouble: null,
    /** There is no recycle bin where the files are. */
    noTrash: false,
    /** What of the earlier versions of files with keys could not be deleted. */
    historyLeft: null,
    /** What `fetch_page` finds, by address. */
    pages: new Map(),
    fullscreen: false,
    /** The working folder whose changes are told. */
    watchedFolder: null,
    /** What the updater finds: `{ version, installable }`. */
    update: { version: null, installable: false },
    justUpdated: false,
  };

  function put(path, text, { lineEnding = 'lf', encoding = 'utf-8', data = null } = {}) {
    const old = disk.get(path);
    disk.set(path, { text, lineEnding, encoding, data, mtime: core.clock++, fileId: old?.fileId ?? core.ids++ });
  }
  for (const [path, text] of Object.entries(files)) put(path, text);

  const baseline = (file) => ({ fileId: String(file.fileId), size: file.text.length || (file.data?.length ?? 0), mtimeNs: String(file.mtime), hash: hash(file.text + (file.data ?? '')) });
  const matches = (file, expected) => file && (
    (String(file.fileId) === expected.fileId && file.text.length === expected.size && String(file.mtime) === expected.mtimeNs) || hash(file.text) === expected.hash);

  function emit(event, payload) {
    for (const handler of listeners.get(event) ?? []) handler({ event, payload });
  }

  core.windows.set(windowLabel, Object.assign(own, { emit, watchers }));

  /** Tells every window that shows the file. */
  function fileChanged(path) {
    const file = disk.get(path);
    for (const window of core.windows.values()) if (window.watchers.has(path)) window.emit('file-changed', { path, baseline: file ? baseline(file) : null });
  }

  function openWindow(options) {
    if (!core.openWindow) throw fail('io', { message: 'The browser preview has a single window.' });
    core.openWindow(options);
  }

  /** Of the encodings the tests use, only GBK lacks characters: here, those beyond the first plane. */
  function checkEncoding(text, encoding) {
    if (encoding === 'gbk' && /[\u{10000}-\u{10ffff}]/u.test(text)) throw fail('unencodable', { encodings: ['utf-8', 'gb18030'] });
  }

  function check(path, expected) {
    const file = disk.get(path);
    if (expected === 'absent') { if (file) throw fail('conflict', { disk: baseline(file) }); return; }
    if (expected === null) return;
    if (!matches(file, expected)) throw fail('conflict', { disk: file ? baseline(file) : null });
  }

  function changeRecent(change) {
    core.recent = { ...core.recent, rev: core.recent.rev + 1, ...change };
    for (const window of core.windows.values()) window.emit('recent-changed', core.recent);
    return core.recent;
  }
  const inFront = (path, list, limit) => [path, ...list.filter((item) => item !== path)].slice(0, limit);
  const addRecent = (path) => changeRecent({ files: inFront(path, core.recent.files, 12) });

  function classify(record) {
    if (!record.path) return 'restore-untitled';
    const file = disk.get(record.path);
    if (file && file.text === record.text) return 'discard';
    if (record.savingAs && disk.has(record.savingAs)) return 'restore-as-copy';
    if (file && hash(file.text) === record.baselineHash && !record.savingAs) return 'restore-to-path';
    return 'restore-as-copy';
  }

  const linesWith = (files, test) => files.flatMap((path) => (disk.get(path)?.text ?? '').split('\n').flatMap((text, line) => (test(text) ? [{ path, line, text: text.trim() }] : [])));

  function freeName(name) {
    let n = 1;
    while (disk.has(name(n))) n++;
    return name(n);
  }

  /** As folder.rs: only the parts the tests and the preview need of its rules. */
  function tree(folder, { allFiles, showHidden }) {
    const root = { children: new Map() };
    for (const path of disk.keys()) {
      if (!path.startsWith(folder + '/')) continue;
      const parts = path.slice(folder.length + 1).split('/');
      if (!showHidden && parts.some((part) => part.startsWith('.'))) continue;
      const file = disk.get(path);
      const open = kindOfName(path) || (!file.data && !/\.(exe|odt)$/i.test(path)) ? 'reader' : /\.exe$/i.test(path) ? 'reveal' : 'system';
      if (!allFiles && (open !== 'reader' || parts.slice(0, -1).includes('build'))) continue;
      let node = root;
      let at = folder;
      parts.forEach((name, i) => {
        at += '/' + name;
        if (!node.children.has(name)) node.children.set(name, i < parts.length - 1 ? { name, path: at, children: new Map() } : { name, path: at, open });
        node = node.children.get(name);
      });
    }
    const list = (node) => [...node.children.values()]
      .sort((a, b) => (!a.children === !b.children ? a.name.localeCompare(b.name, 'en', { numeric: true }) : a.children ? -1 : 1))
      .map((item) => (item.children ? { ...item, children: list(item) } : item));
    return list(root);
  }

  function listed(list, version) {
    const held = core.lists.get(list);
    if (held?.version !== version) throw fail('unknown-list');
    return held.files;
  }

  // ------------------------------------------------ what was seen last, as seen.rs

  const isWatched = (root, path) => {
    const parts = path.startsWith(root + '/') ? path.slice(root.length + 1).split('/') : [];
    const name = parts.pop();
    return !!name && !/\.log$/i.test(name) && !parts.some((part) => part.startsWith('.') || ['build', 'node_modules'].includes(part));
  };
  const isRead = (path) => !!kindOfName(path) || !disk.get(path).data;
  const isSecret = (path) => /^(\.env|id_(rsa|dsa|ecdsa|ed25519))|\.(pem|key|ppk|p12|pfx|jks|keystore)$|^(\.npmrc|\.pypirc|[._]netrc|\.pgpass|\.htpasswd)$|credential|secret/i.test(path.split('/').pop());
  function whyNot(path, file) {
    if (isSecret(path)) return 'secret';
    if (file.data) return 'binary';
    return file.text.length > 1 << 20 ? 'large' : null;
  }
  const hashOf = (file) => baseline(file).hash;
  const entryOf = (path, file) => { const why = whyNot(path, file); return { hash: hashOf(file), text: why ? null : file.text, why }; };
  const tracks = () => prefState.values.trackChanges !== false;

  /** The entries of a folder. The first time all that is in it counts as seen. */
  function seenIn(root) {
    if (!core.seen.has(root)) core.seen.set(root, new Map([...disk].filter(([path]) => isWatched(root, path) && isRead(path)).map(([path, file]) => [path, entryOf(path, file)])));
    return core.seen.get(root);
  }

  function against(path, entry, file, text = file.text) {
    const why = entry.why ?? whyNot(path, file);
    if (why) return { state: 'changed', why, old: null, changes: [], rewritten: false };
    const [old, now] = [plainOf(entry.text), plainOf(text)];
    if (old === now) return null;
    const { changes, rewritten, edges } = compareWithEdges(old, now);
    const rows = rowsOf(old, now, changes, edges, separatorOf(path));
    return { state: 'changed', why: null, old, changes: changes.map((change, i) => (rows[i].length ? { ...change, rows: rows[i] } : change)), rewritten };
  }

  const plainOf = (text) => text.replace(/^\ufeff/, '').replace(/\r\n?/g, '\n');
  const separatorOf = (path) => ({ csv: ',', tsv: '\t' })[path.split('.').pop().toLowerCase()];

  /** `based`: the hash of the text it was made from; undefined when the app made the file. */
  function savedHere(path, based) {
    if (!tracks()) return;
    for (const [root, known] of core.seen) {
      if (isWatched(root, path) && (based === undefined || known.get(path)?.hash === based)) known.set(path, entryOf(path, disk.get(path)));
    }
  }

  function unseen(root) {
    const known = seenIn(root);
    const found = [];
    for (const [path, file] of disk) {
      if (!isWatched(root, path) || !isRead(path)) continue;
      const entry = known.get(path);
      const now = hashOf(file);
      if (entry?.hash === now) continue;
      if (!entry) { found.push({ path, state: 'new', from: null, count: null, why: null, hash: now }); continue; }
      const result = against(path, entry, file);
      if (result) found.push({ path, state: 'changed', from: null, count: result.why || result.rewritten ? null : result.changes.length, why: result.why, hash: now });
    }
    for (const [path, entry] of known) {
      if (disk.has(path)) continue;
      const other = found.filter((file) => file.state === 'new' && file.hash === entry.hash);
      if (other.length === 1) Object.assign(other[0], { state: 'renamed', from: path });
      else found.push({ path, state: 'deleted', from: null, count: null, why: entry.why, hash: null });
    }
    return found.sort((a, b) => a.path.localeCompare(b.path, 'en', { numeric: true }));
  }

  // ------------------------------------------------ taking it back, as seen/steps.rs

  /** `entries`: `[folder, path, entry]` as they were. `back` undoes the rest and says where the file is then. */
  function stepped(done, entries, back) {
    const step = ++core.ids;
    core.steps.set(step, { entries, back });
    return { step, path: null, document: null, compared: null, ...done };
  }

  function rewrite(folder, path, asked, change) {
    const [entry, file] = [seenIn(folder).get(path), disk.get(path)];
    if (entry?.text == null) throw fail('not-kept');
    const went = () => fail('conflict', { disk: file ? baseline(file) : null });
    if (!file || hashOf(file) !== asked) throw went();
    const text = change(plainOf(entry.text), file.text);
    if (text === null) throw went();
    checkEncoding(text, file.encoding);
    const write = (next) => { commands.keep_version({ path, text: disk.get(path).text }); put(path, next, file); fileChanged(path); return { path, document: commands.read_document({ path }) }; };
    const done = write(text);
    const now = hashOf(disk.get(path));
    let compared = { from: null, why: null, hash: now, old: null, changes: [], rewritten: false, moved: false, ...(against(path, entry, disk.get(path)) ?? { state: 'same' }) };
    const entries = [];
    if (!compared.changes.length && !compared.rewritten) {
      compared = { ...compared, state: 'same', old: null };
      entries.push([folder, path, entry]);
      seenIn(folder).set(path, entryOf(path, disk.get(path)));
    }
    return stepped({ ...done, compared }, entries, () => { check(path, { hash: now }); return write(file.text); });
  }

  // ------------------------------------------------ remarks, as inbox.rs and place.rs

  const { notes: book } = core;
  const noteOf = (id) => book.notes.find((note) => note.id === id) ?? (() => { throw fail('stale'); })();
  /** Every window hears of it, as when the command line says something. */
  function noted() {
    book.rev++;
    for (const window of core.windows.values()) window.emit('notes-changed');
  }
  const go = (note, to) => Object.assign(note, { state: to, at: Date.now() });
  const batchOf = (ids) => {
    const batches = new Set(ids.map((id) => noteOf(id)).filter(({ state: at }) => at === 'sent' || at === 'got').map(({ batch }) => batch));
    return book.notes.filter((note) => ids.includes(note.id) || (batches.has(note.batch) && (note.state === 'sent' || note.state === 'got')));
  };

  function placeIn(note, text) {
    const { place, base, secret } = note;
    const same = hash(text) === base;
    const own = place.lines.join('\n');
    if (same || secret) return { standing: same ? 'same' : 'lost', start: same ? place.start : 0, end: same ? place.end : 0, quoted: same && !place.stale, was: place.cell ? place.quote : own, now: place.cell ? place.quote : own };
    const [before, after] = [core.noteTexts.get(base).split('\n'), text.split('\n')];
    if (compareTexts(before.join('\n'), text).rewritten) return { standing: 'lost', start: 0, end: 0, quoted: false, was: own, now: '' };
    /** The line now of every line that stayed. */
    const to = new Map();
    let [a, c] = [0, 0];
    for (const { added, removed, value } of diffArrays(before, after)) {
      if (!added && !removed) value.forEach((_, i) => to.set(a + i, c + i));
      if (!added) a += value.length;
      if (!removed) c += value.length;
    }
    const known = Array.from({ length: place.end - place.start }, (_, i) => to.get(place.start + i));
    const all = known.every((line) => line !== undefined);
    let start = all ? known[0] : (to.get(place.start - 1) ?? -1) + 1;
    let end = all ? known.at(-1) + 1 : to.get(place.end) ?? after.length;
    while (start < end && !after[start]) start++;
    while (start < end && !after[end - 1]) end--;
    const standing = start >= end ? 'gone' : all ? 'same' : 'changed';
    const now = text.split('\n').slice(start, end).join('\n');
    if (!place.cell) return { standing, start, end, quoted: now.includes(place.quote) && !place.stale, was: own, now };
    const value = (line) => line.split(/[|,\t]/).filter((cell, i, all) => (cell || (i && i < all.length - 1))).map((cell) => cell.trim())[place.cell.column] ?? '';
    return { standing: value(now) === value(own) ? 'same' : standing, start, end, quoted: standing === 'same', was: value(own), now: value(now) };
  }

  /** As they go out: with the places they have in the files now. */
  function sendAs(notes, to, more) {
    for (const note of notes) {
      const text = disk.get(note.file)?.text;
      const found = text === undefined ? null : placeIn(note, text);
      if (found && (found.standing === 'same' || found.standing === 'changed') && !note.secret) {
        Object.assign(note.place, { start: found.start, end: found.end, stale: !found.quoted, lines: text.split('\n').slice(found.start, found.end) });
        note.base = hash(text);
        core.noteTexts.set(note.base, text);
      }
      core.untaken.delete(note.batch);
      Object.assign(go(note, to), more);
    }
  }

  /** Sends a lifecycle event to the window and resolves with its reply. */
  function lifecycle(kind) {
    const id = ++lifecycleId;
    waiting.set(id, deferred());
    emit('lifecycle', { kind, id });
    return waiting.get(id).promise;
  }

  function releaseWindow() {
    for (const [key, entry] of registry) if (entry.windowLabel === windowLabel) registry.delete(key);
  }

  const commands = {
    claim_open({ path, windowLabel: label, tabId, requestId }) {
      const key = normalize(path);
      const entry = registry.get(key);
      if (entry?.state === 'owned') return { status: 'owned', windowLabel: entry.windowLabel, tabId: entry.tabId };
      if (entry) return { status: 'busy' };
      registry.set(key, { state: 'opening', requestId, windowLabel: label, tabId });
      return { status: 'claimed', key };
    },
    commit_open({ key, requestId }) {
      const entry = registry.get(key);
      if (entry?.state !== 'opening' || entry.requestId !== requestId) throw fail('stale');
      registry.set(key, { state: 'owned', windowLabel: entry.windowLabel, tabId: entry.tabId });
    },
    cancel_open({ key, requestId }) {
      const entry = registry.get(key);
      if (entry?.state === 'opening' && entry.requestId === requestId) registry.delete(key);
    },
    release({ key, windowLabel: label, tabId }) {
      const entry = registry.get(key);
      if (entry?.state === 'owned' && entry.windowLabel === label && entry.tabId === tabId) registry.delete(key);
    },
    transfer_owner({ key, fromLabel, toLabel, tabId }) {
      const entry = registry.get(key);
      if (entry?.state !== 'owned' || entry.windowLabel !== fromLabel || entry.tabId !== tabId) throw fail('stale');
      registry.set(key, { ...entry, windowLabel: toLabel });
    },
    read_document({ path }) {
      const file = disk.get(path);
      if (file && viewerOf(kindOfName(path))) return { text: '', lineEnding: 'lf', encoding: 'utf-8', baseline: baseline(file), size: baseline(file).size, tail: null };
      if (!file || file.data) throw fail(file ? 'not-text' : 'not-found');
      if (file.text.length > MAX_SIZE) throw fail('too-large');
      if (/[\u0000-\u0008\u000e-\u001a]/.test(file.text)) throw fail('not-text');
      return { text: file.text, lineEnding: file.lineEnding, encoding: file.encoding, baseline: baseline(file), size: file.text.length, tail: null };
    },
    read_text({ path }) { return this.read_document({ path }).text; },
    write_document({ path, text, lineEnding, encoding, expected, based }) {
      checkEncoding(text, encoding);
      check(path, expected);
      put(path, text, { lineEnding, encoding });
      savedHere(path, based ?? undefined);
      return { baseline: baseline(disk.get(path)) };
    },
    save_as({ fromKey, path, windowLabel: label, tabId, text, lineEnding, encoding, expected }) {
      checkEncoding(text, encoding);
      const key = normalize(path);
      const entry = registry.get(key);
      if (entry && !(entry.state === 'owned' && entry.tabId === tabId)) throw fail(entry.state === 'owned' ? 'owned' : 'busy');
      check(path, expected);
      put(path, text, { lineEnding, encoding });
      savedHere(path);
      if (fromKey && fromKey !== key) registry.delete(fromKey);
      registry.set(key, { state: 'owned', windowLabel: label, tabId });
      return { key, baseline: baseline(disk.get(path)) };
    },
    stat_document({ path }) {
      const file = disk.get(path);
      return file ? baseline(file) : null;
    },
    watch({ path, windowLabel: label }) { watchers.set(path, label); },
    unwatch({ path }) { watchers.delete(path); },
    watch_folder({ path }) { state.watchedFolder = path; },
    unwatch_folder() { state.watchedFolder = null; },
    write_recovery({ record }) { records.set(record.docId, structuredClone(record)); },
    delete_recovery({ docId, version }) {
      const record = records.get(docId);
      if (record && record.version <= version) records.delete(docId);
    },
    preserve_draft({ docId, suggestedName, text }) {
      const stamp = new Date().toISOString().slice(0, 19).replace('T', ' ').replace(/:/g, '-');
      let path = `/memory/Recovered/${suggestedName} ${stamp} ${docId.slice(0, 8)}.md`;
      for (let n = 2; disk.has(path); n++) path = path.replace(/( \d+)?\.md$/, ` ${n}.md`);
      put(path, text);
      addRecent(path);
      return { path };
    },
    take_recovery() { return [...records.values()].map((record) => ({ record, disposition: classify(record) })); },
    report_layout({ seq, snapshot }) {
      if (seq > own.layout.seq) own.layout = { seq, snapshot: structuredClone(snapshot) };
    },
    get_window_init() {
      const entries = commands.take_recovery();
      for (const entry of entries) if (entry.disposition === 'discard') records.delete(entry.record.docId);
      const pendingOpens = state.pendingOpens.splice(0);
      return { snapshot: own.layout.snapshot, recovery: entries.filter((entry) => entry.disposition !== 'discard'), pendingOpens, prefs: prefState, adopt };
    },
    get_prefs() { return prefState; },
    update_prefs({ patch }) {
      const values = { ...prefState.values, ...patch };
      for (const [key, value] of Object.entries(patch)) if (value === null) delete values[key];
      prefState = { rev: prefState.rev + 1, values };
      emit('prefs-changed', prefState);
      return prefState;
    },
    add_recent_file({ path }) { return addRecent(path); },
    get_recent_files() { return core.recent; },
    add_recent_folder({ path }) { return changeRecent({ folders: inFront(path, core.recent.folders, 10) }); },
    remove_recent_folder({ path }) { return changeRecent({ folders: core.recent.folders.filter((item) => item !== path) }); },
    clear_recent_folders() { return changeRecent({ folders: [] }); },
    remember_folder_tabs({ path, snapshot }) {
      core.folderTabs.set(path, structuredClone(snapshot));
      for (const folder of core.folderTabs.keys()) if (!core.recent.folders.includes(folder)) core.folderTabs.delete(folder);
    },
    folder_tabs({ path }) { return (core.recent.folders.includes(path) && core.folderTabs.get(path)) || null; },
    remove_recent_file({ path }) { return changeRecent({ files: core.recent.files.filter((item) => item !== path) }); },
    clear_recent_files() { return changeRecent({ files: [] }); },
    toggle_favorite({ path }) {
      const { favorites } = core.recent;
      return changeRecent({ favorites: favorites.includes(path) ? favorites.filter((item) => item !== path) : [...favorites, path] });
    },
    other_windows({ windowLabel: label }) {
      return [...core.windows].filter(([other, window]) => other !== label && window.layout.snapshot).map(([other, window]) => ({ windowLabel: other, snapshot: window.layout.snapshot }));
    },
    close_tab_in({ windowLabel: label, tabId }) { core.windows.get(label).emit('close-tab', { tabId }); },
    search_files({ files, query }) { return linesWith(files, (line) => fold(line).includes(fold(query.trim()))); },
    find_mentions({ path, files, beside }) {
      const name = path.split('/').pop().replace(/\.[^.]+$/, '').toLowerCase();
      const others = beside ? [...files, ...[...disk.keys()].filter((item) => dirname(item) === dirname(path))] : files;
      return linesWith(others.filter((item) => item !== path && kindOfName(item) === 'markdown'), (line) => new RegExp(`\\[\\[(.*/)?${name}(\\.md)?[\\]#|]|[(/]${name}\\.md[)#]`, 'i').test(line));
    },
    first_file({ paths }) { return paths.find((path) => disk.has(normalize(path))) ?? null; },
    create_note({ path, text }) {
      if (disk.has(path)) throw fail('already-exists');
      put(path, text);
      savedHere(path);
    },
    duplicate_file({ path, word, text }) {
      const [, stem, extension] = /^(.*?)(\.[^./]+)?$/.exec(path);
      const copy = freeName((n) => `${stem} ${word}${n > 1 ? ` ${n}` : ''}${extension ?? ''}`);
      put(copy, text ?? disk.get(path).text);
      savedHere(copy);
      return copy;
    },
    copy_file({ from, to }) { const { text, ...options } = disk.get(from); put(to, text, options); savedHere(to); fileChanged(to); },
    picture_png({ path }) { throw fail('io', { message: path }); },
    save_image({ docPath, extension, data }) {
      const path = freeName((n) => `${dirname(docPath)}/assets/pasted${n > 1 ? `-${n}` : ''}.${extension}`);
      put(path, '', { data: `data:image/${extension};base64,${data}` });
      return path.slice(dirname(docPath).length + 1);
    },
    add_image({ docPath, image }) {
      const folder = `${dirname(docPath)}/`;
      if (image.startsWith(folder)) return image.slice(folder.length);
      put(`${folder}assets/${image.split('/').pop()}`, '', { data: disk.get(image)?.data });
      return `assets/${image.split('/').pop()}`;
    },
    file_versions({ path }) { return { secret: isSecret(path), left: state.historyLeft, versions: (core.versions.get(path) ?? []).map(({ time }) => ({ time })) }; },
    take_history_left() { const { historyLeft } = state; return historyLeft ? [historyLeft] : []; },
    version_text({ path, time }) { return core.versions.get(path).find((version) => version.time === time).text; },
    restore_version({ path, time }) {
      try { this.read_document({ path }); } catch {
        const { lineEnding } = disk.get(path);
        put(path, this.version_text({ path, time }), { lineEnding, encoding: 'utf-8' });
        savedHere(path);
        return;
      }
      throw fail('conflict');
    },
    keep_version({ path, text }) { if (!isSecret(path)) core.versions.set(path, [{ time: Date.now(), text }, ...(core.versions.get(path) ?? [])]); },
    find_folder({ path }) {
      const folder = normalize(path);
      if (!commands.is_dir({ path })) return { path: null, windowLabel: null };
      const shown = [...core.windows].find(([, window]) => window.layout.snapshot?.workspace === folder);
      return { path: folder, windowLabel: shown?.[0] ?? null };
    },
    remember_position({ path, offset }) { if (offset > 0) positions.set(path, offset); else positions.delete(path); },
    get_position({ path }) { return positions.get(path) ?? null; },
    open_external({ url }) { window.open(url, '_blank', 'noopener'); },
    reveal_in_folder() {},
    open_with_system() {},
    set_title({ title }) { document.title = title; },
    focus_window({ windowLabel: label, tabId, line }) { state.focused = label; if (tabId) core.windows.get(label)?.emit('show-tab', { tabId, line: line ?? null }); },
    open_window({ snapshot }) { openWindow({ session: snapshot }); },
    close_window() { requestClose(); },
    set_floating({ floating }) { state.floating = floating; },
    async move_tab({ toLabel, snapshot, payload }) {
      const id = String(core.ids++);
      const answer = deferred();
      core.moves.set(id, answer);
      const adoption = { id, payload: JSON.parse(JSON.stringify(payload)) };
      if (toLabel) core.windows.get(toLabel).emit('adopt-tab', adoption);
      else openWindow({ session: snapshot, adopt: adoption });
      const error = await answer.promise;
      if (error) throw fail('io', { message: error });
    },
    adopt_reply({ id, error }) { core.moves.get(id).resolve(error); },
    window_under_pointer() { return state.underPointer; },
    app_version() { return '0.1.0'; },
    resolve_asset({ docPath, src }) {
      const clean = decodeURIComponent(src.split(/[?#]/)[0]);
      const path = normalize(/^\//.test(clean) ? clean : dirname(docPath) + '/' + clean);
      // As in Rust: images only.
      if (!/\.(png|jpe?g|gif|webp|svg|bmp|ico|avif)$/i.test(path)) throw fail('not-an-image', { message: path });
      return path;
    },
    scan_folder({ path, filter }) {
      if (!commands.is_dir({ path })) throw fail('not-a-folder', { message: path });
      return tree(normalize(path), filter);
    },
    list_files({ list, version, files: paths }) { core.lists.set(list, { version, files: listOf(paths) }); },
    filter_files({ list, version, filter }) {
      const shown = shownOf(listed(list, version), filter);
      return shown ? { files: shown } : { wrong: 'rule' };
    },
    find_files({ list, version, filter, query, regex }) { return findIn(listed(list, version), filter, query, regex); },
    count_files({ list, version, filters }) { return countsOf(listed(list, version), filters); },
    async fetch_page({ url }) {
      if (!state.pages.has(url)) throw fail('http-status', { message: '404' });
      return { text: state.pages.get(url), source: url };
    },
    update_installable() { return state.update.installable; },
    ready_update() { return null; },
    download_update() {
      emit('update-progress', { fraction: 0.5 });
      emit('update-ready', { version: state.update.version });
      return state.update.version;
    },
    just_updated() { return state.justUpdated; },
    list_terminals() { return [{ id: 'wt', name: 'Windows Terminal' }, { id: 'cmd', name: 'CMD' }]; },
    open_terminal() {},
    run_script() {},
    stop_run({ id }) { emit('run-ended', { id, status: 1 }); },
    set_fullscreen({ fullscreen }) { state.fullscreen = fullscreen; },
    /** Keeps what would be printed, for the tests to look at. */
    print_pdf({ path }) { put(path, '', { data: document.getElementById('print').outerHTML }); },
    git_status() { return state.gitStatus; },
    unseen_files({ folder }) {
      if (!tracks()) return { files: [], switched: false, trouble: null };
      const { trouble } = state;
      state.trouble = null;
      const found = unseen(folder);
      if (!found.length) state.switched = false;
      return { files: found, switched: state.switched, trouble };
    },
    compare_seen({ folder, path, hash: asked, text }) {
      const plain = (kind, more) => ({ state: kind, from: null, why: null, hash: null, old: null, changes: [], rewritten: false, moved: false, ...more });
      if (!tracks() || !isWatched(folder, path)) return plain('unknown');
      const entry = seenIn(folder).get(path);
      const file = disk.get(path);
      if (!file) return entry ? plain('deleted', { why: entry.why, old: entry.text }) : plain('unknown');
      const now = hashOf(file);
      if (!entry) {
        const listed = unseen(folder).find((item) => item.path === path);
        return listed ? plain(listed.state, { from: listed.from?.slice(folder.length + 1) ?? null, hash: now, moved: now !== asked }) : plain('unknown');
      }
      if (entry.hash === asked) return plain('same');
      if (text === null && now !== asked) return plain('unknown', { moved: true });
      const result = against(path, entry, file, text ?? file.text);
      return result ? plain('changed', { hash: asked, ...result }) : plain('same');
    },
    mark_seen({ files: looked }) {
      const before = [];
      for (const [folder, known] of core.seen) {
        const set = (path, entry) => { before.push([folder, path, known.get(path)]); if (entry) known.set(path, entry); else known.delete(path); };
        const list = unseen(folder);
        for (const { path, hash: seen, text } of looked.filter((item) => isWatched(folder, item.path))) {
          const file = disk.get(path);
          const from = list.find((item) => item.path === path)?.from;
          if (!seen) { if (!file) set(path, null); continue; }
          if (file && hashOf(file) === seen) set(path, entryOf(path, file));
          else if (text !== null) set(path, { hash: seen, text, why: null });
          if (from) set(from, null);
        }
      }
      return stepped({}, before, () => ({})).step;
    },
    restore_place({ folder, path, hash: asked, place }) {
      return rewrite(folder, path, asked, (old, now) => {
        const { changes, edges } = compareWithEdges(old, plainOf(now));
        const same = (other) => ['start', 'end', 'oldStart', 'oldEnd'].every((key) => other[key] === place[key]);
        if (changes.some(same)) return placeBack(old, now, edges.find((edge) => covers(edge, place)));
        return rowsOf(old, plainOf(now), changes, edges, separatorOf(path)).flat().some(same) ? placeBack(old, now, place) : null;
      });
    },
    restore_file({ folder, path, hash: asked, listed }) {
      const known = seenIn(folder);
      const [entry, file] = [known.get(path), disk.get(path)];
      if (!asked) {
        if (entry?.text == null) throw fail('not-kept');
        if (file) throw fail('conflict', { disk: baseline(file) });
        put(path, entry.text);
        fileChanged(path);
        return stepped({ path, document: commands.read_document({ path }) }, [], () => { check(path, { hash: hash(entry.text) }); disk.delete(path); fileChanged(path); return {}; });
      }
      if (entry) return rewrite(folder, path, asked, allBack);
      if (!file || hashOf(file) !== asked) throw fail('conflict', { disk: file ? baseline(file) : null });
      const from = unseen(folder).find((item) => item.path === path)?.from ?? null;
      if ((listed === 'renamed') !== !!from) throw fail('conflict', { disk: baseline(file) });
      if (!from && state.noTrash) throw fail('no-trash');
      const move = (a, b) => {
        if (b && disk.has(b)) throw fail('already-exists');
        if (b) { disk.set(b, disk.get(a)); for (const note of book.notes) if (note.file === a) note.file = b; }
        disk.delete(a);
        for (const one of [a, b]) if (one) fileChanged(one);
      };
      move(path, from);
      return stepped({ path: from }, [], () => {
        if (from) move(from, path);
        else { if (disk.has(path)) throw fail('already-exists'); disk.set(path, file); fileChanged(path); }
        return { path };
      });
    },
    undo_step({ step }) {
      const kept = core.steps.get(step);
      if (!kept) throw fail('stale');
      const undone = { path: null, document: null, ...kept.back() };
      core.steps.delete(step);
      for (const [folder, path, entry] of kept.entries.toReversed()) { const known = seenIn(folder); if (entry) known.set(path, entry); else known.delete(path); }
      return undone;
    },
    seen_size() { return [...core.seen.values()].flatMap((known) => [...known.values()]).reduce((sum, { text }) => sum + (text?.length ?? 0), 0); },
    clear_seen() { core.seen.clear(); core.steps.clear(); },
    notes_overview() {
      const pending = new Set(book.notes.filter(({ state: at }) => at === 'sent' || at === 'got').map(({ to }) => to));
      return { ...book, sessions: [...core.sessions.values()].filter(({ presence, key }) => presence !== 'away' || pending.has(key)), untaken: [...core.untaken] };
    },
    begin_note({ path, text, place }) {
      if (book.draft?.words.trim()) return;
      const secret = whyNot(path, { text }) === 'secret';
      const base = hash(text);
      if (!secret) core.noteTexts.set(base, text);
      const own = secret ? { ...place, quote: '', heading: '', cell: null, lines: [] } : { ...place, lines: text.split('\n').slice(place.start, place.end) };
      book.draft = { file: path, base, secret, words: '', place: own };
      noted();
    },
    keep_note_draft({ words }) { book.draft.words = words; },
    drop_note_draft() { book.draft = null; noted(); },
    add_note({ words }) {
      const { words: _, ...about } = book.draft;
      const note = { id: ++book.last, ...about, messages: [{ ai: false, text: words, at: Date.now() }], state: 'draft', was: null, round: 1, to: null, toName: '', batch: null, at: Date.now() };
      book.notes.push(note);
      book.draft = null;
      noted();
      return note;
    },
    edit_note({ id, words }) { noteOf(id).messages.at(-1).text = words; noted(); },
    ask_again({ id, words }) {
      const note = noteOf(id);
      note.messages.push({ ai: false, text: words, at: Date.now() });
      note.round++;
      note.was = note.state;
      go(note, 'draft');
      noted();
    },
    solve_note({ id, solved }) {
      const note = noteOf(id);
      const before = note.was ?? 'replied';
      note.was = solved ? note.state : null;
      go(note, solved ? 'solved' : before);
      noted();
    },
    remove_note({ id }) {
      const note = structuredClone(noteOf(id));
      if (note.state === 'draft' && note.round > 1) { const own = noteOf(id); own.messages.pop(); own.round--; go(own, own.was); own.was = null; }
      else book.notes.splice(book.notes.indexOf(noteOf(id)), 1);
      noted();
      return note;
    },
    restore_note({ note }) { book.notes = [...book.notes.filter(({ id }) => id !== note.id), note].sort((a, b) => a.id - b.id); noted(); },
    choose_ai({ folder, session: key }) { book.targets[folder] = key; noted(); },
    locate_notes({ path, text }) { return Object.fromEntries(book.notes.filter(({ file }) => file === path).map((note) => [note.id, placeIn(note, text)])); },
    hand_over({ ids, to }) {
      if (!core.sessions.has(to)) throw fail('stale');
      const batch = String(core.ids++);
      sendAs(batchOf(ids), 'sent', { to, toName: core.sessions.get(to).name, batch });
      core.untaken.add(batch);
      noted();
    },
    notes_as_text({ ids }) { return batchOf(ids).map((note) => `${note.id}. ${note.file}\n   ${note.place.quote}\n   ${note.messages.at(-1).text}`).join('\n'); },
    notes_copied({ ids }) { sendAs(batchOf(ids), 'copied', { to: null, batch: null }); noted(); },
    how_to_connect() { return { wsl: "sh '/mnt/c/DocDazi/docdazi.sh' connect", windows: "'C:/DocDazi/docdazi-cli.exe' connect" }; },
    is_dir({ path }) {
      const folder = normalize(path);
      return [...disk.keys()].some((item) => item.startsWith(folder + '/'));
    },
    request_quit({ reason } = {}) {
      if (quitting) return;
      quitting = true;
      (async () => {
        const prepared = await lifecycle('quit-prepare');
        if (!prepared.ok) { quitting = false; emit('lifecycle', { kind: 'quit-abort', id: ++lifecycleId }); return; }
        commands.report_layout({ seq: prepared.seq, snapshot: prepared.snapshot });
        await lifecycle('quit-commit');
        releaseWindow();
        state.quit = reason ?? true;
      })();
    },
    lifecycle_reply({ id, reply: answer }) {
      if (!waiting.has(id)) throw fail('stale');
      state.replies.push({ id, ...answer });
      waiting.get(id).resolve(answer);
    },
  };

  /** The repository around a folder. */
  const repositoryOf = (folder) => core.repositories.find(({ root }) => folder === root || folder.startsWith(`${root}/`));
  for (const name of ['repository', 'line', 'merges', 'merged', 'search', 'commit', 'compare', 'file', 'bytes']) {
    commands[`git_${name}`] = (args) => {
      const repository = repositoryOf(args.folder);
      if (!repository) { if (name === 'repository') return null; throw fail('git', { message: 'fatal: not a git repository' }); }
      return repository.answer(`git_${name}`, args);
    };
  }
  Object.assign(commands, {
    git_save_version({ folder, object, to }) {
      if (registry.has(normalize(to))) throw fail('owned');
      const text = repositoryOf(folder).text(object);
      if (text.startsWith('data:')) put(to, '', { data: text }); else put(to, text);
      savedHere(to);
    },
    git_stop() {},
  });

  async function invoke(cmd, args = {}) {
    state.calls.push({ cmd, args });
    if (args.turn) repositoryOf(args.folder)?.take(args.turn);
    const hold = holds.get(cmd);
    if (hold) await hold.promise;
    // Another was asked for in its place while it was held: Rust ended its programs.
    if (hold && args.turn && repositoryOf(args.folder)?.isLate(args)) throw fail('stale');
    const failure = failures.get(cmd);
    if (failure) { failures.delete(cmd); throw failure; }
    if (!commands[cmd]) throw fail('unknown-command', { message: cmd });
    const result = commands[cmd](args);
    return structuredClone((result instanceof Promise ? await result : result) ?? null);
  }

  /** The title bar's close button. Resolves with the window's reply. */
  async function requestClose() {
    const answer = await lifecycle('close-window');
    if (answer.ok) {
      releaseWindow();
      core.windows.delete(windowLabel);
      commands.report_layout({ seq: answer.seq, snapshot: answer.snapshot });
      state.closed = true;
    }
    return answer;
  }

  return {
    core,
    windowLabel,
    windows: true,
    invoke,
    async listen(event, handler) {
      if (!listeners.has(event)) listeners.set(event, new Set());
      listeners.get(event).add(handler);
      return () => listeners.get(event).delete(handler);
    },

    async openDialog() {
      const path = window.prompt('Open', '/memory/');
      return path ? [path] : [];
    },
    async saveDialog(defaultName) {
      const name = window.prompt('Save as', defaultName);
      if (!name) return null;
      return name.startsWith('/') ? name : '/memory/' + name;
    },
    async folderDialog() {
      const path = window.prompt('Open folder', '/memory');
      return path || null;
    },
    async ask3(message, detail, labels) {
      if (window.confirm(`${message}\n\n${detail}\n\nOK = ${labels.yes}`)) return 'yes';
      return window.confirm(labels.no + '?') ? 'no' : 'cancel';
    },
    async confirm(text) { return window.confirm(text); },
    async message(text) { window.alert(text); },
    assetURL(path) { return disk.get(path)?.data ?? null; },
    onDrop(handlers) {
      dropHandlers = handlers;
      window.addEventListener('dragover', (event) => { event.preventDefault(); handlers.over({ x: event.clientX, y: event.clientY }); });
      window.addEventListener('dragleave', (event) => { if (!event.relatedTarget) handlers.leave(); });
      window.addEventListener('drop', async (event) => {
        event.preventDefault();
        const paths = [];
        for (const file of event.dataTransfer?.files ?? []) {
          const path = '/memory/' + file.name;
          put(path, await file.text());
          paths.push(path);
        }
        if (paths.length) handlers.drop(paths, { x: event.clientX, y: event.clientY });
      });
    },

    // ------------------------------------------------ test and preview controls

    /** An AI on the other side: `ai.joins('a', 'Claude Code · w', '/w')`, and what it does. */
    ai: {
      joins(key, name, cwd, presence = 'waiting') { core.sessions.set(key, { key, name, cwd, presence, tool: 'Claude Code', at: Date.now(), since: Date.now() }); book.connected = true; noted(); },
      is(key, presence, at) { Object.assign(core.sessions.get(key), { presence, ...(at && { at }) }); noted(); },
      takes(key) { for (const { to, batch } of book.notes) if (to === key) core.untaken.delete(batch); core.sessions.get(key).presence = 'busy'; noted(); },
      gets(...ids) { for (const id of ids) go(noteOf(id), 'got'); noted(); },
      replies(id, text) { const note = noteOf(id); note.messages.push({ ai: true, text, at: Date.now() }); go(note, 'replied'); noted(); },
    },

    /** A Git repository in a folder (git.js), to put commits in. */
    git(root) {
      const made = new MemoryGit(root, disk, compareTexts);
      core.repositories.push(made);
      state.gitStatus ??= { entries: {}, dirtyFolders: [] };
      return made;
    },

    state,
    /** Calls to `cmd` wait until `resume(cmd)`. */
    hold(cmd) { holds.set(cmd, deferred()); },
    resume(cmd) { holds.get(cmd)?.resolve(); holds.delete(cmd); },
    /** The next call to `cmd` rejects with `{ code }`. */
    failNext(cmd, code, extra) { failures.set(cmd, fail(code, extra)); },
    /** A native drop of these paths (files or folders), as Tauri reports it; in the middle unless told. */
    drop(paths, point = { x: window.innerWidth * 0.6, y: window.innerHeight / 2 }) { dropHandlers.drop(paths, point); },
    dragOver(point) { dropHandlers.over(point); },
    file(path) { return disk.get(path) ?? null; },
    files() { return [...disk.keys()]; },
    writeFile(path, text, options) { put(path, text, options); },
    /** Another program changed the file. */
    externalWrite(path, text) {
      put(path, text);
      fileChanged(path);
    },
    /** Another program deleted the file. */
    externalDelete(path) {
      disk.delete(path);
      fileChanged(path);
    },
    /** What was seen last of a file, whatever it is now: the changes of `writeFile` are told from this. */
    sawFile(folder, path, text) { seenIn(folder).set(path, { hash: hash(text), text, why: null }); },
    /** Another program did something in the working folder; `git` is about its index or branches. */
    folderChanged({ files = true, git = false } = {}) { emit('folder-changed', { path: state.watchedFolder, files, git }); },
    owner(path) { return registry.get(normalize(path)) ?? null; },
    recovery(docId) { return records.get(docId) ?? null; },
    recoveryRecords() { return [...records.values()]; },
    session() { return own.layout; },
    emit,
    lifecycle,
    /** quit-abort and close-abort expect no reply. */
    abort(kind, extra = {}) {
      if (kind === 'close-abort') emit('close-abort', { id: ++lifecycleId, ...extra });
      else emit('lifecycle', { kind, id: ++lifecycleId, ...extra });
    },
    requestClose,
  };
}

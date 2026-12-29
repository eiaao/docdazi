import { describe, it, expect, vi } from 'vitest';
import { createMemoryPlatform } from '../../src/platform/memory.js';
import { Workbench } from '../../src/lib/workbench.svelte.js';
import { Folder, GitStatus, folderTitle, withoutIgnored, foldersApart } from '../../src/lib/folder.svelte.js';
import { merged } from '../../src/lib/merged.js';
import { withSaved, withoutSaved } from '../../src/lib/filters.js';
import { normalizePrefs } from '../../src/lib/prefs.svelte.js';
import { calls, openFile, settle, setup, until } from './helpers.js';

const names = (workbench) => workbench.tabs.map((tab) => tab.doc.path?.split('/').slice(-2).join('/') ?? tab.doc.origin);
const files = {
  '/p/alpha/one.md': 'one', '/p/alpha/two.md': 'two', '/p/alpha/three.md': 'three',
  '/p/beta/one.md': 'beta one', '/p/beta/two.md': 'beta two',
};

/** A window on alpha with these files open, in tabs of their own. */
async function inAlpha(...open) {
  const { platform, workbench } = await setup({ files });
  await workbench.openFolder('/p/alpha');
  const tabs = [];
  for (const name of open) tabs.push(await openFile(workbench, `/p/alpha/${name}.md`, { newTab: tabs.length > 0 }));
  return { platform, workbench, tabs };
}

async function secondWindow(platform, options = {}) {
  const other = createMemoryPlatform({ peer: platform, windowLabel: 'doc-second', ...options });
  const workbench = new Workbench(other);
  await workbench.init();
  return { platform: other, workbench };
}

/** What the search box finds, as paths inside the folder. */
async function found(workbench, query) {
  const { files, answer } = await workbench.folder.ask('find_files', { filter: workbench.folder.filter, query, regex: false });
  return answer.hits.map(([at]) => (files[at].folder ? `${files[at].folder}/${files[at].node.name}` : files[at].node.name));
}

describe('2.3 file search', () => {
  it('finds names first, then paths inside the folder, in the order of the tree', async () => {
    const { workbench } = await setup({ files: Object.fromEntries(['设计/草稿/README.md', '设计/使用说明.txt', 'README.md', '设计方案.md', 'Résumé.md'].map((path) => [`/s/${path}`, 'x'])) });
    await workbench.openFolder('/s');
    await until(() => workbench.folder.tree.length, 'the tree');
    const hits = (query) => found(workbench, query);
    expect(await hits('草稿/read')).toEqual(['设计/草稿/README.md']);
    expect(await hits('草稿\\read')).toEqual(['设计/草稿/README.md']);
    expect(await hits('  readME.MD ')).toEqual(['设计/草稿/README.md', 'README.md']);
    expect(await hits('设')).toEqual(['设计方案.md', '设计/草稿/README.md', '设计/使用说明.txt']);
    expect(await hits('resume')).toEqual(['Résumé.md']);
  });
});

describe('2.6 Git status', () => {
  const git = new GitStatus({ entries: { 'a/b/f.md': 'modified', 'newdir/': 'untracked', 'dist/': 'ignored' }, dirtyFolders: ['a', 'a/b', 'newdir'] });

  it('an untracked or ignored folder covers everything inside', () => {
    expect(git.stateOf('a/b/f.md')).toBe('modified');
    expect(git.stateOf('a/b/clean.md')).toBeNull();
    expect(git.stateOf('newdir')).toBe('untracked');
    expect(git.stateOf('newdir/deep/n.md')).toBe('untracked');
    expect(git.stateOf('dist/app/o.md')).toBe('ignored');
    expect(new GitStatus({ entries: { '': 'untracked' }, dirtyFolders: [] }).stateOf('a/b.md')).toBe('untracked');
  });

  it('folders with changes inside are marked, ignored ones are not', () => {
    expect(['a', 'a/b', 'newdir', 'newdir/deep', 'dist', 'dist/app', 'other'].filter((path) => git.containsChanges(path))).toEqual(['a', 'a/b', 'newdir', 'newdir/deep']);
  });

  it('is read after the scan and after each save', async () => {
    const { platform, workbench, tabs: [one] } = await inAlpha('one');
    await until(() => calls(platform, 'git_status').length === 1, 'the first status');
    one.doc.edited('typed');
    await one.doc.save();
    await until(() => calls(platform, 'git_status').length === 2, 'the status after the save');
    expect(workbench.folder.git).toBeNull();
  });

  it('calls during a run share one more run, begun after them', async () => {
    let ends = [];
    const job = vi.fn(() => new Promise((resolve) => { ends.push(resolve); }));
    const run = merged(job);
    const first = run();
    const [second, third] = [run(), run()];
    expect(job).toHaveBeenCalledTimes(1);
    ends[0]('old');
    expect(await first).toBe('old');
    await settle();
    expect(job).toHaveBeenCalledTimes(2);
    ends[1]('new');
    expect(await Promise.all([second, third])).toEqual(['new', 'new']);
  });
});

describe('hiding what Git ignores', () => {
  // What Git says of the folder `inAlpha` opens, with a rule for a folder, one with `!`, one in a folder of its own, and a tracked file that matches.
  const status = { entries: { 'out/': 'ignored', 'debug.log': 'ignored', 'keep.log': 'untracked', 'new/': 'untracked', 'new/run.log': 'ignored', 'docs/private.md': 'ignored', 'tracked.log': 'modified' }, dirtyFolders: ['new'] };
  const project = Object.fromEntries(['one.md', 'out/page.md', 'out/deep/more.md', 'debug.log', 'keep.log', 'new/draft.md', 'new/run.log', 'docs/private.md', 'docs/guide.md', 'private.md', 'tracked.log'].map((name) => [`/p/${name}`, name]));
  const shown = ['docs/guide.md', 'new/draft.md', 'keep.log', 'one.md', 'private.md', 'tracked.log'];
  const listed = (workbench) => workbench.folder.files.map((path) => path.slice('/p/'.length));

  async function open(gitStatus, hideIgnored = true) {
    const { platform, workbench } = await setup({ files: project });
    platform.state.gitStatus = gitStatus;
    await workbench.prefs.update({ hideIgnored });
    await workbench.openFolder('/p');
    await until(() => workbench.folder.tree.length && !workbench.folder.scanning, 'the tree');
    return { platform, workbench };
  }

  it('is off at first, and leaves ignored items out of the tree and both searches', async () => {
    const { platform, workbench } = await open(status, false);
    expect(workbench.prefs.values.hideIgnored).toBe(false);
    expect(listed(workbench)).toHaveLength(11);
    await until(() => workbench.folder.git, 'the status');
    await workbench.prefs.update({ hideIgnored: true });
    expect(listed(workbench)).toEqual(shown);
    expect(workbench.folder.texts).toHaveLength(shown.length);
    expect(await found(workbench, 'more')).toEqual([]);
    expect(calls(platform, 'scan_folder')).toHaveLength(1);
    await workbench.prefs.update({ hideIgnored: false });
    expect(listed(workbench)).toHaveLength(11);
  });

  it('a new scan is shown once Git has answered, also when Git fails', async () => {
    const { platform, workbench } = await open(status);
    expect(listed(workbench)).toEqual(shown);
    platform.writeFile('/p/later.log', 'x');
    platform.state.gitStatus = { ...status, entries: { ...status.entries, 'later.log': 'ignored' } };
    platform.hold('git_status');
    const refreshing = workbench.refreshWorkspace();
    await settle();
    expect(listed(workbench)).toEqual(shown);
    expect(workbench.folder.scanning).toBe(true);
    platform.resume('git_status');
    await refreshing;
    expect(listed(workbench)).toEqual(shown);
    platform.writeFile('/p/another.md', 'x');
    platform.failNext('git_status', 'io');
    await workbench.refreshWorkspace();
    expect(listed(workbench)).toContain('another.md');
    expect(workbench.message.text).toContain('io');
  });

  it('changed rules count after a save, and open tabs stay', async () => {
    const { platform, workbench } = await open(status);
    const tab = await openFile(workbench, '/p/one.md');
    platform.state.gitStatus = { entries: { 'one.md': 'ignored' }, dirtyFolders: [] };
    tab.doc.edited('typed');
    await tab.doc.save();
    await until(() => !listed(workbench).includes('one.md'), 'the new rules');
    expect(listed(workbench)).toHaveLength(10);
    expect(workbench.doc.path).toBe('/p/one.md');
  });

  it('shows everything when the working folder itself is ignored', async () => {
    const { workbench } = await open({ entries: { '': 'ignored' }, dirtyFolders: [] });
    expect(listed(workbench)).toHaveLength(11);
    expect(workbench.folder.git.canHideIgnored).toBe(false);
  });

  it('shows everything outside a repository', async () => {
    const { workbench } = await open(null);
    expect(listed(workbench)).toHaveLength(11);
  });

  it('folders left empty go with supported files only', () => {
    const tree = [{ name: 'a', path: 'C:\\p\\a', children: [{ name: 'x.log', path: 'C:\\p\\a\\x.log', open: 'reader' }] }];
    const git = new GitStatus({ entries: { 'a/x.log': 'ignored' }, dirtyFolders: [] });
    expect(withoutIgnored(tree, git, false)).toEqual([]);
    expect(withoutIgnored(tree, git, true)).toEqual([{ ...tree[0], children: [] }]);
  });
});

describe('2.7 recent folders', () => {
  it('switching away closes the tabs and coming back restores them, with the selection', async () => {
    const { platform, workbench } = await inAlpha('one', 'two', 'three');
    workbench.select(workbench.tabs[1]);
    await workbench.openFolder('/p/beta');
    expect(workbench.workspace).toBe('/p/beta');
    expect(names(workbench)).toEqual(['blank']);
    expect(platform.owner('/p/alpha/one.md')).toBeNull();
    await openFile(workbench, '/p/beta/one.md');
    await workbench.openFolder('/p/alpha');
    expect(names(workbench)).toEqual(['alpha/one.md', 'alpha/two.md', 'alpha/three.md']);
    expect(workbench.doc.path).toBe('/p/alpha/two.md');
    expect(workbench.recent.folders).toEqual(['/p/alpha', '/p/beta']);
    // Coming back is not a new use of the files.
    expect(workbench.recent.files[0]).toBe('/p/beta/one.md');
    expect(platform.owner('/p/alpha/two.md').tabId).toBe(workbench.tab.tabId);
    expect(workbench.switching).toBe(false);
  });

  it('a window without a folder keeps its documents; one with only empty pages gets the folder’s tabs', async () => {
    const { workbench } = await setup({ files });
    await openFile(workbench, '/p/beta/two.md');
    await workbench.openFolder('/p/beta');
    expect(names(workbench)).toEqual(['beta/two.md']);
    await workbench.closeFolder();
    expect(workbench.workspace).toBeNull();
    expect(names(workbench)).toEqual(['blank']);
    await workbench.openFolder('/p/beta');
    expect(names(workbench)).toEqual(['beta/two.md']);
  });

  it('a folder taken off the list opens clean', async () => {
    const { platform, workbench } = await inAlpha('one');
    await workbench.openFolder('/p/beta');
    await platform.invoke('remove_recent_folder', { path: '/p/alpha' });
    await workbench.openFolder('/p/alpha');
    expect(names(workbench)).toEqual(['blank']);
  });

  it('files open in another window stay there, and files that are gone are left out', async () => {
    const { platform, workbench } = await inAlpha('one', 'two', 'three');
    await workbench.openFolder('/p/beta');
    const second = await secondWindow(platform);
    await openFile(second.workbench, '/p/alpha/one.md');
    platform.externalDelete('/p/alpha/three.md');
    await workbench.openFolder('/p/alpha');
    expect(names(workbench)).toEqual(['alpha/two.md']);
    expect(platform.owner('/p/alpha/one.md').windowLabel).toBe('doc-second');
    expect(platform.state.focused).toBeUndefined();
  });

  it('a folder shown in another window comes to the front there; a new window brings its tabs back', async () => {
    const { platform, workbench } = await inAlpha('one', 'two');
    await workbench.openFolder('/p/beta');
    let opening;
    platform.core.openWindow = (options) => { opening = secondWindow(platform, options); };
    await workbench.openFolder('/p/alpha', { newWindow: true });
    const second = await opening;
    expect(second.workbench.workspace).toBe('/p/alpha');
    expect(names(second.workbench)).toEqual(['alpha/one.md', 'alpha/two.md']);
    await workbench.openFolder('/p/alpha');
    expect(platform.state.focused).toBe('doc-second');
    expect(workbench.workspace).toBe('/p/beta');
  });

  it('closing the window remembers the tabs; a new window only shares the folder', async () => {
    const { platform, workbench } = await inAlpha('one');
    let opening;
    platform.core.openWindow = (options) => { opening = secondWindow(platform, options); };
    await workbench.newWindow();
    const second = await opening;
    expect(second.workbench.workspace).toBe('/p/alpha');
    expect(names(second.workbench)).toEqual(['blank']);
    await platform.requestClose();
    expect(platform.core.folderTabs.get('/p/alpha').panes[0].tabs.map((tab) => tab.path)).toEqual(['/p/alpha/one.md']);
  });

  it('a folder that is gone is reported and leaves the list', async () => {
    const { platform, workbench } = await setup({ files, recentFolders: ['/p/gone', '/p/beta'] });
    platform.message = vi.fn(async () => {});
    await workbench.openFolder('/p/gone');
    expect(platform.message).toHaveBeenCalledTimes(1);
    expect(workbench.recent.folders).toEqual(['/p/beta']);
    expect(workbench.workspace).toBeNull();
  });

  it('closing the window during a switch waits for it', async () => {
    const { platform, workbench } = await inAlpha('one');
    platform.hold('add_recent_folder');
    const switching = workbench.openFolder('/p/beta');
    await until(() => calls(platform, 'add_recent_folder').length === 2, 'the switch');
    const closing = platform.requestClose();
    await settle();
    platform.resume('add_recent_folder');
    await switching;
    expect((await closing).snapshot).toMatchObject({ workspace: '/p/beta', panes: [{ tabs: [{ origin: 'blank' }] }] });
  });

  it('two folders of the same name show where they are', () => {
    const list = ['/a/docs', '/b/docs', '/b/notes'];
    expect(list.map((path) => folderTitle(path, list))).toEqual(['docs — /a', 'docs — /b', 'notes']);
    expect(folderTitle('C:\\work\\docs', ['C:\\work\\docs', 'D:\\docs'])).toBe('docs — C:\\work');
  });
});

describe('2.8 the same questions before a switch as before a quit', () => {
  it('files save and the selection is what is remembered', async () => {
    const { platform, workbench, tabs: [one] } = await inAlpha('one', 'two');
    one.doc.edited('edited');
    await workbench.openFolder('/p/beta');
    expect(platform.file('/p/alpha/one.md').text).toBe('edited');
    await workbench.openFolder('/p/alpha');
    expect(workbench.doc.path).toBe('/p/alpha/two.md');
  });

  it('cancelling leaves everything as it was, with the draft asked about in front', async () => {
    const { platform, workbench } = await inAlpha('one', 'two');
    const drafts = [];
    for (const text of ['first', 'second']) {
      workbench.newTab();
      drafts.push(workbench.newNote());
      drafts.at(-1).doc.edited(text);
    }
    workbench.select(workbench.tabs[0]);
    const answers = ['no', 'cancel'];
    platform.ask3 = vi.fn(async () => answers.shift());
    await workbench.openFolder('/p/beta');
    expect(workbench.workspace).toBe('/p/alpha');
    expect(workbench.tabs).toHaveLength(4);
    expect(workbench.tab).toBe(drafts[1]);
    // Answered "Don't save", but it is not gone: it stays unsaved.
    expect(drafts.map(({ doc }) => [doc.dirty, doc.frozen])).toEqual([[true, false], [true, false]]);
    expect(platform.recovery(drafts[0].doc.docId).text).toBe('first');
    expect(workbench.recent.folders).toEqual(['/p/alpha']);
  });

  it('the first save of a note is offered in the working folder, and a file stays where it is', async () => {
    const { platform, workbench } = await inAlpha('one');
    platform.saveDialog = vi.fn(async () => null);
    await workbench.saveAs();
    workbench.newNote().doc.edited('# Plan');
    await workbench.saveAs();
    expect(platform.saveDialog.mock.calls.map(([name]) => name)).toEqual(['one.md', '/p/alpha/Plan.md']);
  });

  it('"Don’t save" on every draft goes through and leaves no recovery record', async () => {
    const { platform, workbench } = await inAlpha();
    const draft = workbench.newNote();
    draft.doc.edited('draft');
    await draft.doc.idle();
    platform.ask3 = vi.fn(async () => 'no');
    await workbench.openFolder('/p/beta');
    expect(names(workbench)).toEqual(['blank']);
    expect(platform.recoveryRecords()).toEqual([]);
  });

  it('a file that cannot be saved stops the switch and stays in front', async () => {
    const { platform, workbench, tabs: [one] } = await inAlpha('one', 'two');
    one.doc.edited('edited');
    platform.failNext('write_document', 'permission-denied');
    await workbench.openFolder('/p/beta');
    expect(workbench.workspace).toBe('/p/alpha');
    expect(names(workbench)).toEqual(['alpha/one.md', 'alpha/two.md']);
    expect(workbench.tab).toBe(one);
    expect(one.doc.dirty).toBe(true);
    expect(one.doc.frozen).toBe(false);
    expect(workbench.message.text).toBe('No tienes permiso para escribir ahí, así que no se guardó.');
  });

  it('a tab from another window is not taken during the switch', async () => {
    const { platform, workbench } = await inAlpha('one');
    const second = await secondWindow(platform);
    const beta = await openFile(second.workbench, '/p/beta/one.md');
    second.workbench.newTab();
    platform.hold('add_recent_folder');
    const switching = workbench.openFolder('/p/beta');
    await until(() => calls(platform, 'add_recent_folder').length === 2, 'the switch');
    await expect(second.workbench.moveToWindow(beta, { toLabel: 'doc-memory' })).rejects.toMatchObject({ code: 'io' });
    platform.resume('add_recent_folder');
    await switching;
    expect(second.workbench.tabs).toContain(beta);
  });
});

describe('the working folder follows other programs', () => {
  const files = { '/p/alpha/one.md': '1' };
  const open = async () => {
    const { platform, workbench } = await setup({ files });
    await workbench.openFolder('/p/alpha');
    await until(() => workbench.folder.files.length && calls(platform, 'git_status').length, 'the tree');
    await settle();
    return { platform, workbench };
  };
  const letters = (workbench) => Object.fromEntries(workbench.folder.git?.entries ?? []);

  it('new files, and what Git says of them, show without anything being asked for', async () => {
    const { platform, workbench } = await open();
    platform.writeFile('/p/alpha/two.md', '2');
    platform.state.gitStatus = { entries: { 'two.md': 'untracked' }, dirtyFolders: [] };
    platform.folderChanged();
    await until(() => workbench.folder.files.length === 2 && workbench.folder.git, 'the new file');
    expect(letters(workbench)).toEqual({ 'two.md': 'untracked' });
    // Staged elsewhere: only Git is asked.
    await new Promise((resolve) => setTimeout(resolve, 30));
    const scans = calls(platform, 'scan_folder').length;
    platform.state.gitStatus = { entries: { 'two.md': 'added' }, dirtyFolders: [] };
    platform.folderChanged({ files: false, git: true });
    await until(() => letters(workbench)['two.md'] === 'added', 'the letter');
    expect(calls(platform, 'scan_folder')).toHaveLength(scans);
  });

  it('while Git is slow, any number of changes make one more look and nothing waits', async () => {
    const { platform, workbench } = await open();
    const before = calls(platform, 'git_status').length;
    platform.hold('git_status');
    platform.folderChanged();
    await until(() => calls(platform, 'git_status').length === before + 1, 'the first look');
    for (let i = 0; i < 50; i++) { platform.writeFile(`/p/alpha/n${i}.md`, 'x'); platform.folderChanged(); await settle(2); }
    expect(calls(platform, 'git_status')).toHaveLength(before + 1);
    platform.resume('git_status');
    await vi.waitFor(() => expect(workbench.folder.files).toHaveLength(51));
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(calls(platform, 'git_status')).toHaveLength(before + 2);
  });

  it('the same files leave the tree as it is', async () => {
    const { platform, workbench } = await open();
    const { tree } = workbench.folder;
    const scans = calls(platform, 'scan_folder').length;
    platform.folderChanged();
    await until(() => calls(platform, 'scan_folder').length > scans && !workbench.folder.scanning, 'the look');
    expect(workbench.folder.tree).toBe(tree);
  });

  it('only the folder of the window is watched, and none once it is closed', async () => {
    const { platform, workbench } = await open();
    expect(platform.state.watchedFolder).toBe('/p/alpha');
    const [{ args }] = calls(platform, 'watch_folder');
    expect(args.generated).toContain('node_modules');
    await workbench.closeFolder();
    await settle();
    expect(platform.state.watchedFolder).toBeNull();
    const scans = calls(platform, 'scan_folder').length;
    platform.emit('folder-changed', { path: '/p/alpha', files: true, git: true });
    await settle();
    expect(calls(platform, 'scan_folder')).toHaveLength(scans);
  });
});

describe('the filter of the tree', () => {
  const project = Object.fromEntries(['docs/plan.md', 'docs/old/plan.md', 'docs/table.csv', 'src/app.js', 'src/app.test.js', 'readme.md'].map((name) => [`/f/${name}`, `see [[plan]] ${name}`]));
  const listed = (workbench) => workbench.folder.files.map((path) => path.slice('/f/'.length));
  const settled = (workbench) => until(() => workbench.folder.whole.length && !workbench.folder.filtering && !workbench.folder.scanning, 'the filtered tree');
  const own = (patch) => ({ types: [], extensions: [], rule: '', regex: false, hidden: [], ...patch });

  async function open(prefs = {}) {
    const { platform, workbench } = await setup({ files: { ...project, '/g/other.md': 'x', '/g/other.js': 'x' }, prefs });
    await workbench.openFolder('/f');
    await settled(workbench);
    return { platform, workbench };
  }

  async function change(workbench, patch) {
    await workbench.folder.change(patch);
    await settled(workbench);
  }

  it('types and extensions add up, the rule and hidden folders narrow them, and the disk is not read again', async () => {
    const { platform, workbench } = await open();
    const { folder } = workbench;
    expect([folder.filtered, folder.count, folder.all.length]).toEqual([false, 6, 6]);
    await change(workbench, { types: ['documents'] });
    expect(listed(workbench)).toEqual(['docs/old/plan.md', 'docs/plan.md', 'readme.md']);
    await change(workbench, { extensions: ['js'] });
    expect(listed(workbench)).toEqual(['docs/old/plan.md', 'docs/plan.md', 'src/app.js', 'src/app.test.js', 'readme.md']);
    await change(workbench, { rule: '!*.test.*' });
    await folder.hide('/f/docs/old');
    await settled(workbench);
    expect(listed(workbench)).toEqual(['docs/plan.md', 'src/app.js', 'readme.md']);
    expect(folder.tree.map(({ name }) => name)).toEqual(['docs', 'src', 'readme.md']);
    expect([folder.count, folder.all.length]).toEqual([3, 6]);
    await change(workbench, { types: ['pdf'], extensions: [] });
    expect([folder.tree, folder.count]).toEqual([[], 0]);
    await folder.use(null);
    expect(listed(workbench)).toHaveLength(6);
    expect(calls(platform, 'scan_folder')).toHaveLength(1);
    expect(calls(platform, 'list_files')).toHaveLength(1);
  });

  it('quick open and the search in the folder follow it; links between notes do not', async () => {
    const { workbench } = await open({ folderFilters: { '/f': own({ types: ['code'] }) } });
    expect(listed(workbench)).toEqual(['src/app.js', 'src/app.test.js']);
    expect(workbench.folder.texts).toHaveLength(2);
    expect(workbench.folder.linked).toHaveLength(6);
    const readme = await openFile(workbench, '/f/readme.md');
    expect(workbench.doc.path).toBe('/f/readme.md');
    await workbench.openWikiLink('plan', readme);
    expect(workbench.doc.path).toMatch(/plan\.md$/);
  });

  it('is there from the start when the folder opens: nothing else is shown first', async () => {
    const { platform, workbench } = await setup({ files: project, prefs: { folderFilters: { '/f': own({ rule: 'readme' }) } } });
    platform.hold('filter_files');
    await workbench.openFolder('/f');
    await until(() => calls(platform, 'filter_files').length, 'the question');
    expect([workbench.folder.tree, workbench.folder.filtering]).toEqual([[], true]);
    platform.resume('filter_files');
    await settled(workbench);
    expect(listed(workbench)).toEqual(['readme.md']);
  });

  it('stays on when files change on disk, and an answer about the files before is not used', async () => {
    const { platform, workbench } = await open({ folderFilters: { '/f': own({ rule: '*.md' }) } });
    platform.hold('filter_files');
    platform.writeFile('/f/a-new.md', 'x');
    platform.writeFile('/f/a-new.js', 'x');
    const first = workbench.refreshWorkspace();
    await first;
    await until(() => calls(platform, 'filter_files').length === 2, 'the question');
    // What was shown stays meanwhile.
    expect(listed(workbench)).toEqual(['docs/old/plan.md', 'docs/plan.md', 'readme.md']);
    platform.writeFile('/f/0.md', 'x');
    await workbench.refreshWorkspace();
    platform.resume('filter_files');
    await settled(workbench);
    expect(listed(workbench)).toEqual(['docs/old/plan.md', 'docs/plan.md', '0.md', 'a-new.md', 'readme.md']);
    expect(workbench.message).toBeNull();
  });

  it('an answer that comes after another list was sent is asked for again', async () => {
    const { platform, workbench } = await open({ folderFilters: { '/f': own({ rule: '*.md' }) } });
    platform.hold('filter_files');
    await workbench.folder.change({ rule: '*.md, *.csv' });
    await until(() => calls(platform, 'filter_files').length === 2, 'the question');
    for (const name of ['x', 'y', 'z']) platform.writeFile(`/f/zz-${name}.md`, 'x');
    await workbench.refreshWorkspace();
    // The menu asks about the new files before the tree does.
    await workbench.folder.ask('count_files', { filters: [] });
    platform.resume('filter_files');
    await settled(workbench);
    await settle();
    expect(listed(workbench)).toEqual(['docs/old/plan.md', 'docs/plan.md', 'docs/table.csv', 'readme.md', 'zz-x.md', 'zz-y.md', 'zz-z.md']);
    expect(workbench.message).toBeNull();
  });

  it('a failure is told, and the next question starts anew', async () => {
    const { platform, workbench } = await open();
    platform.failNext('list_files', 'io');
    await workbench.folder.change({ types: ['code'] });
    await until(() => workbench.message, 'the message');
    await change(workbench, { types: ['tables'] });
    expect(listed(workbench)).toEqual(['docs/table.csv']);
  });

  it('each folder remembers its own, also a saved one, whose changes it follows', async () => {
    const docs = { name: 'Docs', ...own({ types: ['documents'] }) };
    const { platform, workbench } = await open({ savedFilters: [docs] });
    await workbench.folder.use({ saved: 'Docs' });
    await settled(workbench);
    expect([workbench.folder.saved, workbench.folder.count]).toEqual(['Docs', 3]);
    await workbench.openFolder('/g');
    await settled(workbench);
    expect([workbench.folder.filtered, workbench.folder.count]).toEqual([false, 2]);
    await change(workbench, { rule: '*.js' });
    await workbench.openFolder('/f');
    await settled(workbench);
    expect([workbench.folder.saved, workbench.folder.count]).toEqual(['Docs', 3]);

    const { values } = workbench.prefs;
    await workbench.prefs.update(withSaved(values, { ...docs, name: 'Code', types: ['code'] }, 'Docs'));
    await settled(workbench);
    expect([workbench.folder.saved, listed(workbench)]).toEqual(['Code', ['src/app.js', 'src/app.test.js']]);
    await workbench.prefs.update(withoutSaved(workbench.prefs.values, 'Code'));
    await settled(workbench);
    expect([workbench.folder.saved, workbench.folder.count, workbench.prefs.values.savedFilters]).toEqual([null, 2, []]);

    // After a restart.
    const again = await setup({ files: { ...project, '/g/other.md': 'x', '/g/other.js': 'x' }, prefs: (await platform.invoke('get_prefs')).values });
    await again.workbench.openFolder('/g');
    await settled(again.workbench);
    expect(again.workbench.folder.files).toEqual(['/g/other.js']);
  });

  it('is written with "/" where paths have backslashes', async () => {
    const { platform, workbench } = await setup();
    const file = (path) => ({ name: path.split('\\').pop(), path, open: 'reader' });
    const scanned = [{ name: 'docs', path: 'C:\\p\\docs', children: [{ name: 'old', path: 'C:\\p\\docs\\old', children: [file('C:\\p\\docs\\old\\a.md')] }, file('C:\\p\\docs\\b.md')] }, file('C:\\p\\c.js')];
    const folder = new Folder('C:\\p', { prefs: workbench.prefs, windowLabel: 'w', changes: { refresh: async () => {} }, act: (promise) => workbench.act(promise),
      invoke: async (cmd, args) => (cmd === 'scan_folder' ? scanned : platform.invoke(cmd, args)) });
    await folder.refresh();
    await folder.change({ rule: 'docs/**' });
    await until(() => !folder.filtering);
    expect(folder.files).toEqual(['C:\\p\\docs\\old\\a.md', 'C:\\p\\docs\\b.md']);
    await folder.hide('C:\\p\\docs\\old');
    await until(() => !folder.filtering);
    expect([folder.filter.hidden, folder.files]).toEqual([['docs/old'], ['C:\\p\\docs\\b.md']]);
    folder.close();
  });

  it('one that cannot be read shows nothing and says so', async () => {
    const { workbench } = await open({ folderFilters: { '/f': own({ rule: '(', regex: true }) } });
    expect([workbench.folder.wrong, workbench.folder.tree]).toEqual([true, []]);
  });

  it('only filters as they are written count from the preferences', () => {
    const good = { name: 'a', ...own({ types: ['pdf'] }) };
    expect(normalizePrefs({ savedFilters: [good], folderFilters: { '/f': { saved: 'a' }, '/g': own({}) } })).toMatchObject({ savedFilters: [good], folderFilters: { '/f': { saved: 'a' } } });
    for (const bad of [[{ ...good, types: ['films'] }], [{ ...good, rule: null }], [own({})], {}, [null]]) expect(normalizePrefs({ savedFilters: bad }).savedFilters).toEqual([]);
    for (const bad of [{ '/f': null }, { '/f': { saved: 3 } }, { '/f': own({ hidden: [1] }) }, null, 'x']) expect(normalizePrefs({ folderFilters: bad }).folderFilters).toEqual({});
  });
});

describe('files of the same name in one list', () => {
  const apart = (...paths) => Object.fromEntries(foldersApart(paths));
  it('have as much of their folders as tells them apart, and the others nothing', () => {
    expect(apart('README.md', 'docs/README.md', 'src/lib/README.md', 'src/a.js')).toEqual({ 'docs/README.md': 'docs', 'src/lib/README.md': 'lib' });
    expect(apart('a/x/i.md', 'b/x/i.md', 'c/y/i.md')).toEqual({ 'a/x/i.md': 'a/x', 'b/x/i.md': 'b/x', 'c/y/i.md': 'y' });
    expect(apart('x/i.md', 'a/x/i.md', 'b/a/x/i.md')).toEqual({ 'x/i.md': 'x', 'a/x/i.md': 'a/x', 'b/a/x/i.md': 'b/a/x' });
    expect(apart('a/i.md', 'b/I.txt')).toEqual({});
  });
});

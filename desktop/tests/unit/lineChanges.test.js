import { describe, it, expect } from 'vitest';
import { groupsOf, oldLines } from '../../src/lib/lineChanges.svelte.js';
import { renderMarkdown } from '../../src/render.js';
import { wordCount } from '../../src/lib/words.js';
import { resolveLanguage } from '../../src/i18n.svelte.js';
import { calls, openFile, setup, until } from './helpers.js';

/** Lines `start..end` stand where `oldStart..oldEnd` were. */
const change = (kind, start, end = start) => ({ start, end, oldStart: start, oldEnd: kind === 'added' ? start : Math.max(end, start + 1) });
const modified = (first, last, places = [0]) => ({ kind: 'modified', first, last, places });

describe('2.9 marks beside the page', () => {
  const blocks = [{ start: 0, end: 1 }, { start: 2, end: 4 }, { start: 5, end: 8 }];

  it('a changed line marks its whole block; added only when all of it is new', () => {
    expect(groupsOf([change('modified', 3, 4)], blocks)).toEqual([modified(1, 2)]);
    expect(groupsOf([change('added', 4, 8)], blocks)).toEqual([{ ...modified(2, 3), kind: 'added' }]);
    expect(groupsOf([change('added', 6, 7)], blocks)).toEqual([modified(2, 3)]);
    expect(groupsOf([change('modified', 0, 6)], blocks)).toEqual([modified(0, 3)]);
  });

  it('a deletion inside a block changes it; between blocks it goes before the next, or at the end', () => {
    const gone = (before) => ({ kind: 'deleted', before, places: [0] });
    expect(groupsOf([change('deleted', 3)], blocks)).toEqual([modified(1, 2)]);
    expect(groupsOf([change('deleted', 2)], blocks)).toEqual([gone(1)]);
    expect(groupsOf([change('deleted', 4)], blocks)).toEqual([gone(2)]);
    expect(groupsOf([change('deleted', 8)], blocks)).toEqual([gone(3)]);
  });

  it('changes in one block are one group; what no block has is told as such', () => {
    expect(groupsOf([change('modified', 5, 6), change('modified', 7, 8)], blocks)).toEqual([modified(2, 3, [0, 1])]);
    expect(groupsOf([change('modified', 4, 5)], blocks)).toEqual([{ kind: 'hidden', before: 2, places: [0] }]);
  });

  it('the earlier lines of a block are found from the changes in it', () => {
    const changes = [{ start: 1, end: 2, oldStart: 1, oldEnd: 4 }, { start: 6, end: 7, oldStart: 8, oldEnd: 9 }];
    expect(oldLines(changes, [1], 5, 8)).toEqual({ start: 7, end: 10 });
    expect(oldLines(changes, [0, 1], 0, 8)).toEqual({ start: 0, end: 10 });
  });

  it('blocks on the page know the lines they come from', () => {
    const { fragment } = renderMarkdown('---\na: 1\n---\n# T\n\n- one\n- two\n\n\n```js\nx\n```\n\n    indented\n\n| a |\n|---|\n| b |\n');
    const at = [...fragment.querySelectorAll('[data-end]')].map((node) => [node.tagName, Number(node.dataset.line), Number(node.dataset.end)]);
    expect(at).toEqual([['DIV', 0, 3], ['H1', 3, 4], ['UL', 5, 7], ['LI', 5, 6], ['LI', 6, 7], ['DIV', 9, 12], ['DIV', 13, 14], ['TABLE', 15, 18]]);
  });
});

describe('2.9 comparing with what was seen last', () => {
  /** A folder that was looked at, and then changed by another program. */
  async function changed(files = { '/p/a.md': 'one\ntwo\nthree\n', '/p/b.md': 'b\n' }) {
    const { platform, workbench } = await setup({ files });
    await workbench.openFolder('/p');
    await until(() => calls(platform, 'unseen_files').length, 'the first look');
    await workbench.changes.refresh();
    const write = async (path, text) => { platform.externalWrite(path, text); platform.folderChanged(); await workbench.changes.refresh(); };
    return { platform, workbench, write };
  }

  it('keeps the last marks while typing and takes only those of the text it has', async () => {
    const { workbench, write } = await changed();
    await write('/p/a.md', 'one\nTWO\nthree\n');
    const { doc, lines } = await openFile(workbench, '/p/a.md');
    await lines.refresh();
    const first = lines.result;
    expect(first).toMatchObject({ version: doc.version, state: 'changed', changes: [{ kind: 'modified', start: 1, end: 2, oldStart: 1, oldEnd: 2 }] });
    const late = lines.refresh();
    doc.edited('zero\none\nTWO\nthree\n');
    await late;
    expect(lines.result).toBe(first);
    await lines.catchUp();
    expect(lines.result).toMatchObject({ version: doc.version, changes: [{ kind: 'added', start: 0, end: 1 }, { kind: 'modified', start: 2, end: 3 }] });
  });

  it('nothing is listed the first time, nor what is written here; what others write is', async () => {
    const { workbench, write } = await changed();
    expect(workbench.changes.files).toEqual([]);
    const tab = await openFile(workbench, '/p/a.md');
    tab.doc.edited('mine\n');
    await workbench.save(tab);
    await workbench.changes.refresh();
    expect(workbench.changes.files).toEqual([]);
    await write('/p/b.md', 'theirs\n');
    await write('/p/new.md', 'n\n');
    expect(workbench.changes.files.map(({ path, state, count }) => [path, state, count])).toEqual([['/p/b.md', 'changed', 1], ['/p/new.md', 'new', null]]);
  });

  it('"seen" is about the text on screen: what came meanwhile is still to be seen', async () => {
    const { platform, workbench, write } = await changed();
    await write('/p/a.md', 'one\nTWO\nthree\n');
    const tab = await openFile(workbench, '/p/a.md');
    await tab.lines.refresh();
    platform.hold('mark_seen');
    const seen = workbench.changes.see(tab);
    // At this very moment another program writes again.
    platform.writeFile('/p/a.md', 'one\nTWO\nTHREE\n');
    platform.resume('mark_seen');
    await seen;
    await workbench.changes.refresh();
    expect(workbench.changes.files).toMatchObject([{ path: '/p/a.md', count: 1 }]);
    platform.externalWrite('/p/a.md', 'one\nTWO\nTHREE\n');
    await until(() => tab.doc.text.includes('THREE'), 'the new text');
    await tab.lines.refresh();
    expect(tab.lines.result.changes).toMatchObject([{ start: 2, end: 3 }]);
  });

  it('"seen" does not take in what is on the disk already and was not read yet', async () => {
    const { platform, workbench, write } = await changed();
    await write('/p/a.md', 'one\nTWO\nthree\n');
    const tab = await openFile(workbench, '/p/a.md');
    await tab.lines.refresh();
    platform.writeFile('/p/a.md', 'one\nTWO\nTHREE\n');
    await workbench.changes.see(tab);
    await workbench.changes.refresh();
    expect(workbench.changes.files).toMatchObject([{ path: '/p/a.md', count: 1 }]);
  });

  it('"seen" right after typing, before the marks followed, is not lost', async () => {
    const { workbench, write } = await changed();
    await write('/p/a.md', 'one\nTWO\nthree\n');
    const tab = await openFile(workbench, '/p/a.md');
    await tab.lines.refresh();
    tab.doc.edited('one\nTWO\nthree\nmine\n');
    await workbench.changes.see(tab);
    await workbench.changes.refresh();
    expect(workbench.changes.files).toEqual([]);
  });

  it('"seen" can be undone, also for all files at once', async () => {
    const { workbench, write } = await changed();
    await write('/p/a.md', 'one\nTWO\nthree\n');
    await write('/p/b.md', 'B\n');
    const { changes } = workbench;
    await changes.seeAll();
    expect([changes.files.length, changes.finished]).toEqual([0, true]);
    await workbench.message.action.run();
    expect([changes.files.length, changes.finished]).toEqual([2, false]);
    await changes.open(changes.files[0]);
    await changes.see();
    expect(changes.files.map(({ path }) => path)).toEqual(['/p/b.md']);
    expect(workbench.doc.path).toBe('/p/b.md');
    await workbench.message.action.run();
    expect(changes.files).toHaveLength(2);
    expect(workbench.doc.path).toBe('/p/a.md');
  });

  it('a file with keys is only said to have changed', async () => {
    const { workbench, write } = await changed({ '/p/secret.txt': 'k=1\n', '/p/a.md': 'a\n' });
    await write('/p/secret.txt', 'k=2\n');
    expect(workbench.changes.files).toMatchObject([{ state: 'changed', count: null, why: 'secret' }]);
    const { lines } = await openFile(workbench, '/p/secret.txt');
    await lines.refresh();
    expect(lines.result).toMatchObject({ why: 'secret', old: null, changes: [] });
  });

  it('turned off, nothing is asked for or shown', async () => {
    const { platform, workbench, write } = await changed();
    await write('/p/a.md', 'other\n');
    await workbench.prefs.update({ trackChanges: false });
    await workbench.changes.refresh();
    expect(workbench.changes.files).toEqual([]);
    const before = calls(platform, 'unseen_files').length;
    await write('/p/b.md', 'other\n');
    expect(calls(platform, 'unseen_files')).toHaveLength(before);
  });

  it('typing in a file outside the folder starts nothing', async () => {
    const { platform, workbench } = await setup();
    const { doc, lines } = await openFile(workbench, '/docs/a.md');
    await lines.refresh();
    doc.edited('typed');
    await lines.catchUp();
    expect(calls(platform, 'compare_seen')).toEqual([]);
  });
});

describe('2.1 Simplified Chinese', () => {
  it('follows the system when that is Simplified Chinese', () => {
    const preferred = (...tags) => { Object.defineProperty(navigator, 'languages', { value: tags, configurable: true }); return resolveLanguage('system'); };
    expect(preferred('zh-CN', 'en')).toBe('zh-Hans');
    expect(preferred('zh')).toBe('zh-Hans');
    expect(preferred('zh-TW', 'es-MX')).toBe('es');
    expect(preferred('zh-HK')).toBe('en');
    expect(preferred('de', 'en-GB')).toBe('en');
    expect(resolveLanguage('zh-Hans')).toBe('zh-Hans');
  });

  it('counts Han characters one by one, and other words whole', () => {
    expect(wordCount('你好，world 2024！', 'zh-Hans')).toBe(4);
    expect(wordCount('two words', 'zh-Hans')).toBe(2);
    expect(wordCount('你好 world', 'en')).toBe(2);
  });
});

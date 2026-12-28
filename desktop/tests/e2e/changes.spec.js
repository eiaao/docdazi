// What other programs changed since a file was seen last: the list, the bar, the earlier text, "seen".
import { test, expect, mod } from './fixtures.js';

const rows = (page) => page.locator('#changes .change-row').evaluateAll((nodes) => nodes.map((node) => [node.querySelector('.name').textContent, node.querySelector('.what').textContent]));
const where = (page) => page.locator('.p-changebar .where');
const highlighted = (page, kind) => page.evaluate((name) => [...(CSS.highlights.get(`change-${name}`) ?? [])].map((range) => {
  const text = document.createRange();
  text.setStart(range.startContainer, range.startOffset);
  text.setEnd(range.endContainer, range.endOffset);
  return text.toString();
}), kind);
const outside = (page, path, text) => page.evaluate(([p, t]) => { const { platform } = window.docdazi; platform.externalWrite(p, t); platform.folderChanged(); }, [path, text]);
const english = (page) => page.evaluate(() => window.docdazi.workbench.prefs.update({ language: 'en' }));
const show = (page, path) => page.evaluate((p) => window.docdazi.workbench.openPath(p), path);

test.beforeEach(async ({ app, page }) => { void app; await english(page); });

test('with nothing to see, nothing is there', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': ['same\n', 'same\n'] });
  await app.open('/w/a.md');
  for (const selector of ['#changes-block', '.p-changebar', '.git-mark', '.p-git-toggle']) await expect(page.locator(selector)).toHaveCount(0);
  await page.keyboard.press('F8');
  await expect(page.locator('#toast')).toHaveText('All changes seen');
});

test('F8 goes through all places of all files, Ctrl+D says seen, and that can be undone', async ({ app, page }) => {
  await app.changed('/w', {
    '/w/a.md': ['one\n\ntwo\n\nthree\n', 'ONE\n\ntwo\n\nTHREE\n'],
    '/w/b.md': ['b\n', 'B\n'],
    '/w/new.md': [null, 'n\n'],
  });
  expect(await rows(page)).toEqual([['a.md', '2 changes'], ['b.md', '1 change'], ['new.md', 'New']]);
  await page.keyboard.press('F8');
  await expect(app.page.locator('.p-doc-title')).toHaveText('a');
  await expect(where(page)).toHaveText('Change 1 of 2');
  await page.keyboard.press('F8');
  await expect(where(page)).toHaveText('Change 2 of 2');
  await expect(page.locator('.p-change-next')).toContainText('b.md');
  await page.keyboard.press('F8');
  await expect(page.locator('.p-doc-title')).toHaveText('b');
  await expect(where(page)).toHaveText('Change 1 of 1');
  await page.keyboard.press('Shift+F8');
  await expect(page.locator('.p-doc-title')).toHaveText('a');
  await expect(where(page)).toHaveText('Change 2 of 2');

  await page.keyboard.press(`${mod}+d`);
  await expect(page.locator('.p-doc-title')).toHaveText('b');
  expect(await rows(page)).toEqual([['b.md', '1 change'], ['new.md', 'New']]);
  await page.locator('#toast button').click();
  await expect(page.locator('.p-doc-title')).toHaveText('a');
  await expect(page.locator('#changes .change-row')).toHaveCount(3);
  for (const title of ['b', 'new']) { await page.keyboard.press(`${mod}+d`); await expect(page.locator('.p-doc-title')).toHaveText(title); }
  await expect(where(page)).toHaveText('New file: everything is new');
  await page.keyboard.press(`${mod}+d`);
  await expect(page.locator('#changes-block')).toHaveText('All changes seen');
  await expect(page.locator('.p-changebar')).toHaveCount(0);
});

test('new words are marked, and the earlier text opens above with the old ones', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': ['# T\n\n试用两周，反馈很好。\n\ngone here\n\n- x\n- y\n\nshorter now, yes\n', '# T\n\n试用四周，反馈很好。\n\n- x\n- y2\n\nshorter now\n'] });
  await app.open('/w/a.md');
  await expect.poll(() => highlighted(page, 'new')).toEqual(['四', 'y2']);
  const text = page.locator('.p-doc');
  await expect(text.locator('.was')).toHaveCount(0);
  await page.locator('button.git-mark').first().click();
  await expect(text.locator('.was')).toHaveText('Before试用两周，反馈很好。');
  expect(await highlighted(page, 'old')).toEqual(['两']);
  await page.locator('button.git-mark').first().click();
  await expect(text.locator('.was')).toHaveCount(0);
  // Taken out as a whole.
  await text.locator('.gone').click();
  await expect(text.locator('.was')).toHaveText('Removedgone here');
  await text.locator('.gone').click();
  // By keys: F8 stops at a place, Enter opens it.
  await page.keyboard.press('F8');
  await page.keyboard.press('Enter');
  await expect(text.locator('.was')).toHaveCount(1);
  // All at once, and back to the page as it was.
  await page.locator('.p-change-originals').click();
  await expect(text.locator('.was')).toHaveCount(4);
  expect(await highlighted(page, 'new')).toEqual(['四', 'y2']);
  await page.locator('.p-change-originals').click();
  await expect(text.locator('.was')).toHaveCount(0);
  const coloured = () => page.evaluate(() => document.adoptedStyleSheets.filter((sheet) => [...sheet.cssRules].some((rule) => rule.selectorText?.includes('change-new'))).length);
  expect(await coloured()).toBe(1);
  await page.locator('.p-git-toggle').click();
  await expect(text.locator('.gone')).toHaveCount(0);
  await expect.poll(coloured).toBe(0);
  expect(await highlighted(page, 'new')).toEqual([]);
});

test('a cell tells what it was; rows are found again by their first cell', async ({ app, page }) => {
  const head = '| Item | Cost |\n|---|---|\n';
  await app.changed('/w', {
    '/w/a.md': [`${head}| Tea | 331 |\n| Milk | 5 |\n| Ice | 7 |\n`, `${head}| Tea | 313 |\n| Ice | 7 |\n| Rum | 9 |\n`],
    '/w/c.csv': ['id,v\na,1\nb,2\nc,3\n', 'id,v\na,1\nb,20\nc,3\nd,4\n'],
  });
  await app.open('/w/a.md');
  const cell = page.locator('.p-doc .cell-changed');
  await expect(cell).toHaveText('313');
  await cell.click();
  await expect(page.locator('.cell-pop dl')).toHaveText('Before331Now313');
  await page.keyboard.press('Escape');
  await expect(page.locator('.cell-pop')).toHaveCount(0);
  await expect(page.locator('.p-doc .row-new')).toHaveText(/^\s*Rum\s*9\s*$/);
  await expect(page.locator('.p-doc .row-cut')).toHaveCount(1);
  // Where it stood.
  expect(await page.locator('.p-doc tr').evaluateAll((list) => list.map((row) => row.cells[0].textContent.trim().slice(0, 5)))).toEqual(['Item', 'Tea', 'A row', 'Ice', 'Rum']);
  await page.locator('.p-doc .row-cut .gone').click();
  await expect(page.locator('.p-doc .row-was')).toHaveText('Milk5');
  await show(page, '/w/c.csv');
  await expect(cell).toHaveText('20');
  await expect(page.locator('.p-doc .row-new')).toHaveText(/^\s*d\s*4\s*$/);
  await page.keyboard.press('F8');
  await expect(page.locator('.cell-pop dl')).toHaveText('Before2Now20');
});

test('old lines shown in code are neither copied nor run', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.js': ['let a = 1;\nlet gone;\nlet b;\n', 'let a = 2;\nlet b;\nlet c;\n'] });
  await show(page, '/w/a.js');
  await expect(page.locator('.codeblock')).toBeVisible();
  await page.locator('.p-change-originals').click();
  await expect(page.locator('.p-doc .was')).toHaveCount(1);
  await expect(page.locator('.p-doc .was')).toHaveText('let a = 1;\nlet gone;');
  await page.evaluate(() => { navigator.clipboard.writeText = async (text) => { window.copied = text; }; });
  await page.locator('.codeblock').hover();
  await page.locator('.codeblock .copy').first().click();
  expect(await page.evaluate(() => window.copied)).toBe('let a = 2;\nlet b;\nlet c;');
  await page.locator('.p-change-originals').click();
  await expect(page.locator('.p-doc code')).toHaveText('let a = 2;\nlet b;\nlet c;\n', { useInnerText: false });
});

test('what is typed here is not a change, unless there were some that were not seen', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': ['one\n\ntwo\n', 'one\n\ntwo\n'], '/w/b.md': ['one\n\ntwo\n\nend\n', 'one\n\nTWO\n\nend\n'] });
  const type = async (path) => {
    await show(page, path);
    await page.keyboard.press(`${mod}+3`);
    await page.locator('.cm-content').click();
    await page.keyboard.press('Control+End');
    await page.keyboard.type('mine');
    await page.keyboard.press(`${mod}+s`);
    await expect.poll(() => app.file(path)).toContain('mine');
    await page.evaluate(() => window.docdazi.platform.folderChanged());
    await page.keyboard.press(`${mod}+1`);
    await expect(page.locator('.p-reader')).toBeFocused();
  };
  await type('/w/a.md');
  await expect(page.locator('.p-changebar')).toHaveCount(0);
  expect(await rows(page)).toEqual([['b.md', '1 change']]);
  await type('/w/b.md');
  await expect(where(page)).toHaveText('2 changes since you last looked');
  await page.keyboard.press(`${mod}+d`);
  await expect(page.locator('#changes-block')).toHaveText('All changes seen');
  // Then another program: only its own.
  await outside(page, '/w/b.md', 'ONE\n\nTWO\n\nend\nmine\n');
  await expect(where(page)).toHaveText('1 change since you last looked');
});

test('deleted, renamed, rewritten, only spaces, and files whose text is not kept', async ({ app, page }) => {
  const lines = (word) => Array.from({ length: 12 }, (_, i) => `${word}${i} ${word}`).join('\n\n');
  await app.changed('/w', {
    '/w/gone.md': ['# Was here\n', null],
    '/w/old.md': ['the same\n', null], '/w/moved.md': [null, 'the same\n'],
    '/w/rewritten.md': [lines('a'), lines('b')],
    '/w/secret.txt': ['k=1\n', 'k=2\n'],
    '/w/spaces.md': ['a\n\nb\n', 'a\n\n\n\nb\n'],
  });
  expect(await rows(page)).toEqual([['gone.md', 'Deleted'], ['moved.md', 'Renamed'], ['rewritten.md', 'Rewritten'], ['secret.txt', 'Changed'], ['spaces.md', 'Spaces']]);
  await page.keyboard.press('F8');
  await expect(where(page)).toHaveText('This file was deleted. This is what it had');
  await expect(page.locator('.p-doc h1')).toHaveText('Was here');
  await page.keyboard.press(`${mod}+3`);
  await expect(page.locator('.cm-content')).toHaveAttribute('contenteditable', /false|true/);
  await page.keyboard.press(`${mod}+1`);
  for (const text of ['Renamed from old.md. The content is the same', 'Almost entirely rewritten', 'Changed, but what it had before cannot be shown · It may hold keys, so its text is not kept', 'Only spaces or blank lines changed']) {
    await page.keyboard.press('F8');
    await expect(where(page)).toHaveText(text);
  }
  await show(page, '/w/rewritten.md');
  await page.locator('.p-change-old').click();
  await expect(page.locator('.p-doc')).toContainText('a0 a');
  await expect(page.locator('.p-source')).toHaveText('Earlier version · Read-only');
  await page.evaluate(() => window.docdazi.workbench.changes.seeAll());
  await expect(page.locator('#changes-block')).toHaveText('All changes seen');
});

test('the line being read stays where it is when changes come, and the bar with them', async ({ app, page }) => {
  const text = Array.from({ length: 60 }, (_, i) => `Paragraph ${i} of a long page.`);
  await app.changed('/w', { '/w/a.md': [text.join('\n\n'), text.join('\n\n')] });
  await app.open('/w/a.md');
  const line = page.locator('.p-doc p', { hasText: 'Paragraph 30 ' });
  // Without the help some browsers give.
  await page.locator('.p-reader').evaluate((node) => { node.style.overflowAnchor = 'none'; });
  await line.evaluate((node) => { node.scrollIntoView({ block: 'start' }); });
  const top = async () => (await line.boundingBox()).y;
  const before = await top();
  await outside(page, '/w/a.md', [...text.slice(0, 5), 'NEW', ...text.slice(6)].join('\n\n'));
  await expect(page.locator('.p-changebar')).toBeVisible();
  await expect.poll(async () => Math.abs((await top()) - before)).toBeLessThan(2);
  await page.locator('.p-change-originals').click();
  await expect(page.locator('.p-doc .was')).toHaveCount(1);
  await expect.poll(async () => Math.abs((await top()) - before)).toBeLessThan(2);
});

test('find does not look in the earlier text', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': ['needle one\n', 'needle two\n'] });
  await app.open('/w/a.md');
  await page.locator('.p-change-originals').click();
  await expect(page.locator('.p-doc .was')).toHaveText('Beforeneedle one');
  await page.keyboard.press(`${mod}+f`);
  await page.keyboard.type('needle one');
  await page.keyboard.press('Enter');
  await expect(page.locator('.p-find-status')).toHaveText('No results');
  await page.locator('.p-find-input').fill('needle two');
  await page.keyboard.press('Enter');
  await expect(page.locator('.p-find-status')).toHaveText('');
});

test('many files are listed by folder; a switched branch says so', async ({ app, page }) => {
  const files = Object.fromEntries(Array.from({ length: 205 }, (_, i) => [`/w/${i % 2 ? 'odd' : 'even'}/${i}.md`, ['x\n', 'y\n']]));
  await page.evaluate(() => { window.docdazi.platform.state.switched = true; });
  await app.changed('/w', files);
  await page.evaluate(async () => { window.docdazi.platform.state.switched = true; await window.docdazi.workbench.changes.refresh(); });
  expect(await rows(page)).toEqual([['even', '103 files'], ['odd', '102 files']]);
  await expect(page.locator('.changes-note')).toContainText('You switched branches');
  await page.locator('#changes .folder-row').last().click();
  await expect(page.locator('#changes .change-row')).toHaveCount(104);
  await page.locator('#changes-see-all').click();
  await expect(page.locator('#changes-block')).toHaveText('All changes seen');
  await page.locator('#toast button').click();
  await expect(page.locator('#changes .change-row')).toHaveCount(104);
});

test('the settings turn it off and forget what was kept', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': ['one\n', 'ONE\n'] });
  await app.open('/w/a.md');
  await expect(page.locator('.p-changebar')).toBeVisible();
  await page.keyboard.press(`${mod}+,`);
  await expect(page.locator('#forget-seen')).toBeEnabled();
  page.once('dialog', (dialog) => dialog.accept());
  await page.locator('#forget-seen').click();
  await expect(page.locator('.p-changebar')).toHaveCount(0);
  await expect(page.locator('#changes-block')).toHaveCount(0);
  await outside(page, '/w/a.md', 'more\n');
  await expect(page.locator('.p-changebar')).toHaveCount(1);
  await page.locator('#track-setting').uncheck();
  await expect(page.locator('.p-changebar')).toHaveCount(0);
  await expect(page.locator('#changes-block')).toHaveCount(0);
});

test('switched off and on again in the settings, the list comes back with what changed meanwhile', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': ['one\n', 'ONE\n'], '/w/b.md': ['b\n', 'b\n'], '/w/mine.md': ['m\n', 'm\n'] });
  await app.open('/w/a.md');
  await expect(page.locator('.p-changebar')).toBeVisible();
  await page.keyboard.press(`${mod}+,`);
  const track = page.locator('#track-setting');
  await track.uncheck();
  await expect(page.locator('#changes-block')).toHaveCount(0);
  await expect(page.locator('.p-changebar')).toHaveCount(0);
  await outside(page, '/w/b.md', 'B\n');
  await page.evaluate(() => window.docdazi.platform.invoke('write_document', { path: '/w/mine.md', text: 'typed here\n', lineEnding: 'lf', expected: null }));
  await track.check();
  await expect.poll(() => rows(page)).toEqual([['a.md', '1 change'], ['b.md', '1 change'], ['mine.md', '1 change']]);
  await expect(page.locator('.p-changebar')).toBeVisible();

  // What is kept can be deleted while it is off; then it starts from how it is.
  await track.uncheck();
  await expect(page.locator('#forget-seen')).toBeEnabled();
  page.once('dialog', (dialog) => dialog.accept());
  await page.locator('#forget-seen').click();
  await expect(page.locator('#forget-seen')).toBeDisabled();
  await track.check();
  await expect(track).toBeChecked();
  await expect(page.locator('#forget-seen')).toBeEnabled();
  await expect(page.locator('#changes-block')).toHaveCount(0);
});

test('a failure to keep what was seen is told, and the file stays in the list', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': ['one\n', 'ONE\n'] });
  await app.open('/w/a.md');
  await expect(page.locator('.p-changebar')).toBeVisible();
  await page.evaluate(() => window.docdazi.platform.failNext('mark_seen', 'io', { message: 'disk full' }));
  await page.locator('.p-change-seen').click();
  await expect(page.locator('#toast')).toContainText('disk full');
  await expect(page.locator('#changes .change-row')).toHaveCount(1);
  await expect(page.locator('.p-changebar')).toBeVisible();
});

test('the earlier text is cleaned like the page: nothing in it runs or is fetched', async ({ app, page }) => {
  const asked = [];
  page.on('request', (request) => { if (request.url().includes('outside.test')) asked.push(request.url()); });
  await app.changed('/w', { '/w/a.md': ['one <img src="x" onerror="window.ran = 1"> ![pic](https://outside.test/a.png) <a href="javascript:window.ran=1">go</a>\n\n<script>window.ran = 1</script>\n\nend\n', 'two\n\nend\n'] });
  await app.open('/w/a.md');
  await page.locator('.p-change-originals').click();
  await expect(page.locator('.p-doc .was').first()).toContainText('one');
  expect(await page.locator('.p-doc .was').evaluateAll((boxes) => boxes.map((box) => box.querySelectorAll('img, script, [onerror], [href^="javascript"]').length))).not.toContain(1);
  expect(await page.evaluate(() => window.ran)).toBeUndefined();
  expect(asked).toEqual([]);
});

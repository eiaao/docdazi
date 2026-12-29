// The Git history of the working folder: only looked at. The stand-in is held to the core by tests/git-cases.json.
import { test, expect, mod, pdf } from './fixtures.js';

const commits = (page) => page.locator('.git-row');
const names = (page) => page.locator('.git-row b');
const files = (page) => page.locator('.git-file');
const title = (page) => page.locator('.git-head b');
const reader = (page) => page.locator('.git-reader');
const chosen = (page) => page.locator('.git-row.active b');
const menu = (page) => page.locator('#context-menu');
const said = (page) => page.locator('.git-body .none');
const git = (page, change, value) => page.evaluate(([source, given]) => { const { platform } = window.docdazi; new Function('git', 'platform', 'value', source)(window.git, platform, given); platform.folderChanged({ git: true }); }, [change, value]);

/** A project with two branches, one of them merged, a file that moved, a table and something not committed. */
async function project(page, { open = true } = {}) {
  await page.evaluate(async () => {
    const { platform, workbench } = window.docdazi;
    await workbench.prefs.update({ language: 'en' });
    const git = window.git = platform.git('/r');
    const midnight = new Date().setHours(0, 0, 0, 0) / 1000;
    const at = (days, hour = 10) => ({ time: midnight - days * 86400 + (days ? hour * 3600 : 0) });
    git.commit('Start', { 'README.md': '# Sample\n\nOpen it.\n', 'docs/plan.md': '# Plan\n\nReady in ten minutes.\n\n- one\n- the second part\n\nThe end.\n', 'sales.csv': 'region,oct,goal\nEast,1,4\nWest,2,5\n' }, { ...at(9), author: 'Lin' });
    git.checkout('guide', { from: 'main' });
    git.commit('Draft the guide', { 'guide.md': '# Guide\n\nFirst.\n' }, { ...at(8), author: 'Codex' });
    git.commit('Guide: shortcuts', { 'guide.md': '# Guide\n\nFirst. Then more.\n' }, { ...at(7), author: 'Codex' });
    git.checkout('main');
    git.commit('Winter sales', { 'sales.csv': 'region,oct,dec,goal\nEast,1,3,4\nWest,2,4,6\n' }, { ...at(6), author: 'Lin' });
    git.merge(['guide'], 'Merge the guide', { ...at(5), tags: ['v0.1'] });
    git.commit('Rename the guide\n\nIts name is what it is for.', { 'guide.md': null, 'docs/how to.md': '# Guide\n\nFirst. Then more.\n' }, { ...at(4), author: 'Lin' });
    git.checkout('table', { from: 'main' });
    git.commit('Table: goals', { 'docs/plan.md': '# Plan\n\nReady in ten minutes.\n\n- one\n- the second part, and tables\n\nThe end.\n', 'table.js': 'export const a = 1;\n' }, { ...at(1), author: 'Codex' });
    git.checkout('main');
    git.commit('Say how to install', { 'README.md': '# Sample\n\nInstall it, then open it.\n' }, at(1, 9));
    git.commit('Plan: five minutes', { 'docs/plan.md': '# Plan\n\nReady in five minutes.\n\n- one\n- the second part\n\nThe end.\n', 'old.txt': 'x\n' }, { ...at(0), author: 'Lin' });
    for (const [path, id] of git.commits.get(git.head).tree) platform.writeFile(`/r/${path}`, git.blobs.get(id));
    platform.writeFile('/r/README.md', '# Sample\n\nInstall it, then open it now.\n');
    platform.state.gitStatus = { entries: { '/r/README.md': 'modified' }, dirtyFolders: [] };
    await workbench.openFolder('/r');
  });
  if (!open) return;
  await page.locator('#workspace-git').click();
  await expect(chosen(page)).toHaveText('Plan: five minutes');
  await expect(title(page)).toHaveText('plan.md');
  await expect(reader(page).locator('ins')).toHaveText('five');
}

test('the way in is there only in a repository, and the tab is found again', async ({ app, page }) => {
  await app.write('/plain/a.md', 'a\n');
  await page.evaluate(() => window.docdazi.workbench.openFolder('/plain'));
  await expect(page.locator('#workspace-tree .tree-row')).toHaveCount(1);
  await expect(page.locator('#workspace-git')).toHaveCount(0);
  await page.locator('#workspace-tree .tree-row').click({ button: 'right' });
  await expect(menu(page)).not.toContainText('Git');
  await page.keyboard.press('Escape');

  await project(page);
  await app.open('/r/docs/plan.md');
  await page.locator('#workspace-git').click();
  await expect(chosen(page)).toBeVisible();
  expect((await app.tabs()).filter((tab) => tab.title === 'git')).toHaveLength(1);
  await page.keyboard.press(`${mod}+w`);
  await expect(page.locator('.git-history')).toHaveCount(0);
});

test('the line of a branch by days, with what was not committed on top', async ({ page, app }) => {
  void app;
  await project(page);
  await expect(names(page)).toHaveText(['Uncommitted changes', 'Plan: five minutes', 'Say how to install', 'Rename the guide', 'Merge the guide', 'Winter sales', 'Start']);
  await expect(page.locator('.git-day')).toHaveText(['Today', 'Yesterday', 'Earlier']);
  await expect(page.locator('.git-row .tag')).toHaveText(['v0.1']);
  await expect(commits(page).nth(3)).toHaveAttribute('title', 'Rename the guide\n\nIts name is what it is for.');
  await commits(page).first().click();
  await expect(title(page)).toHaveText('README.md');
  await expect(reader(page).locator('ins')).toHaveText('now');
  // One file: no list.
  await expect(files(page)).toHaveCount(0);
});

test('a merge opens what it brought in, and closes', async ({ page, app }) => {
  void app;
  await project(page);
  const count = page.locator('.git-count');
  await expect(count).toHaveText('2 commits ▾');
  await count.click();
  await expect(page.locator('.git-row.inner b')).toHaveText(['Guide: shortcuts', 'Draft the guide']);
  await page.locator('.git-row.inner').first().click();
  await expect(reader(page).locator('ins')).toHaveText('Then more.');
  await count.click();
  await expect(page.locator('.git-row.inner')).toHaveCount(0);
});

test('the line of an open merge runs beside the names of its files, not through them', async ({ page, app }) => {
  void app;
  await project(page);
  await git(page, "git.checkout('two', { from: 'main' }); for (const n of [1, 2]) git.commit(`On the side ${n}`, { [`one-${n}.md`]: '1\\n', [`two-${n}.md`]: '2\\n' }); git.checkout('main'); git.merge(['two'], 'Merge two')");
  const merge = commits(page).filter({ hasText: 'Merge two' });
  await merge.click();
  await expect(files(page)).toHaveText(['one-1.md', 'one-2.md', 'two-1.md', 'two-2.md'].map((name) => `${name}new`));
  /** From the right edge of the second line to the first letter, of each file. */
  const room = () => files(page).evaluateAll((rows) => rows.map((row) => { const line = row.querySelector('.wire i.b'); return line && row.querySelector(':scope > span:not(.wire)').getBoundingClientRect().left - line.getBoundingClientRect().right; }));
  const left = () => files(page).locator('span:not(.wire)').evaluateAll((names) => names.map((name) => Math.round(name.getBoundingClientRect().left)));
  const closed = await left();
  await merge.locator('.git-count').click();
  await expect(page.locator('.git-row.inner')).toHaveCount(2);
  for (const space of await room()) expect(space).toBeGreaterThan(6);
  // The same under each of the commits it brought in; the last one has no line below it.
  const open = await left();
  for (const at of [0, 1]) {
    await page.locator('.git-row.inner').nth(at).click();
    await expect(files(page)).toHaveCount(2);
    expect(await left()).toEqual(open.slice(0, 2));
    if (!at) for (const space of await room()) expect(space).toBeGreaterThan(6);
  }
  await merge.click();
  await merge.locator('.git-count').click();
  expect(await left()).toEqual(closed);
});

test('files of a commit are listed under it; new and deleted ones say so', async ({ page, app }) => {
  void app;
  await project(page);
  await expect(files(page)).toHaveText(['plan.md', 'old.txtnew']);
  await files(page).nth(1).click();
  await expect(title(page)).toHaveText('old.txt');
  await expect(reader(page).locator('.version-lines .fresh')).toHaveText('x');
  // Nothing to choose between for a text without a page.
  await expect(page.locator('.git-source')).toHaveCount(0);
  await git(page, "git.commit('Without it', { 'old.txt': null, 'docs/plan.md': 'x\\n' })");
  await expect(names(page).nth(1)).toHaveText('Without it');
  await commits(page).nth(1).click();
  await expect(files(page)).toHaveText(['plan.md', 'old.txtdeleted']);
  await files(page).nth(1).click();
  await expect(reader(page).locator('.version-lines .taken')).toHaveText('x');
});

test('files of the same name say where they are, and only those', async ({ page, app }) => {
  void app;
  await project(page);
  await git(page, "git.commit('Readmes', { 'README.md': 'x\\n', 'docs/README.md': 'x\\n', 'src/lib/README.md': 'x\\n', 'src/a.js': 'a\\n' })");
  await commits(page).filter({ hasText: 'Readmes' }).click();
  await expect(files(page)).toHaveText(['README.md', 'README.mddocsnew', 'a.jsnew', 'README.mdlibnew']);
  await expect(files(page).locator('small')).toHaveText(['docs', 'lib']);
  await files(page).nth(1).click();
  await expect(title(page)).toHaveAttribute('title', 'docs/README.md');
  // The same in a comparison, whose list is another.
  await page.locator('.git-compare').click();
  await page.locator('.git-own button').click();
  await expect(files(page).locator('small')).toHaveText(['docs', 'lib']);
});

test('a page, a table and lines show what changed, and F8 goes through it', async ({ page, app }) => {
  void app;
  await project(page);
  await expect(reader(page).locator('del')).toHaveText('ten');
  await expect(reader(page).locator('h1')).toHaveText('Plan');
  await page.locator('.git-source').click();
  await expect(reader(page).locator('.version-lines .taken')).toHaveText('Ready in ten minutes.');
  await expect(reader(page).locator('.version-lines .fresh')).toHaveText('Ready in five minutes.');
  await page.locator('.git-source').click();
  await commits(page).filter({ hasText: 'Winter' }).click();
  await expect(reader(page).locator('th')).toHaveText(['region', 'oct', 'dec', 'goal']);
  await expect(reader(page).locator('td.other').last()).toHaveText('56');
  const at = () => reader(page).locator('.current').textContent();
  await page.keyboard.press('F8');
  const first = await at();
  await page.keyboard.press('F8');
  expect(await at()).not.toBe(first);
  await page.keyboard.press('Shift+F8');
  expect(await at()).toBe(first);
  await page.locator('.git-next').click();
  expect(await at()).not.toBe(first);
});

test('nothing on the page can be changed, and no key of a document does anything', async ({ page, app }) => {
  void app;
  await project(page);
  await git(page, "git.commit('Tasks', { 'docs/plan.md': '- [ ] do it\\n' })");
  await commits(page).filter({ hasText: 'Tasks' }).click();
  await expect(reader(page).locator('input[type=checkbox]')).toHaveCount(1);
  await reader(page).locator('input[type=checkbox]').click({ force: true });
  await expect(reader(page).locator('input[type=checkbox]')).not.toBeChecked();
  const before = await page.evaluate(() => { window.docdazi.platform.state.calls.length = 0; return window.docdazi.workbench.tab.mode; });
  for (const key of ['s', 'd', 'p', '2', '3', 'Shift+n', 'e']) await page.keyboard.press(`${mod}+${key}`);
  const calls = await page.evaluate(() => window.docdazi.platform.state.calls.map(({ cmd }) => cmd));
  expect(calls.filter((cmd) => /save|write|seen|note|print|export/.test(cmd) && !/^save_session/.test(cmd))).toEqual([]);
  expect(await page.evaluate(() => window.docdazi.workbench.tab.mode)).toBe(before);
  expect(await page.evaluate(() => window.docdazi.workbench.tab.doc.fixed)).toBe(true);
  for (const gone of ['.p-changebar', '.p-segmented', '.cm-editor:visible', 'dialog[open]']) await expect(page.locator(gone)).toHaveCount(0);
});

test('another branch is chosen from the list, local ones first; with many it can be searched', async ({ page, app }) => {
  void app;
  await project(page);
  await page.evaluate(() => { window.git.remotes.set('origin/main', window.git.head); });
  await git(page, '');
  await expect.poll(() => page.evaluate(() => window.docdazi.workbench.tab.history.repository.branches.length)).toBe(4);
  await page.locator('.git-pick').click();
  const options = page.getByRole('option');
  await expect(options).toHaveText(['guide', 'main✓', 'table', 'origin/main']);
  await expect(page.locator('.git-choice input')).toHaveCount(0);
  await options.nth(2).click();
  await expect(page.locator('.git-pick')).toHaveText('table');
  // What was not committed belongs to the one that is checked out.
  await expect(names(page).first()).toHaveText('Table: goals');
  await git(page, 'for (let i = 0; i < 3000; i++) git.refs.set(`topic/${i}`, git.head)');
  await expect.poll(() => page.evaluate(() => window.docdazi.workbench.tab.history.repository.branches.length)).toBe(3004);
  await page.locator('.git-pick').click();
  await page.locator('.git-choice input').fill('topic/2999');
  await expect(options).toHaveText(['topic/2999']);
  await page.keyboard.press('Enter');
  await expect(page.locator('.git-pick')).toHaveText('topic/2999');
  await expect(names(page).first()).toHaveText('Plan: five minutes');
  await expect(chosen(page)).toHaveText('Plan: five minutes');
  // One that goes on from there.
  await page.evaluate(() => { window.git.checkout('ahead', { from: 'main' }); window.git.commit('Further', { 'f.md': 'f\n' }); window.git.checkout('main'); });
  await git(page, '');
  await page.locator('.git-pick').click();
  await page.locator('.git-choice input').fill('ahead');
  await expect(options).toHaveText(['ahead']);
  await page.keyboard.press('Enter');
  await expect(chosen(page)).toHaveText('Further');
  await expect(chosen(page)).toBeInViewport();
});

test('the search looks at messages, authors and ids, also inside merges', async ({ page, app }) => {
  void app;
  await project(page);
  await page.locator('.git-search').click();
  const field = page.locator('.git-find input');
  await expect(field).toBeFocused();
  await field.fill('SHORTCUTS');
  await expect(names(page)).toHaveText(['Guide: shortcuts']);
  await field.fill('codex');
  await expect(names(page)).toHaveText(['Guide: shortcuts', 'Draft the guide']);
  await field.fill(await page.evaluate(() => [...window.git.commits.keys()][0].slice(0, 8)));
  await expect(names(page)).toHaveText(['Start']);
  await page.keyboard.press('ArrowDown');
  await expect(chosen(page)).toHaveText('Start');
  await field.fill('no such');
  await expect(page.locator('.git-list')).toHaveText('No matching commits.');
  await field.press('Escape');
  await expect(field).toHaveCount(0);
  await expect(names(page)).toHaveCount(7);
  await page.keyboard.press(`${mod}+f`);
  await expect(field).toBeFocused();
});

test('two branches: what the second did itself, or all; and the files as they are', async ({ page, app }) => {
  void app;
  await project(page);
  await page.locator('.git-compare').click();
  const side = (name) => page.locator(`[data-side=${name}] span`);
  await expect(side('from')).toHaveText('main');
  // The one that was worked on last, not the one that is merged.
  await expect(side('to')).toHaveText('table');
  await expect(page.locator('.git-own')).toHaveText('Only what table changed itself Show all differences');
  await expect(files(page)).toHaveText(['plan.md', 'table.jsnew']);
  await expect(reader(page).locator('ins')).toHaveText(', and tables');
  await page.locator('.git-own button').click();
  await expect(page.locator('.git-own')).toHaveText('All differences between the two Show only its own');
  await expect(files(page)).toHaveText(['README.md', 'plan.md', 'old.txtdeleted', 'table.jsnew']);
  await page.locator('[data-side=to]').click();
  await page.getByRole('option', { name: 'Current files' }).click();
  await expect(page.locator('.git-own')).toHaveCount(0);
  await expect(files(page)).toHaveText(['README.md']);
  await expect(reader(page).locator('ins')).toHaveText('now');
  await page.locator('[data-side=from]').click();
  await page.getByRole('option', { name: 'guide' }).click();
  await expect(files(page)).toHaveText(['README.md', 'how to.md', 'plan.md', 'old.txtnew', 'sales.csv']);
  await page.locator('.git-back').click();
  await expect(chosen(page)).toHaveText('Plan: five minutes');
  await expect(title(page)).toHaveText('plan.md');
});

test('the menu of a commit: with the present files, with another commit, its id', async ({ page, app, context }) => {
  void app;
  await context.grantPermissions(['clipboard-read', 'clipboard-write']);
  await project(page);
  const row = commits(page).filter({ hasText: 'Winter' });
  await row.click({ button: 'right' });
  await expect(menu(page).getByRole('menuitem')).toHaveText(['Compare with Current Files', 'Compare with Another Commit…', 'Copy Commit ID']);
  await menu(page).getByText('Copy Commit ID').click();
  const id = await page.evaluate(() => [...window.git.commits.values()].find(({ message }) => message === 'Winter sales').id);
  expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(id);
  // By the menu key, also where the browser makes an event of the mouse of it, as WebView2 does.
  await page.evaluate(() => { window.own = (event) => { if (event.isTrusted) { event.preventDefault(); event.stopImmediatePropagation(); } }; window.addEventListener('contextmenu', window.own, true); });
  await page.keyboard.press('ContextMenu');
  await page.locator('.git-list').evaluate((node) => { window.removeEventListener('contextmenu', window.own, true); node.dispatchEvent(new PointerEvent('contextmenu', { bubbles: true, cancelable: true, pointerType: 'mouse', button: 2, clientX: 700, clientY: 700 })); });
  await expect(menu(page)).toBeVisible();
  expect((await menu(page).boundingBox()).x).toBeLessThan(600);
  await page.keyboard.press('Escape');
  await row.click({ button: 'right' });
  await menu(page).getByText('Compare with Current Files').click();
  await expect(page.locator('[data-side=from]')).toHaveText('FromWinter sales');
  await expect(page.locator('[data-side=to]')).toHaveText('ToCurrent files');
  await page.keyboard.press('Escape');
  await row.click({ button: 'right' });
  await menu(page).getByText('Another Commit').click();
  await page.locator('.git-choice input').fill('start');
  await expect(page.getByRole('option')).toHaveText(['Start']);
  await page.keyboard.press('Enter');
  // From the earlier to the later one, whichever was asked first.
  await expect(page.locator('[data-side=from]')).toHaveText('FromStart');
  await expect(page.locator('[data-side=to]')).toHaveText('ToWinter sales');
  await expect(title(page)).toHaveText('sales.csv');
  // What was not committed has no menu.
  await page.keyboard.press('Escape');
  await commits(page).first().click({ button: 'right' });
  await expect(menu(page)).toBeHidden();
});

test('the menu of a file: the present one, its history through its names, a version saved elsewhere', async ({ app, page }) => {
  await project(page);
  await files(page).first().click({ button: 'right' });
  await expect(menu(page).getByRole('menuitem')).toHaveText(['Open Current File', 'History of This File', 'Save This Version As…']);
  const asked = await page.evaluate(() => { const { platform } = window.docdazi; window.asked = []; platform.saveDialog = async (path) => { window.asked.push(path); return window.answer; }; window.answer = null; return null; });
  expect(asked).toBeNull();
  const save = async (answer) => { await page.evaluate((to) => { window.answer = to; }, answer); if (!await menu(page).isVisible()) await files(page).first().click({ button: 'right' }); await menu(page).getByText('Save This Version As…').click(); };
  await save(null);
  const head = await page.evaluate(() => window.git.head.slice(0, 7));
  expect(await page.evaluate(() => window.asked)).toEqual([`/r/docs/plan ${head}.md`]);
  await save('/r/docs/then.md');
  await expect(page.locator('#toast')).toContainText('Saved: then.md');
  expect(await app.file('/r/docs/then.md')).toContain('five minutes');
  // One that is open is left alone.
  await app.open('/r/docs/plan.md');
  await page.evaluate(() => window.docdazi.platform.externalWrite('/r/docs/plan.md', 'mine\n'));
  await page.locator('#workspace-git').click();
  await save('/r/docs/plan.md');
  await expect(page.locator('#toast')).toContainText('plan.md is open. Choose another name.');
  expect(await app.file('/r/docs/plan.md')).toBe('mine\n');

  await files(page).first().click({ button: 'right' });
  await menu(page).getByText('Open Current File').click();
  await expect(page.locator('.p-doc-title')).toHaveText('plan');
  await page.locator('#workspace-tree .tree-row').filter({ hasText: 'how to' }).click({ button: 'right' });
  await menu(page).getByText('Show Git History').click();
  await expect(page.locator('.git-crumb')).toHaveText('History of how to.md');
  await expect(names(page)).toHaveText(['Rename the guide', 'Merge the guide']);
  await expect(said(page)).toContainText('guide.md');
  await commits(page).nth(1).click();
  await expect(title(page)).toHaveText('guide.md');
  await page.locator('.git-crumb button').click();
  await expect(names(page)).toHaveCount(7);
  await expect(chosen(page)).toHaveText('Plan: five minutes');
});

test('everything by keyboard, and Escape goes back one step at a time', async ({ page, app }) => {
  void app;
  await project(page);
  const list = page.locator('.git-list');
  await expect(list).toBeFocused();
  await page.keyboard.press('ArrowDown');
  await expect(title(page)).toHaveText('plan.md');
  await page.keyboard.press('ArrowDown');
  await expect(title(page)).toHaveText('old.txt');
  await page.keyboard.press('ArrowDown');
  await expect(chosen(page)).toHaveText('Say how to install');
  await page.keyboard.press('End');
  await expect(chosen(page)).toHaveText('Start');
  await page.keyboard.press('Home');
  await expect(chosen(page)).toHaveText('Uncommitted changes');
  await commits(page).filter({ hasText: 'Merge the guide' }).click();
  await page.keyboard.press('ArrowRight');
  await expect(page.locator('.git-row.inner')).toHaveCount(2);
  await page.keyboard.press('ArrowDown');
  await expect(chosen(page)).toHaveText('Guide: shortcuts');
  // The menu by its key, then a file's history, then back.
  await page.keyboard.press('Shift+F10');
  if (!await menu(page).isVisible()) await list.dispatchEvent('contextmenu');
  await expect(menu(page)).toBeVisible();
  await page.keyboard.press('Enter');
  await expect(page.locator('[data-side=to]')).toHaveText('ToCurrent files');
  await expect(list).toBeFocused();
  await page.keyboard.press('Escape');
  await expect(chosen(page)).toHaveText('Guide: shortcuts');
  await expect(page.locator('.git-row.inner')).toHaveCount(2);
  await page.keyboard.press('ArrowUp');
  await page.keyboard.press('ArrowLeft');
  await expect(page.locator('.git-row.inner')).toHaveCount(0);
});

test('it follows the repository without losing the place', async ({ page, app }) => {
  void app;
  await project(page);
  await commits(page).filter({ hasText: 'Winter' }).click();
  await expect(title(page)).toHaveText('sales.csv');
  await git(page, "git.commit('Just now', { 'README.md': platform.file('/r/README.md').text })");
  await expect(names(page).first()).toHaveText('Just now');
  await expect(chosen(page)).toHaveText('Winter sales');
  await expect(title(page)).toHaveText('sales.csv');
  // Another branch is checked out elsewhere.
  await git(page, "git.checkout('table')");
  await expect(page.locator('.git-pick')).toHaveText('table');
  // The one that is looked at is deleted.
  await page.locator('.git-pick').click();
  await page.getByRole('option', { name: 'guide' }).click();
  await expect(names(page)).toHaveText(['Guide: shortcuts', 'Draft the guide', 'Start']);
  await git(page, "git.refs.delete('guide')");
  await expect(page.locator('.git-pick')).toHaveText('table');
  // Behind another tab it waits, and is up to date when it is looked at again.
  await page.keyboard.press(`${mod}+t`);
  await git(page, "git.commit('Meanwhile', { 'x.md': 'x\\n' })");
  await page.locator('#workspace-git').click();
  await expect(names(page).filter({ hasText: 'Meanwhile' })).toHaveCount(1);
});

test('the place stays while the list grows above it', async ({ page, app }) => {
  void app;
  await project(page);
  await git(page, "for (let i = 0; i < 450; i++) git.commit(`number ${i}`, { 'n.md': `${i}\\n` }, { time: 1600000000 + i })");
  await expect(names(page).filter({ hasText: 'number 449' })).toHaveCount(1);
  const list = page.locator('.git-list');
  // More comes by itself, and nothing jumps.
  await list.evaluate((node) => { node.scrollTop = 190 * 44; });
  await expect.poll(() => page.evaluate(() => window.docdazi.workbench.tab.history.line.commits.length)).toBeGreaterThanOrEqual(400);
  const row = commits(page).filter({ hasText: 'number 255' });
  await list.evaluate((node) => { node.scrollTop = 195 * 44; });
  await expect(row).toBeVisible();
  await row.click();
  await expect(title(page)).toHaveText('n.md');
  const y = (await row.boundingBox()).y;
  await git(page, "git.commit('one more', { 'n.md': 'more\\n' }, { time: 1600001000 })");
  await expect.poll(() => page.evaluate(() => window.docdazi.workbench.tab.history.line.commits[0].subject)).toBe('one more');
  expect(Math.abs((await row.boundingBox()).y - y)).toBeLessThan(1);
  await expect.poll(async () => { await list.evaluate((node) => { node.scrollTop = node.scrollHeight; }); return names(page).last().textContent(); }).toBe('Start');
});

test('going quickly through commits never shows an old answer', async ({ page, app }) => {
  void app;
  await project(page);
  await git(page, "for (let i = 0; i < 60; i++) git.commit(`number ${i}`, { 'n.md': `text ${i}\\n` })");
  await expect(names(page).nth(1)).toHaveText('number 59');
  await commits(page).nth(1).click();
  await expect(reader(page).locator('ins')).toHaveText('59');
  // Answers come in any order, the first of them last.
  await page.evaluate(() => {
    const { platform } = window.docdazi;
    const ask = platform.invoke;
    let left = 30;
    window.shown = [];
    platform.invoke = async (cmd, args) => {
      if (cmd !== 'git_commit' && cmd !== 'git_file') return ask(cmd, args);
      const answer = await ask(cmd, args);
      await new Promise((resolve) => setTimeout(resolve, Math.max(0, left--) * 8));
      return answer;
    };
    const node = document.querySelector('.git-reader');
    new MutationObserver(() => window.shown.push([window.docdazi.workbench.tab.history.selected, node.textContent])).observe(node, { childList: true, subtree: true });
  });
  for (let i = 0; i < 25; i++) await page.keyboard.press('ArrowDown');
  await expect(chosen(page)).toHaveText('number 34');
  await expect(reader(page).locator('ins')).toHaveText('34');
  await page.waitForTimeout(300);
  await expect(reader(page).locator('ins')).toHaveText('34');
  const wrong = await page.evaluate(() => window.shown.filter(([id, text]) => text && !text.includes(window.git.commits.get(id).message.replace('number ', ''))));
  expect(wrong).toEqual([]);
});

test('says plainly what is not there', async ({ page, app }) => {
  void app;
  await project(page);
  await git(page, 'git.detached = git.refs.get("table")');
  await expect(page.locator('.git-pick')).toHaveText(await page.evaluate(() => window.git.head.slice(0, 7)));
  await expect(names(page).filter({ hasText: 'Table: goals' })).toHaveCount(1);
  await git(page, 'git.detached = null; git.shallow.add([...git.commits.values()].find(({ message }) => message === "Winter sales").id); platform.writeFile("/r/x", "1")');
  // The line is asked for anew when the branch is chosen again.
  await page.locator('.git-pick').click(); await page.getByRole('option', { name: 'guide' }).click();
  await page.locator('.git-pick').click(); await page.getByRole('option', { name: 'main' }).click();
  await expect(page.locator('.git-list')).toContainText('The part of the history that was downloaded ends here.');
  await commits(page).filter({ hasText: 'Winter' }).click();
  await expect(said(page)).toContainText('What changed is not known.');

  await git(page, "git.refs.set('alone', git.commit('Alone', { 'z.md': 'z\\n' }, { parents: [], time: 1 })); git.refs.set('main', [...git.commits.values()].find(({ message }) => message === 'Plan: five minutes').id)");
  await page.locator('.git-compare').click();
  await page.locator('[data-side=to]').click();
  await page.getByRole('option', { name: 'alone' }).click();
  await expect(said(page)).toHaveText('The two branches have no common beginning.');
  await page.locator('.git-back').click();

  await git(page, "git.broken = { code: 'no-git' }");
  await expect(page.locator('.git-history > .none')).toHaveText('Git was not found. Install it to see the history.');
  await git(page, "git.broken = { code: 'git', message: 'fatal: index file corrupt' }");
  await expect(page.locator('.git-history > .none')).toHaveText('Git could not answer. fatal: index file corrupt');
  await git(page, 'git.broken = null');
  await expect(chosen(page)).toBeVisible();
});

test('a repository without a commit', async ({ page, app }) => {
  await app.write('/n/a.md', 'a\n');
  await page.evaluate(async () => { const { platform, workbench } = window.docdazi; await workbench.prefs.update({ language: 'en' }); window.git = platform.git('/n'); await workbench.openFolder('/n'); });
  await page.locator('#workspace-git').click();
  await expect(page.locator('.git-pick')).toHaveText('main');
  await expect(page.locator('.git-left')).toContainText('No commits yet.');
  for (const icon of ['.git-search', '.git-compare']) await expect(page.locator(icon)).toBeDisabled();
  await git(page, "git.commit('First', { 'a.md': 'a\\n' })");
  await expect(names(page)).toHaveText(['First']);
});

test('pictures show the new one; other files only that they changed', async ({ page, app }) => {
  void app;
  await project(page);
  const picture = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';
  await git(page, "git.commit('Many', { 'a.gif': value[0], 'e.pdf': value[1], 'b.zip': 'x\\0y', 'c.txt': 'long '.repeat(300000), 'd.md': '' })", [picture, pdf(2)]);
  await commits(page).filter({ hasText: 'Many' }).click();
  await expect(page.locator('.git-said')).toHaveText('New file');
  await expect(page.locator('.git-picture img')).toHaveJSProperty('naturalWidth', 1);
  await expect(page.locator('.git-next')).toHaveCount(0);
  await files(page).filter({ hasText: 'e.pdf' }).click();
  await expect(page.locator('.git-pdf .page canvas').first()).toBeVisible();
  await files(page).filter({ hasText: 'b.zip' }).click();
  await expect(said(page)).toHaveText('It is not text. All that is known is that it changed.');
  await files(page).filter({ hasText: 'c.txt' }).click();
  await expect(said(page)).toHaveText('It is larger than 1 MB. All that is known is that it changed.');
  await files(page).filter({ hasText: 'd.md' }).click();
  await expect(said(page)).toHaveText('The file is empty.');
});

test('in a folder of a larger repository only that folder counts', async ({ page, app }) => {
  void app;
  await project(page, { open: false });
  // Opening a folder asks for nothing of this.
  expect(await page.evaluate(() => window.docdazi.platform.state.calls.filter(({ cmd }) => cmd.startsWith('git_') && cmd !== 'git_status').length)).toBe(0);
  await page.evaluate(() => window.docdazi.workbench.openFolder('/r/docs'));
  await page.locator('#workspace-git').click();
  await expect(names(page)).toHaveText(['Plan: five minutes', 'Rename the guide', 'Start']);
  await expect(files(page)).toHaveCount(0);
  await expect(title(page)).toHaveText('plan.md');
});

test('the tab goes with the folder', async ({ page, app }) => {
  void app;
  await project(page);
  await page.locator('#workspace-close').click();
  await expect(page.locator('.git-history')).toHaveCount(0);
});

test('in a narrow window one half stands above the other, in every language, light and dark', async ({ page, app }) => {
  void app;
  await project(page);
  await page.setViewportSize({ width: 700, height: 760 });
  await expect(page.locator('.git-history')).toHaveClass(/narrow/);
  const [left, right] = [await page.locator('.git-left').boundingBox(), await page.locator('.git-right').boundingBox()];
  expect(right.y).toBeGreaterThanOrEqual(left.y + left.height - 1);
  for (const [language, text] of [['zh-Hans', '还没提交的改动'], ['es', 'Cambios sin confirmar'], ['en', 'Uncommitted changes']]) {
    await page.evaluate((value) => window.docdazi.workbench.prefs.update({ language: value }), language);
    await expect(names(page).first()).toHaveText(text);
    for (const theme of ['light', 'dark']) {
      await page.evaluate((value) => window.docdazi.workbench.prefs.update({ theme: value }), theme);
      const wide = await page.evaluate(() => { const root = document.querySelector('.git-history'); return [...root.querySelectorAll('.git-top, .git-head, .git-row, .git-list')].filter((node) => node.scrollWidth > node.clientWidth + 1).map((node) => node.className); });
      expect(wide).toEqual([]);
    }
  }
});

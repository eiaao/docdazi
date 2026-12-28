import { test, expect, mod } from './fixtures.js';

const tree = (page) => page.locator('#workspace-tree .tree-row');
const matches = (page) => page.locator('#file-matches .tree-row');
const menu = (page) => page.locator('#workspace-filter-menu');
const funnel = (page) => page.locator('#workspace-filter');
const bar = (page) => page.locator('#filter-bar');
const choice = (page, name) => menu(page).getByRole('menuitemcheckbox', { name });
const project = ['readme.md', 'docs/plan.md', 'docs/guide.md', 'docs/notes/plan-b.md', 'data/sales.csv', 'src/app.js', 'src/app.test.js', 'manual.pdf'];

async function open(app, page, files = project, folder = '/ws') {
  for (const path of files) await app.write(`${folder}/${path}`, `text of ${path}`);
  await page.evaluate((path) => window.docdazi.workbench.openFolder(path), folder);
  await expect(tree(page).first()).toBeVisible();
}

const prefs = (page) => page.evaluate(async () => (await window.docdazi.platform.invoke('get_prefs')).values);
const calls = (page, name) => page.evaluate((cmd) => window.docdazi.platform.state.calls.filter((call) => call.cmd === cmd).length, name);

test.describe('the search box', () => {
  test('takes words in any order and wildcards, marks what matched, and says how many', async ({ app, page }) => {
    await open(app, page);
    const box = page.locator('#file-search');
    await box.fill('plan docs');
    await expect(matches(page)).toHaveText(['plan.mddocs', 'plan-b.mddocs/notes'].reverse());
    await expect(matches(page).last().locator('mark')).toHaveText(['plan', 'docs']);
    await expect(page.locator('#search-note')).toHaveText('2 files found');
    await box.fill('g*de');
    await expect(matches(page)).toHaveText(['guide.mddocs']);
    await expect(matches(page).locator('mark')).toHaveText(['guide']);
    await expect(page.locator('#search-note')).toHaveText('1 file found');
    await page.keyboard.press('Escape');
    await expect(page.locator('#search-note')).toBeHidden();
  });

  test('takes an expression with the switch on; one that is unfinished is said, not reported', async ({ app, page }) => {
    await open(app, page);
    const box = page.locator('#file-search');
    const regex = page.locator('#file-search-regex');
    await box.fill('^docs/.*n');
    await expect(page.locator('#file-matches')).toHaveText('Nothing matches.');
    await expect(regex).toHaveAttribute('aria-pressed', 'false');
    await regex.click();
    await expect(matches(page)).toHaveText(['plan-b.mddocs/notes', 'plan.mddocs']);
    await box.fill('^docs/(');
    await expect(page.locator('#search-note')).toHaveText('The expression is not finished, or not valid.');
    await expect(page.locator('#file-matches')).toHaveText('');
    expect(await page.evaluate(() => window.docdazi.workbench.message)).toBeNull();
    await box.fill('^docs/(g|x)');
    await expect(matches(page)).toHaveText(['guide.mddocs']);
    await expect(page.locator('#search-note')).toHaveText('1 file found');
  });

  test('Enter opens the first match of what is typed, also before the answer is there', async ({ app, page }) => {
    await open(app, page);
    await page.locator('#file-search').fill('guide');
    await expect(matches(page)).toHaveCount(1);
    await page.evaluate(() => window.docdazi.platform.hold('find_files'));
    await page.locator('#file-search').fill('readme');
    await page.keyboard.press('Enter');
    await page.evaluate(() => window.docdazi.platform.resume('find_files'));
    await expect(page.locator('.p-doc-title')).toHaveText('readme');
  });
});

test.describe('the funnel', () => {
  test('filters by types and extensions with counts, stays open meanwhile, and the bar ends it', async ({ app, page }) => {
    await open(app, page);
    await expect(bar(page)).toHaveCount(0);
    await funnel(page).click();
    await expect(choice(page, 'Documents')).toHaveText('Documents4');
    await expect(choice(page, 'Code')).toHaveText('Code2');
    await expect(choice(page, 'Sound and Video')).toHaveText('Sound and Video0');
    await choice(page, 'Tables').click();
    await expect(tree(page)).toHaveText(['data', 'sales.csv']);
    await choice(page, 'PDF').click();
    await expect(tree(page)).toHaveText(['data', 'sales.csv', 'manual.pdf']);
    await menu(page).getByRole('menuitem', { name: 'By Extension' }).click();
    await expect(choice(page, '.md')).toHaveText('.md4');
    await choice(page, '.js').click();
    await expect(tree(page)).toHaveText(['data', 'sales.csv', 'src', 'app.js', 'app.test.js', 'manual.pdf']);
    await expect(bar(page)).toContainText('Showing: Tables, PDF, .js · 4 / 8');
    await expect(funnel(page)).toHaveClass(/active/);
    await page.keyboard.press('Escape');
    await expect(menu(page)).toBeHidden();

    await page.locator('#file-search').fill('a');
    await expect(matches(page)).toHaveText(['sales.csvdata', 'app.jssrc', 'app.test.jssrc', 'manual.pdf']);
    await expect(page.locator('#search-note')).toHaveText('4 files found · only among the filtered files');
    await page.locator('#file-search').fill('readme');
    await expect(page.locator('#file-matches')).toHaveText('Nothing matches among the filtered files.');
    await page.keyboard.press('Escape');

    await page.locator('#filter-end').click();
    await expect(bar(page)).toHaveCount(0);
    await expect(tree(page)).toHaveCount(11);
    await expect(funnel(page)).not.toHaveClass(/active/);
    expect(await calls(page, 'scan_folder')).toBe(1);
  });

  test('a filter is written with a count of what fits, saved, used, changed and deleted', async ({ app, page }) => {
    await open(app, page);
    await funnel(page).click();
    await menu(page).getByRole('menuitem', { name: 'New Filter…' }).click();
    const [name, rule, fits, save] = [page.locator('#filter-name'), page.locator('#filter-rule'), page.locator('#filter-fits'), menu(page).getByRole('button', { name: 'Save and Use' })];
    await expect(name).toBeFocused();
    await expect(fits).toHaveText('Shows 8 of 8 files');
    await rule.fill('docs/**/*.md，！docs/notes/');
    await expect(fits).toHaveText('Shows 2 of 8 files');
    await expect(save).toBeDisabled();
    await name.fill(' Real docs ');
    await expect(save).toBeEnabled();
    await menu(page).getByRole('button', { name: 'Use a regular expression' }).click();
    await rule.fill('^docs/(');
    await expect(fits).toHaveText('The expression is not finished, or not valid.');
    await expect(save).toBeDisabled();
    await page.keyboard.press('Enter');
    expect((await prefs(page)).savedFilters ?? []).toEqual([]);
    await rule.fill('^docs/[^/]*$');
    await expect(fits).toHaveText('Shows 2 of 8 files');
    await page.keyboard.press('Enter');
    await expect(bar(page)).toContainText('Showing: Real docs · 2 / 8');
    await expect(tree(page)).toHaveText(['docs', 'guide', 'plan']);
    await expect(choice(page, 'Real docs')).toHaveAttribute('aria-checked', 'true');

    // Something on top makes it the folder's own, which can be kept under a name of its own.
    await choice(page, 'Code').click();
    await expect(choice(page, 'Real docs')).toHaveAttribute('aria-checked', 'false');
    await expect(bar(page)).toContainText('Code · ^docs/[^/]*$ · 0 / 8');
    await expect(page.locator('#workspace-tree')).toHaveText('No file fits this filter.');
    await menu(page).getByRole('menuitem', { name: 'Keep the Present Filter…' }).click();
    await name.fill('Real docs');
    await expect(fits).toHaveText('There is a filter with that name already.');
    await expect(save).toBeDisabled();
    await page.keyboard.press('Escape');
    await expect(menu(page)).toBeVisible();

    await choice(page, 'Real docs').click();
    await menu(page).getByRole('button', { name: 'Change Real docs' }).click();
    await name.fill('Notes');
    await rule.fill('^docs/notes/');
    await expect(fits).toHaveText('Shows 1 of 8 files');
    await save.click();
    await expect(bar(page)).toContainText('Showing: Notes · 1 / 8');
    await menu(page).getByRole('button', { name: 'Delete Notes' }).click();
    await expect(choice(page, 'Notes')).toHaveCount(0);
    await expect(bar(page)).toContainText('^docs/notes/ · 1 / 8');
    expect((await prefs(page)).savedFilters).toEqual([]);
  });

  test('a folder is left out from its menu, and brought back from the funnel', async ({ app, page }) => {
    await open(app, page);
    await tree(page).filter({ hasText: 'docs' }).click({ button: 'right' });
    await page.locator('#context-menu').getByRole('menuitem', { name: 'Do Not Show This Folder' }).click();
    await expect(tree(page)).toHaveText(['data', 'sales.csv', 'src', 'app.js', 'app.test.js', 'manual.pdf', 'readme']);
    await expect(bar(page)).toContainText('without docs · 5 / 8');
    await funnel(page).click();
    await menu(page).getByRole('menuitem', { name: 'docs' }).click();
    await expect(tree(page)).toHaveCount(11);
    await expect(bar(page)).toHaveCount(0);
    // The working folder itself is not one of them.
    await page.keyboard.press('Escape');
    await page.locator('#workspace-head').click({ button: 'right', position: { x: 30, y: 15 } });
    await expect(page.locator('#context-menu').getByRole('menuitem', { name: 'Do Not Show This Folder' })).toHaveCount(0);
  });

  test('everything is reached with the keys', async ({ app, page }) => {
    await open(app, page);
    await funnel(page).focus();
    await page.keyboard.press('Enter');
    await expect(menu(page)).toBeVisible();
    await page.keyboard.press('ArrowDown');
    await expect(menu(page).getByRole('menuitem', { name: 'New Filter…' })).toBeFocused();
    await page.keyboard.press('ArrowDown');
    await page.keyboard.press('ArrowDown');
    await expect(choice(page, 'Tables')).toBeFocused();
    await page.keyboard.press('Space');
    await expect(tree(page)).toHaveText(['data', 'sales.csv']);
    await expect(choice(page, 'Tables')).toBeFocused();
    for (let i = 0; i < 4; i++) await page.keyboard.press('ArrowUp');
    // From the first round to the last.
    await expect(menu(page).getByRole('menuitemcheckbox', { name: 'Show Hidden Files' })).toBeFocused();
    await page.keyboard.press('Escape');
    await expect(funnel(page)).toBeFocused();
  });
});

test('the filter stays on while files change on disk, works with the listing itself, and the list of changes is not filtered', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': ['1', '1 more'], '/w/b.csv': ['1', '2'], '/w/.hidden.csv': ['1', '1'] });
  await expect(tree(page)).toHaveText(['a', 'b.csv']);
  await funnel(page).click();
  await choice(page, 'Tables').click();
  await expect(tree(page)).toHaveText(['b.csv']);
  await expect(page.locator('#changes .change-row')).toHaveCount(2);
  await menu(page).getByRole('menuitemcheckbox', { name: 'Show Hidden Files' }).click();
  await expect(tree(page)).toHaveText(['.hidden.csv', 'b.csv']);
  await expect(bar(page)).toContainText('2 / 3');
  await page.evaluate(() => { window.docdazi.platform.externalWrite('/w/c.csv', 'x'); window.docdazi.platform.externalWrite('/w/d.md', 'x'); window.docdazi.platform.folderChanged(); });
  await expect(tree(page)).toHaveText(['.hidden.csv', 'b.csv', 'c.csv']);
  await expect(bar(page)).toContainText('3 / 5');

  // Quick open and the search follow; what is open and what is opened otherwise does not care.
  await page.keyboard.press(`${mod}+Alt+p`);
  await page.keyboard.type('d.md');
  await expect(page.locator('[data-picker="files"] .picker-empty')).toHaveText('Nothing matches among the filtered files.');
  await page.keyboard.press('Escape');
  await app.open('/w/d.md');
  await expect(page.locator('.p-doc')).toHaveText('x');
});

test('a very narrow sidebar holds the bar, the note and the menu', async ({ app, page }) => {
  await open(app, page);
  await page.evaluate(() => window.docdazi.workbench.prefs.update({ sidebarWidth: 172, folderFilters: { '/ws': { types: ['documents', 'tables', 'code'], extensions: ['pdf'], rule: '!*.test.*, !a-long-rule-without-an-end', regex: false, hidden: ['docs/notes'] } } }));
  await page.locator('#file-search').fill('a');
  await expect(matches(page).first()).toBeVisible();
  const wide = await page.locator('#sidebar').evaluate((side) => {
    const edge = side.getBoundingClientRect().right;
    return [...side.querySelectorAll('.search-box button, #search-note, #filter-bar, #filter-end, #workspace-head button')].filter((node) => node.getBoundingClientRect().right > edge).map((node) => node.id);
  });
  expect(wide).toEqual([]);
  // However long the rule, the numbers can be read.
  const count = await page.locator('#filter-bar .count').boundingBox();
  const around = await bar(page).boundingBox();
  expect(count.y + count.height).toBeLessThanOrEqual(around.y + around.height);
  await expect(bar(page)).toContainText('6 / 8');
  await funnel(page).click();
  await menu(page).getByRole('menuitem', { name: 'New Filter…' }).click();
  const [rule, regex] = [await page.locator('#filter-rule').boundingBox(), await page.locator('#filter-rule-regex').boundingBox()];
  expect(Math.abs(rule.y + rule.height / 2 - regex.y - regex.height / 2)).toBeLessThan(2);
  const box = await menu(page).boundingBox();
  expect(box.x + box.width).toBeLessThanOrEqual(1280);
  expect(box.y + box.height).toBeLessThanOrEqual(800);
});

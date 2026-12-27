import { test, expect, mod } from './fixtures.js';

const prefs = (page) => page.evaluate(async () => (await window.docdazi.platform.invoke('get_prefs')).values);
const tree = (page) => page.locator('#workspace-tree .tree-row');

async function openFolder(app, page, files, folder = '/ws') {
  for (const [path, text] of Object.entries(files)) await app.write(path, text);
  await page.evaluate((path) => window.docdazi.workbench.openFolder(path), folder);
}

async function dragBy(page, locator, dx) {
  const box = await locator.boundingBox();
  const [x, y] = [box.x + box.width / 2, box.y + 300];
  await page.mouse.move(x, y);
  await page.mouse.down();
  await page.mouse.move(x + dx, y, { steps: 4 });
  await page.mouse.up();
}

test('2.1 the app speaks Simplified Chinese when it is chosen', async ({ app, page }) => {
  await page.keyboard.press(`${mod}+,`);
  await page.locator('#settings button[value="zh-Hans"]').click();
  await expect(page.locator('#settings h2')).toHaveText('偏好设置');
  await expect(page.locator('html')).toHaveAttribute('lang', 'zh-Hans');
  await expect(page.locator('.p-doc h1')).toHaveText('欢迎使用文档搭子');
  await expect(page.locator('.p-stat-words')).toHaveText(/^\d+ 字$/);
  expect(app.errors).toEqual([]);
});

test.describe('2.2 sidebar', () => {
  test('its width is dragged and remembered, and a double-click brings the default back', async ({ app, page }) => {
    const width = async () => Math.round((await page.locator('#sidebar').boundingBox()).width);
    expect(await width()).toBe(262);
    await dragBy(page, page.locator('#sidebar-divider'), 100);
    expect(await width()).toBe(362);
    expect((await prefs(page)).sidebarWidth).toBe(362);
    // A small window narrows it without changing what was chosen.
    await page.setViewportSize({ width: 600, height: 800 });
    await expect.poll(width).toBe(300);
    expect((await prefs(page)).sidebarWidth).toBe(362);
    await page.setViewportSize({ width: 1280, height: 800 });
    await expect.poll(width).toBe(362);
    await dragBy(page, page.locator('#sidebar-divider'), -340);
    await expect.poll(width).toBe(172);
    // Every button is still there at the narrowest.
    for (const id of ['new-button', 'open-more', 'sidebar-settings']) {
      const box = await page.locator(`#${id}`).boundingBox();
      expect(box.x + box.width).toBeLessThanOrEqual(172);
    }
    await page.locator('#sidebar-divider').dblclick({ position: { x: 5, y: 300 } });
    await expect.poll(width).toBe(262);
    expect(app.errors).toEqual([]);
  });

  test('a new note and one named Open menu at the top, Settings at the bottom', async ({ app, page }) => {
    await expect(page.locator('.sidebar-head button:visible')).toHaveCount(2);
    await expect(page.locator('#open-more')).toHaveText('Open');
    const [sidebar, settings] = [await page.locator('#sidebar').boundingBox(), await page.locator('#sidebar-settings').boundingBox()];
    expect(sidebar.y + sidebar.height - settings.y - settings.height).toBeLessThan(8);
    await page.locator('#sidebar-settings').click();
    await expect(page.locator('#settings')).toBeVisible();
    await page.keyboard.press('Escape');
    // The note leaves the document in front open.
    await app.open('/docs/mine.md', '# Mine');
    const tabs = page.locator('.p-tabs .tab');
    const before = await tabs.count();
    await page.locator('#new-button').click();
    await expect(tabs).toHaveCount(before + 1);
    expect(app.errors).toEqual([]);
  });

  test('the menu opens files, folders and recent folders', async ({ app, page }) => {
    await openFolder(app, page, { '/a/docs/one.md': '1', '/b/docs/two.md': '2' }, '/a/docs');
    await page.evaluate(() => window.docdazi.workbench.openFolder('/b/docs'));
    await page.locator('#open-more').click();
    const menu = page.locator('#open-more-menu');
    await expect(menu.locator('.recent-folder')).toHaveText(['docs — /b', 'docs — /a']);
    await menu.locator('.recent-folder').nth(1).click();
    await expect(menu).toBeHidden();
    await expect(tree(page)).toHaveText(['one']);
    await page.locator('#open-more').click();
    await menu.getByText('Clear Recent Folders').click();
    await page.locator('#open-more').click();
    await expect(menu.locator('.recent-folder')).toHaveCount(0);
    // The button closes its own menu.
    await page.locator('#open-more').click();
    await expect(menu).toBeHidden();
  });
});

test('folders open in a new window from the Open menu, the tree and the recent folders; this window stays as it is', async ({ app, page }) => {
  await openFolder(app, page, { '/r/old/o.md': 'o' }, '/r/old');
  await openFolder(app, page, { '/ws/sub/a.md': 'a', '/ws/one.md': '1', '/other/b.md': 'b' });
  await app.open('/ws/one.md');
  await page.evaluate(() => {
    const { platform } = window.docdazi;
    window.opened = [];
    platform.core.openWindow = ({ session }) => window.opened.push(session.workspace);
    window.picked = null;
    platform.folderDialog = async () => window.picked;
  });
  const opened = () => page.evaluate(() => window.opened);
  const pick = async (path) => {
    await page.evaluate((folder) => { window.picked = folder; }, path);
    await page.locator('#open-more').click();
    await page.getByRole('menuitem', { name: 'Open Folder in New Window…' }).click();
  };
  const inNewWindow = page.locator('#context-menu').getByRole('menuitem', { name: 'Open in New Window' });

  await pick(null);
  await pick('/other');
  await expect.poll(opened).toEqual(['/other']);
  await tree(page).filter({ hasText: 'sub' }).click({ button: 'right' });
  await inNewWindow.click();
  await expect.poll(opened).toEqual(['/other', '/ws/sub']);
  await page.locator('#open-more').click();
  await page.locator('#open-more-menu .recent-folder', { hasText: 'old' }).click({ button: 'right' });
  await expect(page.locator('#open-more-menu')).toBeHidden();
  await inNewWindow.click();
  await expect.poll(opened).toEqual(['/other', '/ws/sub', '/r/old']);
  await expect(tree(page)).toHaveText(['sub', 'a', 'one']);
  await expect(page.locator('.p-doc-title')).toHaveText('one');

  await page.keyboard.press(`${mod}+t`);
  const recent = page.locator('.p-empty .empty-folder', { hasText: 'old' });
  await recent.click({ button: 'right' });
  await inNewWindow.click();
  await expect.poll(opened).toEqual(['/other', '/ws/sub', '/r/old', '/r/old']);
  await recent.click({ button: 'right' });
  await page.locator('#context-menu').getByRole('menuitem', { name: 'Remove from List' }).click();
  await expect(recent).toHaveCount(0);
  expect(app.errors).toEqual([]);
});

test('2.3 typing finds files by name or path; Enter opens the first, Escape brings the tree back as it was', async ({ app, page }) => {
  await openFolder(app, page, { '/ws/docs/guide/setup.md': 'setup', '/ws/docs/readme.md': 'docs', '/ws/readme.md': 'root', '/ws/zeta.md': 'z' });
  await tree(page).filter({ hasText: 'guide' }).click();
  await expect(tree(page)).toHaveText(['docs', 'guide', 'setup', 'readme', 'readme', 'zeta']);
  await page.locator('#file-search').fill('guide/set');
  await expect(page.locator('#file-matches .tree-row')).toHaveText(['setup.mddocs/guide']);
  await page.keyboard.press('Enter');
  await expect(page.locator('.p-doc-title')).toHaveText('setup');
  await page.locator('#file-search').fill('nothing');
  await expect(page.locator('#file-matches')).toHaveText('Nothing matches.');
  await page.keyboard.press('Escape');
  await expect(page.locator('#file-search')).toHaveValue('');
  await expect(page.locator('#file-matches')).toHaveCount(0);
  await expect(tree(page)).toHaveText(['docs', 'guide', 'setup', 'readme', 'readme', 'zeta']);
});

test.describe('2.4 file tree', () => {
  test('shows supported or all files, hidden ones or not, and opens each the way it can', async ({ app, page }) => {
    await openFolder(app, page, { '/ws/one.md': '1', '/ws/report.odt': '', '/ws/setup.exe': '', '/ws/build/out.md': 'x', '/ws/.env': 'A=1' });
    await expect(tree(page)).toHaveText(['one']);
    await page.locator('#workspace-filter').click();
    await page.getByRole('menuitemradio', { name: 'All Files' }).click();
    // Generated folders start closed.
    await expect(tree(page)).toHaveText(['build', 'one', 'report.odt', 'setup.exe']);
    await page.locator('#workspace-filter').click();
    await page.getByRole('menuitemcheckbox', { name: 'Show Hidden Files' }).click();
    await expect(tree(page)).toHaveText(['build', '.env', 'one', 'report.odt', 'setup.exe']);
    expect(await prefs(page)).toMatchObject({ allFiles: true, showHidden: true });
    await tree(page).filter({ hasText: 'report.odt' }).click();
    await tree(page).filter({ hasText: 'setup.exe' }).click();
    const opened = await page.evaluate(() => window.docdazi.platform.state.calls.filter(({ cmd }) => /open_with|reveal/.test(cmd)).map(({ cmd, args }) => [cmd, args.path]));
    expect(opened).toEqual([['open_with_system', '/ws/report.odt'], ['reveal_in_folder', '/ws/setup.exe']]);
    await expect(page.locator('.p-doc-title')).toHaveText('Welcome');
  });

  test('a folder with thousands of files draws only those on screen and scrolls to the last', async ({ app, page }) => {
    await page.evaluate(() => { for (let i = 0; i < 6000; i++) window.docdazi.platform.writeFile(`/big/file ${i}.md`, 'x'); });
    await page.evaluate(() => window.docdazi.workbench.openFolder('/big'));
    await expect(tree(page).first()).toHaveText('file 0');
    expect(await tree(page).count()).toBeLessThan(60);
    await page.locator('#workspace-tree').evaluate((node) => { node.scrollTop = node.scrollHeight; });
    await expect(tree(page).last()).toHaveText('file 5999');
    await tree(page).last().click();
    await expect(page.locator('.p-doc-title')).toHaveText('file 5999');
    expect(app.errors).toEqual([]);
  });

  test('the folders around the open document are open', async ({ app, page }) => {
    await openFolder(app, page, { '/ws/a/b/c/deep.md': 'deep', '/ws/a/other.md': 'o' });
    await expect(tree(page)).toHaveText(['a', 'b', 'other']);
    await app.open('/ws/a/b/c/deep.md');
    await expect(tree(page)).toHaveText(['a', 'b', 'c', 'deep', 'other']);
    // Closed by hand, they stay closed.
    await tree(page).filter({ hasText: /^\s*b\s*$/ }).click();
    await expect(tree(page)).toHaveText(['a', 'b', 'other']);
  });
});

test('2.5 the star button is gone', async ({ page }) => {
  await expect(page.locator('.p-star-button')).toHaveCount(0);
});

test('2.6 files show their Git state, and folders that something changed inside', async ({ app, page }) => {
  await page.evaluate(() => {
    window.docdazi.platform.state.gitStatus = { entries: { 'sub/changed.md': 'modified', 'new.md': 'untracked', 'drafts/': 'ignored' }, dirtyFolders: ['sub'] };
  });
  await openFolder(app, page, { '/ws/sub/changed.md': '1', '/ws/drafts/x.md': '2', '/ws/new.md': '3', '/ws/same.md': '4' });
  const row = (name) => tree(page).filter({ has: page.locator('.name', { hasText: new RegExp(`^${name}$`) }) });
  await expect(row('changed').locator('.git-letter')).toHaveText('M');
  await expect(row('new').locator('.git-letter')).toHaveText('U');
  await expect(row('sub').locator('.git-dot')).toBeVisible();
  await expect(row('drafts')).toHaveAttribute('data-git', 'ignored');
  await expect(row('x')).toHaveAttribute('data-git', 'ignored');
  await expect(row('drafts').locator('.git-dot')).toHaveCount(0);
  await expect(row('same').locator('.git-letter')).toHaveCount(0);
});

test('files ignored by Git can be left out of the tree and its searches; outside a repository, or in an ignored folder, the option is off', async ({ app, page }) => {
  await page.evaluate(() => {
    window.docdazi.platform.state.gitStatus = { entries: { 'drafts/': 'ignored', 'sub/b.md': 'ignored' }, dirtyFolders: [] };
  });
  await openFolder(app, page, { '/ws/drafts/x.md': 'needle', '/ws/sub/a.md': 'needle', '/ws/sub/b.md': 'needle', '/ws/same.md': 'needle', '/plain/only.md': '1' });
  const option = page.getByRole('menuitemcheckbox', { name: 'Hide Files Ignored by Git' });
  const all = ['drafts', 'x', 'sub', 'a', 'b', 'same'];
  await expect(tree(page)).toHaveText(all);
  await page.locator('#workspace-filter').click();
  await expect(option).toHaveAttribute('aria-checked', 'false');
  await option.click();
  await expect(tree(page)).toHaveText(['sub', 'a', 'same']);
  expect(await prefs(page)).toMatchObject({ hideIgnored: true });
  await expect(page.locator('#workspace-filter')).toHaveClass(/active/);
  await page.locator('#file-search').fill('.md');
  await expect(page.locator('#file-matches .tree-row')).toHaveText(['a.mdsub', 'same.md']);
  await page.keyboard.press('Escape');
  await page.keyboard.press(`${mod}+Alt+Shift+f`);
  await page.keyboard.type('needle');
  await expect.poll(() => page.evaluate(() => window.docdazi.platform.state.calls.findLast(({ cmd }) => cmd === 'search_files')?.args.files)).toEqual(['/ws/sub/a.md', '/ws/same.md']);
  await page.keyboard.press('Escape');
  await page.locator('#workspace-filter').click();
  await option.click();
  await expect(tree(page)).toHaveText(all);

  await page.evaluate(() => { window.docdazi.platform.state.gitStatus = null; return window.docdazi.workbench.openFolder('/plain'); });
  await expect(tree(page)).toHaveText(['only']);
  await page.locator('#workspace-filter').click();
  await expect(option).toBeDisabled();
  await page.keyboard.press('Escape');

  await page.evaluate(() => {
    window.docdazi.platform.state.gitStatus = { entries: { '': 'ignored' }, dirtyFolders: [] };
    return window.docdazi.workbench.prefs.update({ hideIgnored: true }).then(() => window.docdazi.workbench.openFolder('/ws/drafts'));
  });
  await expect(tree(page)).toHaveText(['x']);
  await expect(page.locator('#workspace-filter')).not.toHaveClass(/active/);
  await page.locator('#workspace-filter').click();
  await expect(option).toBeDisabled();
  expect(app.errors).toEqual([]);
});

test('2.7 an empty tab offers recent folders and files; a folder comes back with its tabs', async ({ app, page }) => {
  await openFolder(app, page, { '/p/alpha/one.md': 'one', '/p/alpha/two.md': 'two', '/p/beta/b.md': 'b' }, '/p/alpha');
  await app.open('/p/alpha/one.md');
  await app.open('/p/alpha/two.md', undefined, { newTab: true });
  await page.evaluate(() => window.docdazi.workbench.openFolder('/p/beta'));
  const folders = page.locator('.p-empty .empty-folder');
  await expect(folders).toHaveText(['alpha/p']);
  await expect(page.locator('.p-empty button.empty-row .name')).toHaveText(['two.md', 'one.md']);
  await expect(page.locator('.p-outline')).toHaveCount(0);
  await folders.click();
  await expect(page.locator('.p-tabs .tab-title')).toHaveText(['one', 'two']);
  await expect(page.locator('.p-doc-title')).toHaveText('two');
  await expect(page.locator('.p-doc')).toHaveText('two');

  await page.keyboard.press(`${mod}+t`);
  await expect(folders).toHaveText(['beta/p']);
  // Nothing to edit in an empty tab.
  await page.keyboard.press(`${mod}+3`);
  await expect(page.locator('.p-empty')).toBeVisible();
  await expect(page.locator('.p-modes')).toBeHidden();
  await page.locator('.p-empty .empty-row .icon-button').click();
  await expect(folders).toHaveCount(0);
});

test.describe('2.9 marks of what changed', () => {
  const marks = (page) => page.locator('.git-mark').evaluateAll((nodes) => nodes.map((node) => {
    const { top, bottom } = node.getBoundingClientRect();
    return { kind: node.className.replace('git-mark git-mark-', ''), top, bottom };
  }));
  const box = (locator) => locator.evaluate((node) => { const { left, top, bottom } = node.getBoundingClientRect(); return { left, top, bottom }; });

  test('the page is marked by block, the source by line, and the switch turns both off', async ({ app, page }) => {
    await app.changed('/docs', { '/docs/a.md': ['# Title\n\nfirst\n2nd\n\ngone\n\nkept\n', '# Title\n\nfirst\nsecond\n\nkept\n\nnew\n'] });
    await app.open('/docs/a.md');
    await expect(page.locator('.git-mark')).toHaveCount(2);
    const paragraphs = page.locator('.p-doc p');
    const [changed, kept, added] = await Promise.all([0, 1, 2].map((i) => box(paragraphs.nth(i))));
    const drawn = await marks(page);
    expect(drawn.map((mark) => mark.kind)).toEqual(['modified', 'added']);
    expect(drawn[0].top).toBeCloseTo(changed.top, 0);
    expect(drawn[0].bottom).toBeCloseTo(changed.bottom, 0);
    // What was taken out has a line of its own, before what comes next.
    const gone = await box(page.locator('.p-doc .gone'));
    expect(gone.top).toBeGreaterThanOrEqual(changed.bottom);
    expect(gone.bottom).toBeLessThanOrEqual(kept.top);
    expect(drawn[1].top).toBeCloseTo(added.top, 0);
    expect((await page.locator('.git-mark').first().boundingBox()).x).toBeCloseTo(changed.left - 9, 0);

    await page.keyboard.press(`${mod}+3`);
    await expect(page.locator('.cm-line.git-modified')).toHaveText('second');
    await expect(page.locator('.cm-line.git-deleted')).toHaveText('kept');
    await expect(page.locator('.cm-line.git-added')).toHaveText('new');
    // Typing above moves the marks along until the next comparison.
    await page.locator('.cm-content').click();
    await page.keyboard.press('Control+Home');
    await page.keyboard.type('intro');
    await page.keyboard.press('Enter');
    await expect(page.locator('.cm-line.git-modified')).toHaveText('second');

    const toggle = page.locator('.p-git-toggle');
    await expect(toggle).toHaveAttribute('aria-pressed', 'true');
    await toggle.click();
    await expect(page.locator('.cm-line.git-modified, .cm-line.git-added, .cm-line.git-deleted')).toHaveCount(0);
    await expect(toggle).toBeVisible();
    await page.keyboard.press(`${mod}+1`);
    await expect(page.locator('.git-mark')).toHaveCount(0);
  });

  test('marks stay beside their blocks when the page is laid out anew', async ({ app, page }) => {
    const long = 'long text to wrap '.repeat(60);
    await app.changed('/docs', { '/docs/a.md': [`${long}\n\naim\n`, `${long}\n\ntarget\n`] });
    await app.open('/docs/a.md');
    await expect(page.locator('.git-mark')).toHaveCount(1);
    const aligned = async () => Math.abs((await marks(page))[0].top - (await box(page.locator('.p-doc p').nth(1))).top);
    expect(await aligned()).toBeLessThan(1);
    await page.setViewportSize({ width: 800, height: 700 });
    await expect.poll(aligned).toBeLessThan(1);
    await page.locator('.p-zoom-in').click();
    await expect.poll(aligned).toBeLessThan(1);
  });

  test('plain text and code are marked by line', async ({ app, page }) => {
    await app.changed('/docs', { '/docs/a.txt': ['one\n2\nthree\nfour\n', 'one\ntwo\nthree\n'], '/docs/a.js': ['let a;\nlet c;\n', 'let a;\nlet b;\n'] });
    await page.evaluate(() => window.docdazi.workbench.openPath('/docs/a.txt'));
    await expect(page.locator('.git-mark')).toHaveCount(1);
    await expect(page.locator('.p-doc .gone')).toHaveCount(1);
    const [line] = await marks(page);
    const [plain, gone] = await Promise.all([box(page.locator('.p-doc .plain')), box(page.locator('.p-doc .gone'))]);
    const height = (gone.top - plain.top) / 3;
    expect(line.top - plain.top).toBeGreaterThan(height * 0.8);
    expect(line.bottom - plain.top).toBeLessThan(height * 2.2);
    await page.evaluate(() => window.docdazi.workbench.openPath('/docs/a.js'));
    await expect(page.locator('.codeblock')).toBeVisible();
    await expect(page.locator('.p-git-toggle')).toBeVisible();
    await expect(page.locator('.git-mark-modified')).toHaveCount(1);
    await expect(page.locator('.change-lines-modified')).toHaveCount(1);
  });
});

test.describe('2.10 outline', () => {
  test('sits right of the text, with a switch every pane shares', async ({ app, page }) => {
    await app.open('/docs/a.md', '# One\n\ntext\n\n## Two\n');
    const outline = page.locator('.p-outline');
    const right = async (locator) => { const b = await locator.boundingBox(); return b.x + b.width; };
    expect(Math.round((await outline.boundingBox()).width)).toBe(260);
    expect((await outline.boundingBox()).x).toBeGreaterThanOrEqual(await right(page.locator('.p-reader')));
    await expect(page.locator('.p-outline-filter')).toHaveCount(0);
    await page.locator('.p-outline-search').click();
    await page.locator('.p-outline-filter').fill('tw');
    await expect(outline.locator('.outline-row')).toHaveText(['Two']);

    await page.keyboard.press(`${mod}+3`);
    await expect(outline).toHaveCount(0);
    await expect(page.locator('.p-outline-button')).toBeHidden();
    await page.keyboard.press(`${mod}+4`);
    await expect(outline).toBeVisible();
    // Out of the way in focus mode and in a narrow pane; the switch stays on.
    await page.keyboard.press(`${mod}+Shift+F`);
    await expect(outline).toHaveCount(0);
    await page.keyboard.press(`${mod}+Shift+F`);
    await page.setViewportSize({ width: 840, height: 800 });
    await expect(outline).toHaveCount(0);
    await expect(page.locator('.p-outline-button')).toHaveAttribute('aria-pressed', 'true');
    await page.setViewportSize({ width: 1280, height: 800 });
    await expect(outline).toBeVisible();
    await page.locator('.p-outline-button').click();
    await expect(outline).toHaveCount(0);
    expect((await prefs(page)).outline).toBe(false);
  });

  test('2.11 a jump highlights the heading it went to, in every mode, also near the end', async ({ app, page }) => {
    const text = `${Array.from({ length: 12 }, (_, i) => `## Part ${i + 1}\n\n${'Words to read. '.repeat(40)}\n`).join('\n')}\n## Last\n\nend\n`;
    await app.open('/docs/a.md', text);
    const row = (name) => page.locator('.p-outline .outline-row', { hasText: name });
    const active = page.locator('.p-outline .outline-row.active');
    const settle = () => page.waitForTimeout(150);
    for (const mode of [2, 4, 1]) {
      await page.keyboard.press(`${mod}+${mode}`);
      await settle();
      await row('Part 5').click();
      await settle();
      await expect(active).toHaveText('Part 5');
    }
    await page.keyboard.press(`${mod}+4`);
    await settle();
    await row('Last').click();
    await settle();
    await expect(active).toHaveText('Last');
    // The source has gone past its end to get there.
    const { top, line } = await page.evaluate(() => {
      const { editor } = window.docdazi.view;
      return { top: editor.topLine(), line: editor.view.state.doc.lines - 4 };
    });
    expect(top).toBe(line);
    await expect(page.locator('.p-stat-progress')).toHaveText('100%');
  });
});

import { test, expect, mod } from './fixtures.js';

/** Counts the times the page's blocks are replaced from now on. */
const countDraws = (page) => page.evaluate(() => {
  window.pageDraws = 0;
  new MutationObserver(() => window.pageDraws++).observe(document.querySelector('.p-doc'), { childList: true, subtree: true });
});
const draws = (page) => page.evaluate(() => window.pageDraws);
const frames = (page) => page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));

test.describe('a page that has not changed is kept', () => {
  test('through the editor and back, and by the text size', async ({ app, page }) => {
    await app.open('/docs/kept.md', '# One\n\n<details><summary>more</summary>inside</details>\n\ntext\n');
    await page.locator('.p-doc summary').click();
    await countDraws(page);
    for (const key of ['3', '1', '4', '1']) { await page.keyboard.press(`${mod}+${key}`); await frames(page); }
    const size = await page.locator('.p-doc p').evaluate((node) => getComputedStyle(node).fontSize);
    await page.locator('.p-zoom-in').click();
    await expect.poll(() => page.locator('.p-doc p').evaluate((node) => getComputedStyle(node).fontSize)).not.toBe(size);
    expect(await draws(page)).toBe(0);
    await expect(page.locator('.p-doc details')).toHaveAttribute('open', '');
  });

  test('but is drawn again when what it shows is different', async ({ app, page }) => {
    // The picture is not there yet.
    await page.evaluate(() => { const { platform } = window.docdazi; window.found = platform.assetURL; platform.assetURL = () => { throw new Error('not-found'); }; });
    await app.open('/docs/changing.md', '# One\n\n```mermaid\ngraph TD; A-->B\n```\n\n```js\nlet a;\n```\n\n![late](late.gif)\n');
    await expect(page.locator('.p-doc .diagram svg')).toHaveCount(1, { timeout: 15000 });
    const diagram = () => page.locator('.p-doc .diagram').innerHTML().then((html) => html.replace(/m[0-9a-f-]{36}/g, ''));
    const light = await diagram();
    await page.evaluate(() => window.docdazi.workbench.prefs.update({ theme: 'dark' }));
    await expect.poll(async () => (await page.locator('.p-doc .diagram svg').count()) === 1 && (await diagram()) !== light).toBe(true);
    await page.evaluate(() => window.docdazi.workbench.prefs.update({ language: 'es' }));
    await expect(page.locator('.p-doc .copy').first()).toHaveAttribute('title', 'Copiar');
    // While the editor hides the page: the text, and an image that was missing.
    await expect(page.locator('.p-doc .image-chip')).toHaveText('late');
    await page.keyboard.press(`${mod}+3`);
    await page.evaluate(() => { const { platform } = window.docdazi; platform.assetURL = window.found; platform.writeFile('/docs/late.gif', '', { data: 'data:image/gif;base64,R0lGODlhAQABAAAAACw=' }); });
    await page.keyboard.press(`${mod}+1`);
    await expect(page.locator('.p-doc img[alt="late"]')).toHaveAttribute('src', /^data:image\/gif/);
    await page.keyboard.press(`${mod}+3`);
    await page.evaluate(() => { const { view } = window.docdazi.view.editor; view.dispatch({ changes: { from: 0, insert: 'intro\n\n' } }); });
    await page.keyboard.press(`${mod}+1`);
    await expect(page.locator('.p-doc p').first()).toHaveText('intro');
  });

  test('and never shows another tab\'s text', async ({ app, page }) => {
    await app.open('/docs/a.md', 'alpha\n');
    await app.open('/docs/b.md', 'beta\n', { newTab: true });
    await expect(page.locator('.p-doc')).toHaveText('beta');
    await page.keyboard.press(`${mod}+3`);
    await page.keyboard.press(`${mod}+PageUp`);
    await expect(page.locator('.p-doc')).toHaveText('alpha');
    await page.keyboard.press(`${mod}+PageDown`);
    await page.keyboard.press(`${mod}+1`);
    await expect(page.locator('.p-doc')).toHaveText('beta');
  });
});

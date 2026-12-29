// The caret stays where it is in the text when the file is written by something other than the editor.
import { test, expect, mod } from './fixtures.js';

const text = (words) => Array.from({ length: 10 }, (_, i) => `Paragraph ${i + 1} ${words[i + 1] ?? 'as it was'}.\n`).join('\n');
const OLD = text({}), NOW = text({ 2: 'is new', 8: 'is new', 10: 'is new' });
const at = (page) => page.evaluate(() => { const { state } = window.docdazi.workbench.view.editor; const { head } = state.selection.main; const line = state.doc.lineAt(head); return `${line.text.slice(0, head - line.from)}|`; });
const outside = (page, path, now) => page.evaluate(([p, t]) => { const { platform } = window.docdazi; platform.externalWrite(p, t); platform.folderChanged(); }, [path, now]);
const spot = 'Paragraph 5|';
const putCaret = async (page) => {
  await page.locator('.cm-line', { hasText: 'Paragraph 5 ' }).click();
  await page.keyboard.press('Home');
  for (let i = 0; i < 11; i++) await page.keyboard.press('ArrowRight');
  expect(await at(page)).toBe(spot);
};

test.beforeEach(async ({ app, page }) => {
  void app;
  await page.evaluate(() => window.docdazi.workbench.prefs.update({ language: 'en' }));
  await app.changed('/w', { '/w/a.md': [OLD, NOW] });
  await app.open('/w/a.md');
  await page.keyboard.press(`${mod}+4`);
  await expect(page.locator('.cm-content')).toBeFocused();
});

/** The real app takes a moment to write, in which the page is painted. */
const slowly = (page) => page.evaluate(() => {
  const { platform } = window.docdazi, invoke = platform.invoke.bind(platform);
  platform.invoke = async (cmd, args) => { if (/^(restore_|undo_step)/.test(cmd)) await new Promise((done) => setTimeout(done, 40)); return invoke(cmd, args); };
});
/** A caret that is moved is moved in a frame after the text came. */
const stays = async (page, wanted) => { await page.waitForTimeout(150); expect(await at(page)).toBe(wanted); };

for (const place of [2, 8, 10]) for (const by of ['Ctrl+Z', 'the button']) test(`beside the source: paragraph ${place} goes back, and that is taken back by ${by}`, async ({ app, page }) => {
  await slowly(page);
  await putCaret(page);
  await page.locator('.p-doc p', { hasText: `Paragraph ${place} ` }).hover();
  await page.locator('.p-back').click();
  await expect(page.locator('#toast span')).toHaveText('Change restored');
  await stays(page, spot);
  // It is where the caret is now that counts, not where it was before the step.
  await page.keyboard.press('ArrowRight');
  if (by === 'Ctrl+Z') await page.keyboard.press(`${mod}+z`); else await page.locator('#toast button').click();
  await expect.poll(() => app.file('/w/a.md')).toBe(NOW);
  await stays(page, 'Paragraph 5 |');
  await page.keyboard.type('typed ');
  await expect.poll(() => app.docText()).toBe(NOW.replace('Paragraph 5', 'Paragraph 5 typed'));
});

test('beside the source: all of the file goes back around the caret', async ({ app, page }) => {
  await slowly(page);
  await putCaret(page);
  await page.locator('#changes .change-row', { hasText: 'a.md' }).click({ button: 'right' });
  await page.locator('#context-menu button').click();
  await expect.poll(() => app.file('/w/a.md')).toBe(OLD);
  await stays(page, spot);
  await page.locator('#toast button').click();
  await expect.poll(() => app.file('/w/a.md')).toBe(NOW);
  await stays(page, spot);
});

for (const where of ['in the editor', 'on the page', 'in another program']) test(`another program changes the file while the focus is ${where}`, async ({ app, page }) => {
  await putCaret(page);
  if (where === 'on the page') await page.locator('.p-reader').focus();
  if (where === 'in another program') await page.evaluate(() => { document.hasFocus = () => false; });
  const now = `# New title\n\n${NOW}\nOne more.\n`;
  await outside(page, '/w/a.md', now);
  await expect.poll(() => app.docText()).toBe(now);
  await stays(page, spot);
  await page.evaluate(() => { delete document.hasFocus; });
  await page.locator('.cm-content').focus();
  await page.keyboard.type(' typed');
  await expect.poll(() => app.docText()).toBe(now.replace('Paragraph 5', 'Paragraph 5 typed'));
});

test('another program changes a file that is in a tab behind', async ({ app, page }) => {
  await putCaret(page);
  await app.open('/w/b.md', 'b\n');
  const now = `Before.\n\n${NOW}`;
  await outside(page, '/w/a.md', now);
  await app.open('/w/a.md');
  await expect.poll(() => app.docText()).toBe(now);
  await stays(page, spot);
});

test('a long file that another program changes stays at the lines that are in view', async ({ app, page }) => {
  const long = Array.from({ length: 600 }, (_, i) => `Long ${i + 1}.\n`).join('\n');
  await app.open('/w/long.md', long);
  await page.keyboard.press(`${mod}+4`);
  await expect(page.locator('.cm-content')).toBeFocused();
  await page.locator('.cm-scroller').evaluate((node) => { node.scrollTop = node.scrollHeight / 2; });
  await page.waitForTimeout(150);
  const top = () => page.evaluate(() => { const { editor } = window.docdazi.workbench.view; const { doc } = editor.view.state; return Number(/\d+/.exec(doc.sliceString(editor.topPosition()))[0]); });
  const was = await top();
  expect(was).toBeGreaterThan(200);
  await outside(page, '/w/long.md', `New.\n\nNew.\n\n${long}\nEnd.\n`);
  await expect.poll(() => app.docText()).toContain('End.');
  await page.waitForTimeout(150);
  // It begins with a whole line.
  expect(Math.abs(await top() - was)).toBeLessThan(2);
});

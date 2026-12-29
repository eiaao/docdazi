// Putting back what other programs changed: a place, a row, a whole file, and taking each step back.
import { test, expect, mod } from './fixtures.js';

const rows = (page) => page.locator('#changes .change-row').evaluateAll((nodes) => nodes.map((node) => [node.querySelector('.name').textContent, node.querySelector('.what').textContent]));
const where = (page) => page.locator('.p-changebar .where');
const title = (page) => page.locator('.p-doc-title');
const toast = (page) => page.locator('#toast span');
const back = (page) => page.locator('.p-back');
const whole = (page) => page.locator('.p-change-restore');
const undo = (page) => page.keyboard.press(`${mod}+z`);
const menu = (page) => page.locator('#context-menu button');
const outside = (page, path, text) => page.evaluate(([p, t]) => { const { platform } = window.docdazi; if (t === null) platform.externalDelete(p); else platform.externalWrite(p, t); platform.folderChanged(); }, [path, text]);
/** The files something here has written, moved or removed since the page was loaded. */
const asked = (page) => page.evaluate(() => window.docdazi.platform.state.calls.filter(({ cmd }) => /^(save_document|restore_|undo_step)/.test(cmd)).map(({ cmd, args }) => [cmd, args.path ?? args.step]));
const type = async (page, text) => { await page.locator('.cm-content').focus(); await page.keyboard.press(`${mod}+Home`); await page.keyboard.type(text); };

const OLD = '# Plan\n\nTen minutes to start.\n\n- guide\n- export\n- faster\n\nThe end is near.\n';
const NOW = '# Plan\n\nFive minutes to start.\n\n- guide\n- export\n- sign in\n\nThe end is near, or not.\n';

test.beforeEach(async ({ app, page }) => { void app; await page.evaluate(() => window.docdazi.workbench.prefs.update({ language: 'en' })); });

test('a place goes back by its button, the next one is shown, and each step can be taken back', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW], '/w/b.md': ['b\n', 'B\n'], '/w/c.md': ['same\n', 'same\n'] });
  await app.open('/w/a.md');
  await expect(where(page)).toHaveText('3 changes since you last looked');
  await expect(back(page)).toHaveCount(0);
  // Under the pointer.
  for (const language of ['es', 'zh-Hans', 'en']) {
    await page.evaluate((value) => window.docdazi.workbench.prefs.update({ language: value }), language);
    await page.locator('.p-doc li').first().hover();
    await page.locator('.p-doc li').nth(2).hover();
    const [one, all] = await Promise.all([back(page).boundingBox(), page.locator('.p-doc').boundingBox()]);
    expect(one.x + one.width, language).toBeLessThanOrEqual(all.x + all.width);
  }
  await expect(back(page)).toHaveCount(1);
  const [button, item] = await Promise.all([back(page).boundingBox(), page.locator('.p-doc li').nth(2).boundingBox()]);
  expect(Math.abs(button.y + button.height / 2 - item.y - item.height / 2)).toBeLessThan(3);
  expect(button.x).toBeGreaterThanOrEqual(item.x + item.width);
  await page.locator('.p-doc li').first().hover();
  await expect(back(page)).toHaveCount(0);
  await page.locator('.p-doc li').nth(2).hover();
  await back(page).click();
  await expect(toast(page)).toHaveText('Change restored');
  expect(await app.file('/w/a.md')).toBe(NOW.replace('sign in', 'faster'));
  await expect(where(page)).toHaveText('Change 2 of 2');
  expect(await rows(page)).toEqual([['a.md', '2 changes'], ['b.md', '1 change']]);
  // The place gone to has it as well.
  await page.mouse.move(5, 5);
  await expect(back(page)).toHaveAccessibleName('Restore change 2');
  await back(page).click();
  expect(await app.file('/w/a.md')).toBe(OLD.replace('Ten', 'Five'));
  await expect(where(page)).toHaveText('Change 1 of 1');
  await back(page).click();
  await expect(toast(page)).toHaveText('a.md: everything restored');
  await expect(title(page)).toHaveText('b');
  expect(await app.file('/w/a.md')).toBe(OLD);
  expect(await rows(page)).toEqual([['b.md', '1 change']]);

  // One after the other, the last first; each shows where it was.
  await page.locator('#toast button').click();
  await expect(title(page)).toHaveText('a');
  await expect(where(page)).toHaveText('Change 1 of 1');
  expect(await app.file('/w/a.md')).toBe(OLD.replace('Ten', 'Five'));
  await undo(page);
  await expect(where(page)).toHaveText('Change 2 of 2');
  await undo(page);
  await expect(where(page)).toHaveText('Change 2 of 3');
  expect(await app.file('/w/a.md')).toBe(NOW);
  expect(await rows(page)).toEqual([['a.md', '3 changes'], ['b.md', '1 change']]);
  await expect(page.locator('#toast')).toBeHidden();
  await undo(page);
  expect(await app.file('/w/a.md')).toBe(NOW);
  // Nothing but the file concerned was written.
  const calls = await asked(page);
  expect(calls.slice(0, 3)).toEqual(Array(3).fill(['restore_place', '/w/a.md']));
  expect(calls.slice(3).map(([cmd]) => cmd)).toEqual(Array(3).fill('undo_step'));
  expect(calls[3][1] > calls[4][1] && calls[4][1] > calls[5][1]).toBe(true);
  expect(await app.file('/w/b.md')).toBe('B\n');
});

test('all by the keyboard: F8, the button is the next one with Tab, the menu key, Ctrl+Z', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW] });
  await page.keyboard.press('F8');
  await expect(where(page)).toHaveText('Change 1 of 3');
  await page.keyboard.press('Tab');
  await expect(back(page)).toBeFocused();
  await expect(back(page)).toHaveText('Restore');
  await page.keyboard.press('Enter');
  await expect(where(page)).toHaveText('Change 1 of 2');
  await expect(page.locator('.p-reader')).toBeFocused();
  expect(await app.file('/w/a.md')).toBe(NOW.replace('Five', 'Ten'));
  await page.keyboard.press('F8');
  await expect(where(page)).toHaveText('Change 2 of 2');
  await page.locator('.p-reader').dispatchEvent('contextmenu');
  await expect(menu(page)).toHaveText(['Show the earlier text', 'Restore this change']);
  await menu(page).last().click();
  await expect(where(page)).toHaveText('Change 1 of 1');
  expect(await app.file('/w/a.md')).toBe(OLD.replace('faster', 'sign in'));
  await undo(page);
  await undo(page);
  await expect(where(page)).toHaveText('Change 1 of 3');
  expect(await app.file('/w/a.md')).toBe(NOW);
});

test('a line that was taken out comes back, and one that is new goes', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': ['# T\n\none\n\ngone here\n\nend\n', '# T\n\none\n\nend\n\nnew here\n'] });
  await app.open('/w/a.md');
  await page.locator('.gone').hover();
  await back(page).click();
  await expect(page.locator('.p-doc p')).toHaveText(['one', 'gone here', 'end', 'new here']);
  await page.locator('.p-doc p').last().click({ button: 'right' });
  await menu(page).filter({ hasText: 'Restore this change' }).click();
  await expect.poll(() => app.file('/w/a.md')).toBe('# T\n\none\n\ngone here\n\nend\n');
});

test('in a table each row goes back by itself, also when neighbours changed', async ({ app, page }) => {
  const table = (a, b, c) => `# T\n\n| x | n |\n|---|---|\n| east | ${a} |\n| south | ${b} |\n| west | ${c} |\n`;
  await app.changed('/w', { '/w/a.md': [table(1, 2, 3), table(11, 22, 3)] });
  await app.open('/w/a.md');
  await expect(where(page)).toHaveText('1 change since you last looked');
  await page.locator('.p-doc td', { hasText: 'south' }).hover();
  await expect(back(page)).toHaveCount(1);
  await back(page).click();
  await expect.poll(() => app.file('/w/a.md')).toBe(table(11, 2, 3));
  await expect(where(page)).toHaveText('Change 1 of 1');
  await page.locator('.p-doc td', { hasText: 'east' }).click({ button: 'right' });
  await menu(page).filter({ hasText: 'Restore this change' }).click();
  await expect.poll(() => app.file('/w/a.md')).toBe(table(1, 2, 3));
  await undo(page);
  await undo(page);
  await expect.poll(() => app.file('/w/a.md')).toBe(table(11, 22, 3));
});

test('a row of a CSV whose record spans lines goes back whole', async ({ app, page }) => {
  const csv = (a, b) => `name,text\nA,"one\n${a}\nthree"\nB,${b}\nC,x\n`;
  await app.changed('/w', { '/w/s.csv': [csv('two', 1), csv('2', 9)] });
  await page.evaluate(() => window.docdazi.workbench.openPath('/w/s.csv'));
  await page.locator('.p-doc tr', { hasText: 'three' }).locator('td').first().hover();
  await back(page).click();
  await expect.poll(() => app.file('/w/s.csv')).toBe(csv('two', 9));
  await expect(page.locator('.p-doc tr', { hasText: 'three' })).toHaveCount(1);
  await page.locator('.p-doc tr', { hasText: 'B' }).last().locator('td').first().hover();
  await back(page).last().click();
  await expect.poll(() => app.file('/w/s.csv')).toBe(csv('two', 1));
});

test('the whole file: the button says what it does, and the next file is shown', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW], '/w/gone.md': ['# Gone\n', null], '/w/new.md': [null, '# New\n'], '/w/old.md': ['# Same text\n', null], '/w/other.md': [null, '# Same text\n'] });
  expect(await rows(page)).toEqual([['a.md', '3 changes'], ['gone.md', 'Deleted'], ['new.md', 'New'], ['other.md', 'Renamed']]);
  await page.keyboard.press('F8');
  await expect(whole(page)).toHaveText('Restore entire file');
  await whole(page).click();
  await expect(toast(page)).toHaveText('a.md restored');
  expect(await app.file('/w/a.md')).toBe(OLD);
  await expect(title(page)).toHaveText('gone');
  await expect(whole(page)).toHaveText('Bring this file back');
  await expect(back(page)).toHaveCount(0);
  await whole(page).click();
  await expect(toast(page)).toHaveText('gone.md is back');
  expect(await app.file('/w/gone.md')).toBe('# Gone\n');
  await expect(title(page)).toHaveText('new');
  await expect(whole(page)).toHaveText('Delete this file');
  await whole(page).click();
  await expect(toast(page)).toHaveText('new.md moved to the Recycle Bin');
  expect(await app.file('/w/new.md')).toBe(null);
  await expect(title(page)).toHaveText('other');
  await expect(whole(page)).toHaveText('Restore its name');
  await whole(page).click();
  await expect(toast(page)).toHaveText('other.md is called old.md again');
  expect([await app.file('/w/old.md'), await app.file('/w/other.md')]).toEqual(['# Same text\n', null]);
  await expect(title(page)).toHaveText('old');
  await expect(page.locator('#changes-block')).toHaveText('All changes seen');

  for (const [name, list] of [['other', 1], ['new', 2], ['gone', 3], ['a', 4]]) {
    await undo(page);
    await expect(title(page)).toHaveText(name);
    await expect(page.locator('#changes .change-row')).toHaveCount(list);
  }
  expect(await Promise.all(['a', 'gone', 'new', 'old', 'other'].map((name) => app.file(`/w/${name}.md`)))).toEqual([NOW, null, '# New\n', null, '# Same text\n']);
  expect((await app.tabs()).filter(({ title: path }) => ['/w/gone.md', '/w/old.md'].includes(path))).toEqual([]);
});

test('the menu in the list has the one entry, which acts on that file only', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW], '/w/b.md': ['b\n', 'B\n'], '/w/n.md': [null, 'n\n'] });
  await app.open('/w/a.md');
  const row = (name) => page.locator('#changes .change-row', { hasText: name });
  for (const [name, label] of [['a.md', 'Restore entire file'], ['n.md', 'Delete this file']]) {
    await row(name).click({ button: 'right' });
    await expect(menu(page)).toHaveText([label]);
    await page.keyboard.press('Escape');
  }
  await row('b.md').click({ button: 'right' });
  await menu(page).click();
  await expect(toast(page)).toHaveText('b.md restored');
  expect(await app.file('/w/b.md')).toBe('b\n');
  await expect(row('b.md')).toHaveCount(0);
  await expect(title(page)).toHaveText('n');
  await undo(page);
  await expect(row('b.md')).toHaveCount(1);
  expect(await app.file('/w/b.md')).toBe('B\n');
});

test('Ctrl+Z takes back what was done last, whether typed or put back', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW] });
  await app.open('/w/a.md');
  await page.keyboard.press(`${mod}+4`);
  await type(page, 'one ');
  // Not saved yet: it is, and then the place goes back.
  await page.locator('.p-doc li').nth(2).hover();
  await back(page).click();
  const typed = NOW.replace('# Plan', 'one # Plan');
  await expect.poll(() => app.file('/w/a.md')).toBe(typed.replace('sign in', 'faster'));
  expect(await app.docText()).toBe(typed.replace('sign in', 'faster'));
  await type(page, 'two ');
  expect(await app.docText()).toBe(`two ${typed.replace('sign in', 'faster')}`);
  await undo(page);
  await expect.poll(() => app.docText()).toBe(typed.replace('sign in', 'faster'));
  await undo(page);
  await expect.poll(() => app.docText()).toBe(typed);
  await expect.poll(() => app.file('/w/a.md')).toBe(typed);
  await page.locator('.cm-content').focus();
  await undo(page);
  await expect.poll(() => app.docText()).toBe(NOW);
  await page.keyboard.press(`${mod}+Shift+z`);
  await expect.poll(() => app.docText()).toBe(typed);
});

test('typed in and pressed at once: the place is found where it is now, and what was typed is kept', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW] });
  await app.open('/w/a.md');
  await page.keyboard.press(`${mod}+4`);
  /** Before the page can show what was typed. */
  const press = (typed) => page.evaluate((insert) => {
    window.docdazi.view.editor.view.dispatch({ changes: { from: 0, insert } });
    document.querySelector('.p-back').click();
  }, typed);
  await page.locator('.p-doc li').nth(2).hover();
  await press('new\n\nlines\n\n');
  await expect(toast(page)).toHaveText('Change restored');
  const typed = `new\n\nlines\n\n${NOW.replace('sign in', 'faster')}`;
  expect(await app.file('/w/a.md')).toBe(typed);
  expect(await app.docText()).toBe(typed);

  // Another program wrote as well: nothing goes back, and neither text is lost.
  await page.locator('.p-doc p', { hasText: 'Five' }).hover();
  await page.evaluate(() => { window.docdazi.platform.core.disk.get('/w/a.md').text = 'theirs\n'; });
  await press('mine\n\n');
  await expect(page.locator('.p-conflict')).toBeVisible();
  expect(await app.file('/w/a.md')).toBe('theirs\n');
  expect(await app.docText()).toBe(`mine\n\n${typed}`);
});

test('a file that went on meanwhile is not touched: the page follows, and the user looks again', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW] });
  await page.keyboard.press('F8');
  await expect(back(page)).toHaveCount(1);
  // Written, and not yet noticed here.
  const later = `${NOW}\nOne more.\n`;
  await page.evaluate((text) => { window.docdazi.platform.core.disk.get('/w/a.md').text = text; }, later);
  await back(page).click();
  await expect(toast(page)).toHaveText('a.md has just changed again, so nothing was done. Look at it again.');
  expect(await app.file('/w/a.md')).toBe(later);
  await expect(page.locator('.p-doc p').last()).toHaveText('One more.');
  await expect(where(page)).toHaveText('Change 1 of 4');

  // The same for a step that is taken back.
  await page.locator('.p-doc li').nth(2).hover();
  await back(page).last().click();
  await expect(toast(page)).toHaveText('Change restored');
  const last = `${later}And more.\n`;
  await page.evaluate((text) => { window.docdazi.platform.core.disk.get('/w/a.md').text = text; }, last);
  await undo(page);
  await expect(toast(page)).toHaveText('a.md has just changed again, so nothing was done. Look at it again.');
  expect(await app.file('/w/a.md')).toBe(last);
  await expect(page.locator('.p-doc p').last()).toHaveText('One more. And more.');
});

test('what cannot be done is said, and all stays as it was', async ({ app, page }) => {
  await app.changed('/w', { '/w/n.md': [null, 'n\n'], '/w/old.md': ['# Same text\n', null], '/w/other.md': [null, '# Same text\n'] });
  const bin = (none) => page.evaluate((value) => { window.docdazi.platform.state.noTrash = value; }, none);
  await bin(true);
  await app.open('/w/n.md');
  await whole(page).click();
  await expect(toast(page)).toHaveText('There is no Recycle Bin here, so n.md was not deleted.');
  expect(await app.file('/w/n.md')).toBe('n\n');
  await expect(title(page)).toHaveText('n');
  await app.open('/w/other.md');
  await expect(whole(page)).toHaveText('Restore its name');
  await page.evaluate(() => { const { disk } = window.docdazi.platform.core; disk.set('/w/old.md', { ...disk.get('/w/n.md'), text: 'taken\n' }); });
  // It would be a new file now: not one to throw away under this label.
  await bin(false);
  await whole(page).click();
  await expect(toast(page)).toHaveText('other.md has just changed again, so nothing was done. Look at it again.');
  await expect(whole(page)).toHaveText('Delete this file');
  expect([await app.file('/w/other.md'), await app.file('/w/old.md')]).toEqual(['# Same text\n', 'taken\n']);
  await page.evaluate(() => { window.docdazi.platform.failNext('restore_file', 'already-exists'); });
  await whole(page).click();
  await expect(toast(page)).toHaveText('other.md was left as it is: another file has that name already.');
  await page.evaluate(() => { window.docdazi.platform.failNext('restore_file', 'permission-denied', { message: 'Access is denied.' }); });
  await app.open('/w/n.md');
  await whole(page).click();
  await expect(toast(page)).toHaveText('Could not change n.md: Access is denied.');
  await page.keyboard.press(`${mod}+z`);
  expect(await app.file('/w/n.md')).toBe('n\n');
});

test('where nothing was kept there is no button, but a new file can go', async ({ app, page }) => {
  const lines = (word) => Array.from({ length: 30 }, (_, i) => `${word} ${i}\n`).join('\n');
  await app.changed('/w', { '/w/.env': ['KEY=1\n', 'KEY=2\n'], '/w/new.env': [null, 'KEY=2\n'], '/w/r.md': [lines('old'), lines('new')] });
  const row = (name) => page.locator('#changes .change-row', { hasText: name });
  for (const name of await rows(page).then((list) => list.map(([file]) => file))) {
    await row(name).first().click();
    const kept = name === 'r.md';
    if (name === '.env') await expect(whole(page)).toHaveCount(0);
    else await expect(whole(page)).toHaveText(kept ? 'Restore entire file' : 'Delete this file');
    await page.locator('.p-doc').hover();
    await expect(back(page)).toHaveCount(0);
  }
});

test('the other pane, remarks and a file that is put back follow', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW], '/w/b.md': ['b\n', 'b\n'] });
  await app.open('/w/a.md');
  await page.evaluate(async () => {
    const { platform, workbench } = window.docdazi;
    const line = workbench.doc.text.split('\n').findIndex((text) => text.startsWith('The end'));
    await platform.invoke('begin_note', { path: '/w/a.md', text: workbench.doc.text, place: { start: line, end: line + 1, quote: 'The end', heading: 'Plan', cell: null } });
    await platform.invoke('add_note', { words: 'why?' });
    await workbench.openPath('/w/b.md', { side: true });
  });
  await page.evaluate(() => window.docdazi.workbench.act(window.docdazi.workbench.changes.restoreFile('/w/a.md', 'changed')));
  await expect(page.locator('.p-doc li').nth(2)).toHaveText('faster');
  const marked = () => page.evaluate(() => [...(CSS.highlights.get('note') ?? [])].map((range) => range.startContainer.data.slice(range.startOffset, range.endOffset)));
  await expect.poll(marked).toEqual(['The end']);
  await undo(page);
  await expect(page.locator('.p-doc li').nth(2)).toHaveText('sign in');
  await expect.poll(marked).toEqual(['The end']);
});

test('in a narrow window the bar is two rows, and nothing is cut off', async ({ app, page }) => {
  await page.setViewportSize({ width: 700, height: 700 });
  await app.changed('/w', { '/w/a.md': [OLD, NOW], '/w/b.md': ['b\n', 'B\n'] });
  await app.open('/w/a.md');
  for (const language of ['zh-Hans', 'en', 'es']) {
    await page.evaluate((value) => window.docdazi.workbench.prefs.update({ language: value }), language);
    for (let i = 0; i < 3; i++) {
      await page.keyboard.press('F8');
      const { bar, tops, cut } = await page.evaluate(() => {
        const node = document.querySelector('.p-changebar');
        const buttons = [...node.querySelectorAll('button')].map((one) => one.getBoundingClientRect());
        const { right } = node.getBoundingClientRect();
        return { bar: node.getBoundingClientRect().height, tops: new Set(buttons.map(({ top }) => Math.round(top))).size, cut: buttons.some((box) => box.right > right) };
      });
      expect([language, tops, cut]).toEqual([language, 2, false]);
      expect(bar).toBeLessThan(80);
    }
    await page.evaluate(() => { window.docdazi.workbench.tab.lines.at = null; });
  }
});

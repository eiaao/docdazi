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
// The editor takes the keyboard in the frame after it is shown.
const type = async (page, text) => { await expect(page.locator('.cm-content')).toBeFocused(); await page.keyboard.press(`${mod}+Home`); await page.keyboard.type(text); };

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
  await app.open('/w/n.md');
  for (const [code, told, extra] of [
    ['permission-denied', 'You are not allowed to write to n.md, so nothing was done.'],
    ['permission-denied', 'n.md is read-only, so nothing was done.', { readOnly: true }],
    ['in-use', 'Another program is using n.md, so nothing was done.'],
    ['not-trashed', 'n.md could not be moved to the Recycle Bin, so it is still where it was.'],
    ['half-written', 'Writing failed and left the file half done.', { message: '' }],
    ['half-written', 'Writing failed and left the file half done. The new text is whole in n (2).md.', { message: 'n (2).md' }],
    // Nothing better is known.
    ['io', 'Could not change n.md: The disk said something.'],
  ]) {
    await page.evaluate(([given, extra]) => { window.docdazi.platform.failNext('restore_file', given, { message: 'The disk said something.', ...extra }); }, [code, extra]);
    await whole(page).click();
    await expect(toast(page)).toHaveText(told);
  }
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

test('the menu key opens the menu of the place gone to, whatever kind of event the browser makes of it', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW] });
  await page.keyboard.press('F8');
  await page.keyboard.press('F8');
  await expect(where(page)).toHaveText('Change 2 of 3');
  /** As WebView2 does it: in the middle of the window, over another place or none, and as if by a mouse. */
  const key = async (name, selector) => {
    await page.evaluate(() => {
      window.own = (event) => { if (event.isTrusted) { event.preventDefault(); event.stopImmediatePropagation(); } };
      window.addEventListener('contextmenu', window.own, true);
    });
    await page.keyboard.press(name);
    await expect(page.locator('#context-menu')).toBeHidden();
    await page.locator(selector).evaluate((node) => {
      window.removeEventListener('contextmenu', window.own, true);
      const paragraph = document.querySelector('.p-doc h1').getBoundingClientRect();
      node.dispatchEvent(new PointerEvent('contextmenu', { bubbles: true, cancelable: true, pointerType: 'mouse', button: 2, clientX: paragraph.left + 5, clientY: paragraph.top + 5 }));
    });
  };
  await key('ContextMenu', '.p-reader');
  await expect(menu(page)).toHaveText(['Show the earlier text', 'Restore this change']);
  const [box, item] = await Promise.all([page.locator('#context-menu').boundingBox(), page.locator('.p-doc li').nth(2).boundingBox()]);
  expect(Math.abs(box.y - item.y)).toBeLessThan(40);
  await page.keyboard.press('Escape');
  await key('Shift+F10', '.p-reader');
  await menu(page).last().click();
  await expect(toast(page)).toHaveText('Change restored');
  expect(await app.file('/w/a.md')).toBe(NOW.replace('sign in', 'faster'));
  // The mouse goes on meaning what it is on.
  await page.locator('.p-doc p').first().click({ button: 'right' });
  await menu(page).filter({ hasText: 'Restore this change' }).click();
  await expect.poll(() => app.file('/w/a.md')).toBe(NOW.replace('sign in', 'faster').replace('Five', 'Ten'));
});

test('a save that does not go through says why in plain words, and the text stays to be saved', async ({ app, page }) => {
  await app.open('/w/a.md', 'text\n');
  await page.keyboard.press(`${mod}+3`);
  await type(page, 'more ');
  const raw = 'C:\\Users\\a.md: 拒绝访问。 (os error 5)';
  for (const [code, readOnly, ...told] of [
    ['in-use', undefined, 'Another program is using the file, so it was not saved. Try again when it is done.', '另一个程序正在使用这个文件，所以没有保存，等它用完再试'],
    ['permission-denied', true, 'The file is read-only, so it was not saved.', '这个文件是只读的，所以没有保存'],
    ['permission-denied', undefined, 'You are not allowed to write there, so it was not saved.', '你没有权限写入那里，所以没有保存'],
    ['half-written', undefined, 'Writing failed and left the file half done. The new text is whole in a (2).md.', '写到一半出错，文件不完整了。新内容完整地存在 a (2).md 里'],
  ]) {
    for (const [i, language] of ['en', 'zh-Hans'].entries()) {
      await page.evaluate(([value, ...given]) => {
        window.docdazi.workbench.prefs.update({ language: value });
        window.docdazi.platform.failNext('write_document', given[0], given[1]);
      }, [language, code, { message: code === 'half-written' ? 'a (2).md' : raw, readOnly }]);
      await page.keyboard.press(`${mod}+s`);
      await expect(toast(page)).toHaveText(told[i]);
      expect((await app.tabs())[0].dirty).toBe(true);
    }
  }
  await page.keyboard.press(`${mod}+s`);
  await expect.poll(() => app.file('/w/a.md')).toBe('more text\n');
});

test('beside the source the button is whole, and typing goes on where it was after each step', async ({ app, page }) => {
  await page.setViewportSize({ width: 1000, height: 700 });
  await app.changed('/w', { '/w/a.md': [OLD, NOW], '/w/b.md': ['b\n', 'B\n'] });
  await app.open('/w/a.md');
  await page.keyboard.press(`${mod}+4`);
  for (const language of ['es', 'zh-Hans', 'en']) {
    await page.evaluate((value) => window.docdazi.workbench.prefs.update({ language: value }), language);
    await page.locator('.p-doc li').first().hover();
    await page.locator('.p-doc li').nth(2).hover();
    const [button, reader] = await Promise.all([back(page).boundingBox(), page.locator('.p-reader').boundingBox()]);
    expect(button.x + button.width, language).toBeLessThanOrEqual(reader.x + reader.width);
    expect(await page.locator('.p-reader').evaluate((node) => node.scrollWidth - node.clientWidth)).toBe(0);
  }
  await type(page, 'one ');
  await page.keyboard.press('ArrowRight');
  await page.locator('.p-doc li').nth(2).hover();
  await back(page).click();
  await expect(toast(page)).toHaveText('Change restored');
  await expect(page.locator('.cm-content')).toBeFocused();
  await page.keyboard.type('X');
  const typed = NOW.replace('# Plan', 'one #X Plan').replace('sign in', 'faster');
  await expect.poll(() => app.docText()).toBe(typed);
  await undo(page);
  await expect.poll(() => app.docText()).toBe(typed.replace('X', ''));
  await undo(page);
  await expect.poll(() => app.docText()).toBe(typed.replace('X', '').replace('faster', 'sign in'));
  await expect(page.locator('.cm-content')).toBeFocused();
  await page.keyboard.type('Y');
  await expect.poll(() => app.docText()).toBe(typed.replace('X', 'Y').replace('faster', 'sign in'));
});

for (const count of [2500, 9150]) {
  test(`in a long page of ${count} paragraphs the next place is shown after one went back`, async ({ app, page }) => {
    // Its parts are taller than they are guessed to be before they are laid out.
    await page.setViewportSize({ width: 1180, height: 760 });
    const every = Math.floor(count / 10);
    const text = (word) => Array.from({ length: count }, (_, i) => `第 ${i} 段，${i % every === every - 1 ? word : '一些'}文字${'，还有几句话放在这里'.repeat(3)}。\n`).join('\n');
    await app.changed('/w', { '/w/a.md': [text('旧的'), text('新的')] });
    const shows = async (place) => {
      const seen = () => page.evaluate(() => {
        const view = document.querySelector('.p-reader').getBoundingClientRect();
        const [mark, button] = ['.change-here', '.p-back'].map((name) => document.querySelector(name)?.getBoundingClientRect());
        if (!mark || !button) return 'not there';
        // What is really painted there.
        const under = document.elementFromPoint(view.left + view.width / 3, mark.top + 10)?.closest('.p-doc p')?.textContent.slice(0, 12);
        return `${mark.top >= view.top && mark.bottom <= view.bottom && button.top >= mark.top - 5 && button.bottom <= mark.bottom + 5} ${under}`;
      });
      await expect.poll(seen).toContain(`true 第 ${place * every - 1} 段，新的`);
      await page.waitForTimeout(300);
      expect(await seen()).toContain(`true 第 ${place * every - 1} 段，新的`);
    };
    for (let i = 1; i <= 3; i++) { await page.keyboard.press('F8'); await shows(i); }
    for (const next of [4, 5, 6, 7, 8, 9]) {
      await back(page).click();
      await shows(next);
    }
    await undo(page);
    await shows(8);
  });
}

// As on a slow disk: the answer comes when the user is somewhere else.
for (const [slow, name] of [['undo_step', 'the step itself'], ['unseen_files', 'the list'], ['read_document', 'the file']]) {
  test(`who has gone to another file stays there when a step is taken back late: ${name}`, async ({ app, page }) => {
    await app.changed('/w', { '/w/a.md': [OLD, NOW], '/w/b.md': ['b\n', 'B\n'], '/w/c.md': ['c\n', 'c\n'], '/w/d.md': ['d\n', 'd\n'] });
    await app.open('/w/c.md');
    await app.open('/w/a.md');
    await page.evaluate(() => { const { workbench } = window.docdazi; return workbench.changes.restoreFile('/w/a.md', 'changed'); });
    await expect(title(page)).toHaveText('b');
    // Its file is to be opened again.
    await page.evaluate(async () => { const { workbench } = window.docdazi; await workbench.closeTab(workbench.tabs.find((tab) => tab.doc.path === '/w/a.md')); });
    for (const go of slow === 'read_document' ? ['c'] : ['c', 'd']) {
      await page.evaluate((cmd) => window.docdazi.platform.hold(cmd), slow);
      await undo(page);
      const calls = (cmd) => page.evaluate((c) => window.docdazi.platform.state.calls.filter((call) => call.cmd === c).length, cmd);
      const before = await calls(slow);
      await expect.poll(() => calls('undo_step')).toBeGreaterThan(0);
      if (slow === 'read_document') await expect.poll(() => page.evaluate(() => window.docdazi.platform.state.calls.at(-1).cmd)).toBe(slow);
      expect(before).toBeGreaterThan(0);
      // One that is open, by its tab, and one that is not.
      if (go === 'c') await page.evaluate(() => { const { workbench } = window.docdazi; workbench.select(workbench.tabs.find((tab) => tab.doc.path === '/w/c.md')); });
      else await app.open('/w/d.md');
      await page.evaluate((cmd) => window.docdazi.platform.resume(cmd), slow);
      await page.evaluate(() => window.docdazi.workbench.changes.refresh());
      await page.waitForTimeout(150);
      await expect(title(page)).toHaveText(go);
      expect(await app.file('/w/a.md')).toBe(NOW);
      await app.open('/w/b.md');
      await page.evaluate(() => window.docdazi.workbench.changes.restoreFile('/w/a.md', 'changed'));
    }
    // Who stays is taken to it.
    await undo(page);
    await expect(title(page)).toHaveText('a');
  });
}

test('who has gone to another file stays there when one is seen or put back late', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW], '/w/b.md': ['b\n', 'B\n'], '/w/n.md': [null, 'n\n'], '/w/c.md': ['c\n', 'c\n'] });
  await app.open('/w/c.md');
  for (const [path, cmd, press] of [['/w/a.md', 'mark_seen', () => page.keyboard.press(`${mod}+d`)], ['/w/b.md', 'restore_file', () => whole(page).click()], ['/w/n.md', 'restore_file', () => whole(page).click()]]) {
    await app.open(path);
    await expect(where(page)).toBeVisible();
    await page.evaluate((name) => window.docdazi.platform.hold(name), cmd);
    await press();
    await expect.poll(() => page.evaluate(() => window.docdazi.platform.state.calls.at(-1).cmd)).toBe(cmd);
    await app.open('/w/c.md');
    await page.evaluate((name) => window.docdazi.platform.resume(name), cmd);
    await expect(page.locator('#changes .change-row', { hasText: path.slice(3) })).toHaveCount(0);
    await page.waitForTimeout(100);
    await expect(title(page)).toHaveText('c');
  }
});

test('a file that opens late does not take the place of what was gone to since', async ({ app, page }) => {
  await app.open('/w/a.md', '# A\n');
  await app.open('/w/b.md', '# B\n', { newTab: true });
  await page.evaluate(() => { const { platform } = window.docdazi; platform.writeFile('/w/late.md', '# Late\n'); platform.writeFile('/w/later.md', '# Later\n'); platform.hold('read_document'); });
  const opened = page.evaluate(() => window.docdazi.workbench.openPath('/w/late.md'));
  await page.locator('.tab', { hasText: 'a' }).first().click();
  await page.evaluate(() => window.docdazi.platform.resume('read_document'));
  await opened;
  await expect(title(page)).toHaveText('a');
  expect((await app.tabs()).map((tab) => tab.title)).toEqual(['/w/a.md', '/w/b.md', '/w/late.md']);
  // Of two that were asked for, the last.
  await page.evaluate(() => { const { workbench } = window.docdazi; return Promise.all([workbench.openPath('/w/late.md'), workbench.openPath('/w/later.md')]); });
  await expect(title(page)).toHaveText('later');
});

test('a file that is no text any more offers its earlier versions', async ({ app, page }) => {
  await app.changed('/w', { '/w/a.md': [OLD, NOW], '/w/x.md': ['x\n', 'x\0'] });
  const row = page.locator('#changes .change-row', { hasText: 'x.md' });
  await row.click();
  await expect(toast(page)).toHaveText('Unable to open x.md. This is not a text file in UTF-8, UTF-16, GBK or GB18030.');
  await expect(page.locator('#toast button')).toHaveCount(0);
  await page.evaluate(async () => { await window.docdazi.platform.invoke('keep_version', { path: '/w/x.md', text: 'one\n\ntwo\n' }); });
  await row.click();
  await page.locator('#toast button', { hasText: 'Version history…' }).click();
  await expect(page.locator('#history')).toContainText('x.md');
  await expect(page.locator('#history .diff-line.same')).toHaveText(['one', '', 'two', '']);
  await expect(page.locator('#history input')).toHaveCount(0);
  await page.locator('#history-restore').click();
  await expect(title(page)).toHaveText('x');
  expect(await app.file('/w/x.md')).toBe('one\n\ntwo\n');
  // Something else made it whole while the dialog was open: that stays.
  await page.evaluate(async () => { const { platform, workbench } = window.docdazi; await workbench.closeTab(workbench.tab); platform.externalWrite('/w/x.md', 'x\0'); });
  await page.evaluate(() => window.docdazi.workbench.openPath('/w/x.md'));
  await page.locator('#toast button', { hasText: 'Version history…' }).click();
  await expect(page.locator('#history-restore')).toBeEnabled();
  await outside(page, '/w/x.md', 'theirs\n');
  await page.locator('#history-restore').click();
  await expect(title(page)).toHaveText('x');
  expect(await app.file('/w/x.md')).toBe('theirs\n');
});

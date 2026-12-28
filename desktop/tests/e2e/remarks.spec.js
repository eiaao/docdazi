// Remarks on documents: writing them, where they are when the text goes on, handing them to an AI, and its answers.
import { test, expect, mod } from './fixtures.js';

const TEXT = '# Plan\n\nThe first line stays.\n\nTea costs 331 in **all** shops.\n\n| Item | Cost |\n|---|---|\n| Tea | 331 |\n| Ice | 7 |\n\nThe end is near.\n';
const ai = (page, name, ...args) => page.evaluate(([n, a]) => window.docdazi.platform.ai[n](...a), [name, args]);
const outside = (page, path, text) => page.evaluate(([p, t]) => { const { platform } = window.docdazi; if (t === null) platform.externalDelete(p); else platform.externalWrite(p, t); platform.folderChanged(); }, [path, text]);
const book = (page) => page.evaluate(() => JSON.parse(JSON.stringify(window.docdazi.platform.core.notes)));
const marked = (page) => page.evaluate(() => [...(CSS.highlights.get('note') ?? [])].map((range) => range.startContainer.data.slice(range.startOffset, range.endOffset)));
/** Selects words of the page, by mouse where it matters and here by the way a mouse leaves it. */
const select = (page, words, nth = 0) => page.evaluate(([text, count]) => {
  const root = document.querySelector('.p-doc');
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let left = count;
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    for (let at = node.data.indexOf(text); at >= 0; at = node.data.indexOf(text, at + 1)) {
      if (left--) continue;
      getSelection().setBaseAndExtent(node, at, node, at + text.length);
      return;
    }
  }
  throw new Error(`not on the page: ${text}`);
}, [words, nth]);
const write = async (page, words) => {
  await page.keyboard.press(`${mod}+Alt+m`);
  await expect(page.locator('.compose textarea')).toBeFocused();
  await page.keyboard.type(words);
  await page.keyboard.press(`${mod}+Enter`);
  await expect(page.locator('.compose')).toHaveCount(0);
};
const open = async (app, page, text = TEXT, path = '/w/plan.md') => {
  await app.changed('/w', { [path]: [text, text] });
  await app.open(path);
  await expect(page.locator('.p-reader')).toBeVisible();
};
const cards = (page) => page.locator('.p-notes .note[data-note]');

test.beforeEach(async ({ app, page }) => { void app; await page.evaluate(() => window.docdazi.workbench.prefs.update({ language: 'en' })); });

test('one who does not work with an AI sees nothing new, but can write from the menu', async ({ app, page }) => {
  await open(app, page);
  await page.locator('.p-doc p').nth(1).dblclick({ position: { x: 20, y: 10 } });
  expect(await page.evaluate(() => getSelection().toString().trim())).not.toBe('');
  await page.waitForTimeout(100);
  await expect(page.locator('.note-offer')).toHaveCount(0);
  await page.locator('.p-doc td').first().click();
  for (const selector of ['.note-offer', '.p-notes-button', '.p-notes', '.note-pin', '.cell-pop']) await expect(page.locator(selector)).toHaveCount(0);
  await page.locator('.p-doc p').nth(1).dblclick({ position: { x: 20, y: 10 } });
  await page.locator('.p-doc p').nth(1).click({ button: 'right', position: { x: 20, y: 10 } });
  await page.locator('#context-menu button', { hasText: 'Write a note' }).click();
  await expect(page.locator('.compose .note-quote')).toHaveText('Tea');
});

test('words on the page: written, marked, numbered, and there again', async ({ app, page }) => {
  await open(app, page);
  await select(page, 'costs 331 in ');
  await write(page, 'make it 313');
  const { notes } = await book(page);
  expect(notes[0].place).toMatchObject({ start: 4, end: 5, quote: 'costs 331 in', heading: 'Plan', cell: null });
  await expect(page.locator('.p-notes-button')).toHaveText('Notes1');
  await expect(cards(page)).toHaveCount(1);
  await expect(cards(page).locator('.note-where')).toHaveText('1 · plan.md · Plan');
  await expect(page.locator('.note-pin')).toHaveText('1');
  expect((await marked(page)).join('')).toBe('costs 331 in');
  // From now on the button is offered at a selection.
  await page.locator('.p-doc p').first().dblclick({ position: { x: 40, y: 10 } });
  await page.locator('.note-offer').click();
  await expect(page.locator('.compose')).toBeVisible();
  // Closed with words in it, it waits.
  await page.keyboard.type('half a th');
  await page.keyboard.press('Escape');
  await expect(page.locator('.note.unfinished .note-message')).toHaveText('half a th');
  expect((await book(page)).draft.words).toBe('half a th');
  await page.locator('.note.unfinished button').first().click();
  await page.keyboard.type('ought');
  await page.keyboard.press(`${mod}+Enter`);
  await expect(cards(page)).toHaveCount(2);
  expect((await book(page)).notes[1].messages[0].text).toBe('half a thought');
  await page.locator('.note-pin').first().click();
  await expect(page.locator('.note.current')).toHaveAttribute('data-note', '1');
});

test('the same words twice: the right ones are marked', async ({ app, page }) => {
  await open(app, page, 'one two one two one\n');
  await select(page, 'one', 1);
  await write(page, 'x');
  await expect.poll(() => page.evaluate(() => [...CSS.highlights.get('note')].map((range) => range.startOffset))).toEqual([8]);
});

test('a table cell, a selection over several blocks, code, and the change gone to', async ({ app, page }) => {
  const now = `${TEXT}\n\`\`\`js\nlet a;\nlet b;\n\`\`\`\n\n- x\n- y\n`;
  await app.changed('/w', { '/w/plan.md': [now.replace('near', 'far'), now] });
  await page.keyboard.press('F8');
  await expect(page.locator('.p-doc-title')).toHaveText('plan');
  await expect(page.locator('.change-here')).toHaveCount(1);
  await page.evaluate(() => getSelection().removeAllRanges());
  await write(page, 'about the change');
  await page.locator('.p-doc td', { hasText: '331' }).click();
  await expect(page.locator('.cell-pop')).toContainText('331');
  await page.locator('.cell-pop .note-button').click();
  await page.keyboard.type('wrong');
  await page.keyboard.press(`${mod}+Enter`);
  await expect(page.locator('td.noted')).toHaveText('331');
  await select(page, 'b;');
  await write(page, 'code');
  await page.evaluate(() => { const [a, b] = [document.querySelector('.p-doc h1'), document.querySelectorAll('.p-doc p')[1]]; getSelection().setBaseAndExtent(a.firstChild, 0, b.firstChild, 3); });
  await write(page, 'all of it');
  const places = (await book(page)).notes.map(({ place: { start, end, quote, cell } }) => [start, end, quote, cell && `${cell.row}/${cell.name}`]);
  expect(places).toEqual([[11, 12, 'The end is near.', null], [8, 9, '331', 'Tea/Cost'], [15, 16, 'b;', null], [0, 5, 'Plan\nThe first line stays.\nTea', null]]);
  await expect(page.locator('.note-pin')).toHaveCount(4);
});

test('CSV, code files and the source have lines too; a drawing says so', async ({ app, page }) => {
  await app.changed('/w', { '/w/t.csv': ['id,v\n"a\nb",1\nc,2\n', 'id,v\n"a\nb",1\nc,2\n'], '/w/s.py': ['a = 1\nb = 2\nc = 3\n', 'a = 1\nb = 2\nc = 3\n'], '/w/d.svg': ['<svg xmlns="http://www.w3.org/2000/svg"><text y="20">hello</text></svg>', '<svg xmlns="http://www.w3.org/2000/svg"><text y="20">hello</text></svg>'] });
  const show = (path) => page.evaluate((p) => window.docdazi.workbench.openPath(p), path);
  await show('/w/t.csv');
  await select(page, '2');
  await write(page, 'x');
  await expect(page.locator('td.noted')).toHaveText('2');
  await show('/w/s.py');
  await expect(page.locator('.p-doc-title')).toHaveText('s');
  await page.evaluate(() => { const root = document.querySelector('.codeblock code'); const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT); let node; while ((node = walker.nextNode())) if (node.data.includes('b')) break; getSelection().setBaseAndExtent(node, node.data.indexOf('b'), node, node.data.indexOf('b') + 1); });
  await write(page, 'y');
  await expect.poll(async () => (await marked(page)).join('')).toBe('b');
  await page.keyboard.press(`${mod}+3`);
  await page.locator('.cm-line', { hasText: 'c = 3' }).dblclick({ position: { x: 5, y: 8 } });
  await write(page, 'z');
  await show('/w/d.svg');
  await expect(page.locator('.p-doc-title')).toHaveText('d');
  await page.keyboard.press(`${mod}+Alt+m`);
  await expect(page.locator('#toast')).toContainText('first');
  expect((await book(page)).notes.map(({ place }) => [place.start, place.end, place.quote])).toEqual([[3, 4, '2'], [1, 2, 'b'], [2, 3, 'c']]);
});

test('the place moves with the text, and is never guessed', async ({ app, page }) => {
  await open(app, page);
  await select(page, '331');
  await write(page, 'make it 313');
  await outside(page, '/w/plan.md', `New on top.\n\n${TEXT}`);
  await expect(page.locator('.p-doc p').first()).toHaveText('New on top.');
  await expect.poll(async () => (await marked(page)).join('')).toBe('331');
  await expect(cards(page).locator('.hint')).toHaveCount(0);
  await outside(page, '/w/plan.md', TEXT.replace('Tea costs 331 in **all** shops.', 'Tea is cheap.'));
  await expect(cards(page).locator('.hint')).toHaveText('This text has changed since');
  expect(await marked(page)).toEqual([]);
  await expect(page.locator('.note-pin')).toHaveCount(1);
  await outside(page, '/w/plan.md', Array.from({ length: 30 }, (_, i) => `Other ${i}.\n`).join('\n'));
  await expect(cards(page).locator('.hint')).toHaveText('This text has changed since');
  await expect(page.locator('.note-pin')).toHaveCount(0);
  await outside(page, '/w/plan.md', null);
  await expect(cards(page).locator('.hint')).toHaveText('The file is gone');
  await cards(page).locator('.note-place').click();
  await expect(page.locator('#toast')).toHaveText('The file is gone');
});

test('without an AI the main button copies, and what was copied is not sent by itself', async ({ app, page, context }) => {
  await context.grantPermissions(['clipboard-read', 'clipboard-write']);
  await open(app, page);
  await select(page, 'first');
  await write(page, 'one');
  await select(page, '331');
  await write(page, 'two');
  await expect(page.locator('.note-foot')).toContainText('No AI is waiting');
  await page.keyboard.press(`${mod}+Shift+Enter`);
  await expect(page.locator('#toast')).toHaveText('2 notes copied. Paste them into your AI');
  expect(await page.evaluate(() => navigator.clipboard.readText())).toContain('two');
  expect((await book(page)).notes.map(({ state }) => state)).toEqual(['copied', 'copied']);
  await expect(page.locator('.note-foot')).toHaveCount(0);
  await ai(page, 'joins', 'a', 'Claude Code · w', '/w');
  await expect(page.locator('.note-foot')).toHaveCount(0);
  // What became of it can still be compared.
  await outside(page, '/w/plan.md', TEXT.replace('costs 331', 'costs 313'));
  await cards(page).nth(1).getByText('Compare').click();
  await expect(page.locator('.note-compare del')).toHaveText('331');
  await expect(page.locator('.note-compare ins')).toHaveText('313');
});

test('to the AI that waits, received only when it says so, answered, solved', async ({ app, page }) => {
  await open(app, page);
  await ai(page, 'joins', 'a', 'Claude Code · w', '/w');
  await select(page, '331');
  await write(page, 'make it 313');
  await select(page, 'end');
  await write(page, 'why?');
  const foot = page.locator('.note-foot');
  await expect(foot).toContainText('Claude Code · w is waiting for your notes');
  await foot.getByText('Send 2 notes to the AI').click();
  await expect(foot).toContainText('Sent. Waiting for Claude Code · w to receive them');
  await expect(foot.locator('button')).toHaveCount(0);
  await ai(page, 'takes', 'a');
  await expect(foot).toContainText('confirm that it received them');
  await ai(page, 'gets', 1, 2);
  await expect(foot).toContainText('Received. The AI is working on them: 2 left');
  // One written meanwhile waits for these.
  await select(page, 'first');
  await write(page, 'later');
  await expect(foot).toContainText('The new note can be sent after that');
  await page.keyboard.press(`${mod}+Shift+Enter`);
  expect((await book(page)).notes[2].state).toBe('draft');
  await outside(page, '/w/plan.md', TEXT.replace('costs 331', 'costs 313'));
  await ai(page, 'replies', 1, 'now <img src=x onerror="window.bad=1"> <b>313</b>');
  const answer = page.locator('.note[data-note="1"]');
  await expect(answer.locator('.note-message.ai')).toHaveText('AInow <img src=x onerror="window.bad=1"> <b>313</b>');
  expect(await answer.locator('img, b').count()).toBe(0);
  await expect(page.locator('.p-notes-button .fresh')).toHaveText('3');
  await answer.getByText('Compare').click();
  await expect(answer.locator('ins')).toHaveText('313');
  await answer.getByText('Resolve').click();
  await expect(page.locator('.note-group', { hasText: 'Resolved notes' })).toContainText('1');
  await page.locator('#toast button').click();
  await answer.getByText('Ask for more').click();
  await page.keyboard.type('and 314');
  await page.keyboard.press(`${mod}+Enter`);
  await expect(answer).toHaveAttribute('data-state', 'draft');
  await ai(page, 'replies', 2, 'because');
  await ai(page, 'is', 'a', 'waiting');
  await expect(foot.locator('.primary')).toHaveText('Send 2 notes to the AI');
});

test('with several AIs the user chooses, and that is remembered for the folder', async ({ app, page }) => {
  await open(app, page);
  await ai(page, 'joins', 'a', 'Claude Code · w', '/w');
  await ai(page, 'joins', 'b', 'Claude Code · other', '/w', 'busy');
  await select(page, '331');
  await write(page, 'x');
  const foot = page.locator('.note-foot');
  await expect(foot.locator('.primary')).toBeDisabled();
  await page.keyboard.press(`${mod}+Shift+Enter`);
  await expect(page.locator('#toast')).toHaveText('Choose an AI first');
  await foot.locator('select').selectOption('b');
  await expect(foot).toContainText('is working: it gets them when it is done');
  await expect(foot.locator('.primary')).toBeEnabled();
  expect((await book(page)).targets).toEqual({ '/w': 'b' });
  await foot.locator('.primary').click();
  await expect(foot).toContainText('Queued');
  expect((await book(page)).notes[0].to).toBe('b');
});

test('two sessions in one folder are told apart by when they were opened', async ({ app, page }) => {
  await open(app, page);
  for (const key of ['a', 'b']) await ai(page, 'joins', key, 'Claude Code · w', '/w');
  await page.evaluate(() => { window.docdazi.platform.core.sessions.get('a').since = new Date(2026, 0, 1, 9, 5).getTime(); });
  await select(page, '331');
  await write(page, 'x');
  await expect(page.locator('.note-target option').nth(1)).toHaveText(/^Claude Code · w, open since 0?9:05/);
});

test('one AI that works somewhere else is not taken for granted', async ({ app, page }) => {
  await open(app, page);
  await ai(page, 'joins', 'a', 'Claude Code · x', '/elsewhere');
  await select(page, '331');
  await write(page, 'x');
  await expect(page.locator('.note-foot .primary')).toBeDisabled();
});

test('one that falls silent is not shown as waiting, and nothing is lost', async ({ app, page }) => {
  await open(app, page);
  await ai(page, 'joins', 'a', 'Claude Code · w', '/w');
  await select(page, '331');
  await write(page, 'x');
  const foot = page.locator('.note-foot');
  await foot.locator('.primary').click();
  await ai(page, 'is', 'a', 'away');
  await expect(foot).toContainText('Not delivered: Claude Code · w is not waiting any more. The note is still here.');
  await expect(foot.locator('.primary')).toHaveText('Copy for the AI');
  await ai(page, 'joins', 'c', 'Claude Code · new', '/w');
  await foot.getByText('Send again').click();
  await expect(foot).toContainText('Waiting for Claude Code · new');
  await ai(page, 'takes', 'c');
  await ai(page, 'gets', 1);
  await ai(page, 'is', 'c', 'away');
  await expect(foot).toContainText('The AI stopped with 1 answer missing');
  // Taken, and at rest again without a word.
  await foot.getByText('Copy for the AI').isVisible();
});

test('notes of another folder wait there, and keys are never quoted', async ({ app, page }) => {
  await app.changed('/w', { '/w/.env': ['A=1\nTOKEN=hush\n', 'A=1\nTOKEN=hush\n'] });
  await page.evaluate(() => window.docdazi.workbench.openPath('/w/.env'));
  await expect(page.locator('.p-doc')).toContainText('hush');
  await page.keyboard.press(`${mod}+3`);
  await page.locator('.cm-line', { hasText: 'TOKEN' }).dblclick({ position: { x: 5, y: 8 } });
  await write(page, 'rotate');
  await expect(cards(page)).toContainText('line 2');
  expect(JSON.stringify(await book(page))).not.toContain('hush');
  await page.evaluate(async () => { const { platform, workbench } = window.docdazi; platform.writeFile('/v/b.md', 'b\n'); await workbench.closeTab(workbench.tab); await workbench.openFolder('/v'); });
  await expect(page.locator('.p-notes-button')).toHaveCount(0);
  await expect(page.locator('.p-notes')).toContainText('More notes in other folders: 1');
});

test('what an AI opens does not take the place of what is being read', async ({ app, page }) => {
  await app.changed('/w', { '/w/plan.md': [TEXT, TEXT], '/w/b.md': ['b\n', 'b\n'] });
  await app.open('/w/plan.md');
  await page.evaluate(() => { window.docdazi.platform.emit('open-for-ai', { path: '/w/b.md', front: true }); });
  await expect(page.locator('#toast')).toContainText('The AI opened b.md');
  await expect(page.locator('.p-doc-title')).toHaveText('plan');
  await expect(page.locator('.tab')).toHaveCount(2);
  await page.locator('#toast button').click();
  await expect(page.locator('.p-doc-title')).toHaveText('b');
  await page.evaluate(() => { window.docdazi.platform.emit('open-for-ai', { path: '/w/plan.md', front: false }); });
  await expect(page.locator('.p-doc-title')).toHaveText('plan');
});

test('in a narrow window the column lies over the text and can be put away', async ({ app, page }) => {
  await page.setViewportSize({ width: 720, height: 600 });
  await open(app, page);
  await select(page, '331');
  await write(page, 'x');
  await expect(page.locator('.p-notes')).toHaveCount(0);
  await page.locator('.p-notes-button').click();
  await expect(page.locator('.p-notes.over')).toBeVisible();
  await page.locator('.p-notes-close').click();
  await expect(page.locator('.p-notes')).toHaveCount(0);
});

test('how to connect is one text to copy', async ({ app, page, context }) => {
  void app;
  await context.grantPermissions(['clipboard-read', 'clipboard-write']);
  await page.keyboard.press(`${mod}+,`);
  await page.locator('#connect-ai').click();
  await expect(page.locator('.connect-text')).toContainText("sh '/mnt/c/DocDazi/docdazi.sh' connect");
  await page.locator('#copy-connect').click();
  await expect(page.locator('#connect')).toHaveCount(0);
  expect(await page.evaluate(() => navigator.clipboard.readText())).toContain('--yes');
});

/** The next look at the remarks finds what there is now, and is told only at `arrive()`. */
const lateLook = (page) => page.evaluate(() => {
  const { platform } = window.docdazi;
  const { invoke } = platform;
  platform.invoke = async (cmd, args) => {
    const found = await invoke(cmd, args);
    if (cmd !== 'notes_overview') return found;
    platform.invoke = invoke;
    await new Promise((resolve) => { window.arrive = resolve; });
    return found;
  };
  platform.ai.joins('a', 'Claude Code · w', '/w');
});
/** It arrives, and the page has shown what came of it. */
const arrive = async (page) => {
  await page.waitForFunction(() => window.arrive);
  await page.evaluate(async () => { window.arrive(); await window.docdazi.workbench.notes.refresh(); });
};
const start = async (app, page, words) => {
  await open(app, page);
  await select(page, 'costs 331 in ');
  await page.keyboard.press(`${mod}+Alt+m`);
  await expect(page.locator('.compose textarea')).toBeFocused();
  await page.keyboard.type(words);
};
const field = (page) => page.locator('.compose textarea');
const kept = (page, words) => expect.poll(async () => (await book(page)).draft?.words).toBe(words);

test('what is typed is not put back by a look at the remarks that found older words', async ({ app, page }) => {
  await start(app, page, 'half');
  await kept(page, 'half');
  await lateLook(page);
  await page.waitForFunction(() => window.arrive);
  // Not kept yet when it arrives.
  await page.evaluate(() => window.docdazi.platform.hold('keep_note_draft'));
  await page.keyboard.type(' a thought');
  await arrive(page);
  await expect(field(page)).toHaveValue('half a thought');
  await page.evaluate(() => window.docdazi.platform.resume('keep_note_draft'));
  await kept(page, 'half a thought');
  await page.keyboard.press(`${mod}+Enter`);
  await expect(cards(page).locator('.note-message')).toContainText('half a thought');
});

test('nor when the words were kept before that look arrived', async ({ app, page }) => {
  await start(app, page, 'half');
  await kept(page, 'half');
  await lateLook(page);
  await page.waitForFunction(() => window.arrive);
  await page.keyboard.type(' a thought');
  await kept(page, 'half a thought');
  // Only the late one: another look after it would hide what it did.
  await page.evaluate(async () => { window.arrive(); await new Promise((resolve) => setTimeout(resolve, 50)); });
  await expect(field(page)).toHaveValue('half a thought');
  await page.keyboard.type('!');
  await kept(page, 'half a thought!');
});

test('words that could not be kept stay, are kept at the next chance, and do not get into another remark', async ({ app, page }) => {
  await start(app, page, 'half');
  await kept(page, 'half');
  const fail = (cmd) => page.evaluate((name) => window.docdazi.platform.failNext(name, 'io'), cmd);
  const look = () => page.evaluate(() => window.docdazi.workbench.notes.refresh());
  const calls = () => page.evaluate(() => window.docdazi.platform.state.calls.filter(({ cmd }) => cmd === 'keep_note_draft').length);
  const before = await calls();
  await fail('keep_note_draft');
  await page.keyboard.type(' a thought');
  await expect.poll(calls).toBe(before + 1);
  await look();
  await expect(field(page)).toHaveValue('half a thought');
  expect((await book(page)).draft.words).toBe('half');
  await page.keyboard.press('Escape');
  await kept(page, 'half a thought');

  // Dropped with words that were not kept.
  await page.evaluate(() => { window.docdazi.workbench.notes.open = true; });
  await page.locator('.note.unfinished button').first().click();
  await fail('keep_note_draft');
  await page.keyboard.type(' more');
  await expect.poll(calls).toBe(before + 3);
  await page.evaluate(() => window.docdazi.workbench.notes.drop());
  await select(page, 'The end');
  await page.keyboard.press(`${mod}+Alt+m`);
  await expect(field(page)).toHaveValue('');
  await look();
  await expect(field(page)).toHaveValue('');

  // Added with words that were not kept, the first time in vain.
  await fail('keep_note_draft');
  await page.keyboard.type('near');
  await expect.poll(calls).toBe(before + 4);
  await fail('add_note');
  await page.keyboard.press(`${mod}+Enter`);
  await look();
  await expect(field(page)).toHaveValue('near');
  await page.keyboard.press(`${mod}+Enter`);
  await expect(cards(page).locator('.note-message')).toContainText('near');
  await select(page, 'The first');
  await page.keyboard.press(`${mod}+Alt+m`);
  await expect(field(page)).toHaveValue('');
  await look();
  await expect(field(page)).toHaveValue('');
  expect((await book(page)).draft.words).toBe('');

  // Dropped in another window.
  await fail('keep_note_draft');
  await page.keyboard.type('gone');
  await expect.poll(calls).toBe(before + 5);
  await page.evaluate(() => window.docdazi.platform.invoke('drop_note_draft'));
  await expect(page.locator('.compose')).toHaveCount(0);
  await page.evaluate(() => { window.docdazi.workbench.notes.writing = null; });
  await select(page, 'The end');
  await page.keyboard.press(`${mod}+Alt+m`);
  await expect(field(page)).toHaveValue('');
  await look();
  await expect(field(page)).toHaveValue('');
});

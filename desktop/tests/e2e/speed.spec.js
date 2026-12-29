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

/** A document long enough to be drawn in parts, with everything that needs a place on the page. */
const section = (i) => [`## Part ${i}`, `Paragraph ${i} ${'some words to wrap '.repeat(12)}`, `- item ${i}\n- [ ] task ${i}`, `| a | b |\n|---|---|\n| ${i} | x |`,
  '```js\nlet n = ' + i + ';\n```', `Formula $x_{${i}}$ and a [link](#part-3).`].join('\n\n');
const long = (count = 160) => Array.from({ length: count }, (_, i) => section(i)).join('\n\n') + '\n';
const LINES = section(0).split('\n').length + 1;

const complete = (page) => expect.poll(() => page.evaluate(() => document.querySelectorAll('.p-doc .part.empty, .p-doc [data-tex]').length), { timeout: 20000 }).toBe(0);
/** Stops the drawing of what is off screen, so a test meets the page half drawn. */
const holdRest = (page) => page.evaluate(() => { window.goOn = window.requestIdleCallback; window.requestIdleCallback = () => 0; });
/** Where a heading is, from the top of the page's edge; null when it is not drawn. */
const headingAt = (page, name) => page.evaluate((text) => {
  const node = [...document.querySelectorAll('.p-doc h2')].find((heading) => heading.textContent === text);
  return node ? Math.round(node.getBoundingClientRect().top - document.querySelector('.p-reader').getBoundingClientRect().top) : null;
}, name);
const emptyParts = (page) => page.evaluate(() => document.querySelectorAll('.p-doc .part.empty').length);

test.describe('a long page', () => {
  test('shows its beginning first, the rest follows, and ends up the same as drawn at once', async ({ app, page }) => {
    await holdRest(page);
    await app.open('/docs/long.md', long());
    await expect(page.locator('.p-doc h2').first()).toHaveText('Part 0');
    expect(await emptyParts(page)).toBeGreaterThan(5);
    await page.evaluate(() => { window.requestIdleCallback = window.goOn; window.docdazi.view.page.resume(); });
    await complete(page);
    await expect(page.locator('.p-outline .label').first()).toHaveText('Part 0');
    const { same, headings, outline } = await page.evaluate(async () => {
      const { renderMarkdown } = await import('/src/render.js');
      const { view, workbench } = window.docdazi;
      const whole = renderMarkdown(workbench.doc.text, { canRun: true });
      const strip = (root) => { for (const node of root.querySelectorAll('*')) { delete node.dataset.line; delete node.dataset.end; } for (const math of root.querySelectorAll('.math')) math.replaceChildren(); for (const math of root.querySelectorAll('[data-tex]')) math.removeAttribute('data-tex'); return root; };
      const flat = document.createElement('div');
      for (const part of document.querySelectorAll('.p-doc .part')) flat.append(...part.cloneNode(true).childNodes);
      const drawn = document.createElement('div');
      drawn.append(document.importNode(whole.fragment, true));
      const text = (root) => strip(root).innerHTML.replace(/\s*\n\s*/g, '\n').replace(/ class="math"/g, '').trim();
      return { same: text(flat) === text(drawn), headings: workbench.tab.outline.length, outline: JSON.stringify(workbench.tab.outline) === JSON.stringify(whole.outline) };
    });
    expect(headings).toBe(160);
    expect(outline).toBe(true);
    expect(same).toBe(true);
  });

  test('goes to a heading, a link inside the page and a place that is not drawn yet', async ({ app, page }) => {
    await holdRest(page);
    await app.open('/docs/long.md', long());
    // The outline reads the headings in the background; that much is let through.
    await page.evaluate(() => { window.docdazi.view.page.finish(); });
    await app.open('/docs/other.md', 'other', { newTab: true });
    await page.keyboard.press(`${mod}+PageUp`);
    await expect(page.locator('.p-doc h2').first()).toHaveText('Part 0');
    expect(await emptyParts(page)).toBeGreaterThan(5);
    await page.evaluate(() => window.docdazi.view.navigate(window.docdazi.workbench.tab.outline[120]));
    await expect.poll(() => headingAt(page, 'Part 120')).toBe(18);
    expect(await page.evaluate(() => window.docdazi.view.currentHeading)).toBe(120);
    expect(await emptyParts(page)).toBeGreaterThan(5);
    await page.locator('.p-doc a', { hasText: 'link' }).first().scrollIntoViewIfNeeded();
    await page.evaluate(() => [...document.querySelectorAll('.p-doc a')].find((link) => { const box = link.getBoundingClientRect(); return box.top > 200 && box.top < 700; }).click());
    await expect.poll(() => headingAt(page, 'Part 3')).toBe(18);
    await page.evaluate((line) => window.docdazi.view.goTo({ line, exact: true }), 90 * LINES);
    await expect.poll(() => headingAt(page, 'Part 90')).toBe(20);
  });

  test('is found, copied and counted as a whole while it is half drawn', async ({ app, page }) => {
    await holdRest(page);
    await app.open('/docs/long.md', long());
    expect(await emptyParts(page)).toBeGreaterThan(5);
    await page.keyboard.press(`${mod}+f`);
    await page.keyboard.type('Paragraph 150');
    await page.keyboard.press('Enter');
    await expect.poll(() => page.evaluate(() => { const [hit] = CSS.highlights.get('find') ?? []; if (!hit) return null; const { top } = hit.getBoundingClientRect(); return `${hit} ${top > 100 && top < 700}`; })).toBe('Paragraph 150 true');
    await page.keyboard.press('Escape');
    await app.open('/docs/again.md', long());
    expect(await emptyParts(page)).toBeGreaterThan(5);
    const copied = await page.evaluate(() => {
      getSelection().selectAllChildren(document.querySelector('.p-doc'));
      let text = null;
      document.addEventListener('copy', () => { text = getSelection().toString(); }, { once: true });
      document.execCommand('copy');
      return text;
    });
    expect(copied).toContain('Part 0');
    expect(copied).toContain('Paragraph 80');
    expect(copied).toContain('Formula');
    expect(copied).toContain('item 159');
  });

  test('ticks the task that was clicked, and only that block is drawn again', async ({ app, page }) => {
    await app.open('/docs/long.md', long());
    await complete(page);
    await page.evaluate(() => window.docdazi.view.navigate(window.docdazi.workbench.tab.outline[100]));
    await expect.poll(() => headingAt(page, 'Part 100')).toBe(18);
    await page.evaluate(() => {
      window.before = new Set(document.querySelectorAll('.p-doc .part > *'));
      const box = [...document.querySelectorAll('.p-doc input.task')].find((item) => item.parentElement.textContent.includes('task 100'));
      box.click();
    });
    await expect.poll(async () => (await app.docText()).split('\n').filter((line) => line.startsWith('- [x]'))).toEqual(['- [x] task 100']);
    expect(await page.evaluate(() => [...document.querySelectorAll('.p-doc .part > *')].filter((node) => !window.before.has(node)).map((node) => node.tagName))).toEqual(['UL']);
    await expect.poll(() => headingAt(page, 'Part 100')).toBe(18);
  });

  for (const where of ['above', 'below', 'in']) {
    test(`stays where it is read when another program changes text ${where} it`, async ({ app, page }) => {
      const text = long();
      await app.open('/docs/long.md', text);
      await complete(page);
      await page.evaluate(() => window.docdazi.view.navigate(window.docdazi.workbench.tab.outline[80]));
      await expect.poll(() => headingAt(page, 'Part 80')).toBe(18);
      const changed = { above: text.replace('Paragraph 20 ', `New ${'words '.repeat(300)}\n\nmore\n\nParagraph 20 `), below: text.replace('Paragraph 90 ', 'Changed 90 '), in: text.replace('Paragraph 80 ', `Changed ${'words '.repeat(200)}`) }[where];
      await page.evaluate((next) => {
        window.before = new Set(document.querySelectorAll('.p-doc .part > *'));
        window.docdazi.platform.externalWrite('/docs/long.md', next);
      }, changed);
      await expect.poll(() => page.evaluate(() => window.docdazi.workbench.doc.text.length)).toBe(changed.length);
      await complete(page);
      await expect.poll(() => headingAt(page, 'Part 80')).toBe(18);
      const drawnAgain = await page.evaluate(() => [...document.querySelectorAll('.p-doc .part > *')].filter((node) => !window.before.has(node)).length);
      expect(drawnAgain).toBe(where === 'above' ? 2 : 1);
      // Lines of what stayed moved along.
      await page.evaluate(() => [...document.querySelectorAll('.p-doc input.task')].find((item) => item.parentElement.textContent.includes('task 120')).click());
      await expect.poll(async () => (await app.docText()).split('\n').filter((line) => line.startsWith('- [x]'))).toEqual(['- [x] task 120']);
    });
  }

  test('comes back to the same place from the editor, another tab and another theme', async ({ app, page }) => {
    await app.open('/docs/long.md', long());
    await complete(page);
    await page.evaluate(() => window.docdazi.view.navigate(window.docdazi.workbench.tab.outline[110]));
    await expect.poll(() => headingAt(page, 'Part 110')).toBe(18);
    // So that this heading, not the end of the part before, is at the top.
    // The jump corrects itself for a few frames; a wheel, a key or the pointer would end that.
    for (let i = 0; i < 5; i++) await frames(page);
    await page.evaluate(() => { document.querySelector('.p-reader').scrollTop += 10; });
    const near = async (at) => expect.poll(async () => Math.abs((await headingAt(page, 'Part 110')) - at)).toBeLessThanOrEqual(3);
    await page.keyboard.press(`${mod}+3`);
    await expect.poll(() => page.evaluate(() => window.docdazi.view.editor.topLine())).toBeGreaterThanOrEqual(110 * LINES - 1);
    await page.keyboard.press(`${mod}+1`);
    await near(20);
    const at = await headingAt(page, 'Part 110');
    await app.open('/docs/other.md', 'other', { newTab: true });
    await expect(page.locator('.p-doc')).toHaveText('other');
    await page.keyboard.press(`${mod}+PageUp`);
    await near(at);
    await page.evaluate(() => window.docdazi.workbench.prefs.update({ theme: 'dark' }));
    await near(at);
  });

  test('follows the editor beside it, and shows what is typed', async ({ app, page }) => {
    await app.open('/docs/long.md', long());
    await page.keyboard.press(`${mod}+4`);
    // In the frame after the key the view goes to where reading was, then the editor takes the keyboard. A scroll before that is undone.
    await expect(page.locator('.cm-content')).toBeFocused();
    await page.evaluate((line) => window.docdazi.view.editor.scrollToLine(line, true), 100 * LINES);
    await expect.poll(async () => Math.abs((await headingAt(page, 'Part 100')) ?? 999)).toBeLessThan(120);
    await page.evaluate((line) => {
      const { view } = window.docdazi.view.editor;
      const { from } = view.state.doc.line(line + 3);
      view.dispatch({ changes: { from, insert: 'TYPED ' } });
    }, 100 * LINES);
    await expect(page.locator('.p-doc p', { hasText: 'TYPED Paragraph 100' })).toBeVisible();
    await expect.poll(async () => Math.abs((await headingAt(page, 'Part 100')) ?? 999)).toBeLessThan(120);
  });

  test('has its marks beside the blocks on screen, also after they are scrolled to', async ({ app, page }) => {
    const now = long();
    await app.changed('/docs', { '/docs/long.md': [now.replace('Paragraph 0 ', 'Before 0 ').replace('Paragraph 100 ', 'Before 100 '), now] });
    await app.open('/docs/long.md');
    const aligned = (name) => page.evaluate((start) => {
      const node = [...document.querySelectorAll('.p-doc p')].find((item) => item.textContent.startsWith(start));
      if (!node) return null;
      const { top, bottom } = node.getBoundingClientRect();
      return [...document.querySelectorAll('.git-mark')].some((mark) => { const box = mark.getBoundingClientRect(); return Math.abs(box.top - top) < 1 && Math.abs(box.bottom - bottom) < 1; });
    }, name);
    await expect.poll(() => aligned('Paragraph 0 ')).toBe(true);
    // The headings are read in the background.
    await expect.poll(() => page.evaluate(() => window.docdazi.workbench.tab.outline.length)).toBe(160);
    await page.evaluate(() => window.docdazi.view.navigate(window.docdazi.workbench.tab.outline[100]));
    await expect.poll(() => aligned('Paragraph 100 ')).toBe(true);
  });

  test('is printed and exported whole', async ({ app, page }) => {
    await holdRest(page);
    await app.open('/docs/long.md', long());
    expect(await emptyParts(page)).toBeGreaterThan(5);
    const path = await page.evaluate(async () => {
      const { platform, workbench } = window.docdazi;
      platform.saveDialog = async (_, extension) => `/docs/out.${extension}`;
      await workbench.export({ tab: workbench.tab }, 'html');
      return '/docs/out.html';
    });
    const html = await app.file(path);
    expect(html).toContain('Paragraph 159');
    expect(html).not.toMatch(/class="part|data-line/);
  });
});

test.describe('HTML in a page drawn in parts', () => {
  const filler = Array.from({ length: 300 }, (_, i) => `Filler ${i} ${'word '.repeat(40)}`).join('\n\n');

  test('what it holds together stays together', async ({ app, page }) => {
    await app.open('/docs/held.md', `# T\n\n<details open>\n<summary>S</summary>\n\nInside **bold**\n\n\`\`\`js\nlet a;\n\`\`\`\n\n</details>\n\nOutside\n\n${filler}\n\n<p align="center">\n  <kbd>K</kbd>\n</p>\n\nLast[^1]\n\n[^1]: The note.\n`);
    await complete(page);
    await expect(page.locator('.p-doc details .codeblock')).toHaveCount(1);
    await expect(page.locator('.p-doc details p')).toHaveText('Inside bold');
    await expect(page.locator('.p-doc details')).not.toContainText('Outside');
    expect(await page.locator('.p-doc .part').count()).toBeGreaterThan(5);
    await expect(page.locator('.p-doc .footnotes')).toContainText('The note.');
    await page.evaluate(() => document.querySelector('.p-doc .footnote-ref a').click());
    await expect.poll(() => page.evaluate(() => { const { top } = document.querySelector('.p-doc .footnotes li').getBoundingClientRect(); return top > 0 && top < 800; })).toBe(true);
  });

  test('what is left open is read as a whole, and nothing unsafe comes through either way', async ({ app, page }) => {
    const unsafe = '<img src="x" onerror="window.ran=1"><script>window.ran=1</script><a href="javascript:window.ran=1">j</a>\n\n<iframe srcdoc="<script>parent.ran=1</script>"></iframe>\n\n<svg><style><img src=x onerror="window.ran=1"></style></svg>\n\n<math><mtext><table><mglyph><style><img src=x onerror="window.ran=1">\n\n';
    const check = async () => {
      expect(await page.evaluate(() => ({ ran: window.ran, bad: document.querySelectorAll('.p-doc :is(script, iframe, style, [onerror], [href^="javascript"])').length }))).toEqual({ ran: undefined, bad: 0 });
    };
    await app.open('/docs/open.md', `# T\n\n<div align="center">\n\nCentred\n\n${filler}\n\n${unsafe}`);
    await complete(page);
    await expect(page.locator('.p-doc .part')).toHaveCount(1);
    await expect(page.locator('.p-doc div[align="center"]')).toContainText('Filler 299');
    await check();
    // Closed in name only: for the browser the rest is inside.
    await app.open('/docs/self.md', `# T\n\n<div id="self"/>\n\n${filler}\n`);
    await complete(page);
    await expect(page.locator('.p-doc #self')).toContainText('Filler 299');
    await app.open('/docs/closed.md', `# T\n\n${unsafe.split('\n\n').slice(0, 3).join('\n\n')}\n\n${filler}\n`);
    await complete(page);
    expect(await page.locator('.p-doc .part').count()).toBeGreaterThan(5);
    await check();
  });
});

test('a link inside a notebook, which is not drawn in parts, still works', async ({ app, page }) => {
  const cells = [{ cell_type: 'markdown', source: `[go](#the-end)\n\n${'text\n\n'.repeat(80)}## The end\n\n${'more\n\n'.repeat(40)}` }];
  await app.open('/docs/book.ipynb', JSON.stringify({ cells, metadata: {}, nbformat: 4, nbformat_minor: 5 })).catch(() => {});
  await page.locator('.p-doc a', { hasText: 'go' }).click();
  await expect.poll(() => headingAt(page, 'The end')).toBe(18);
});

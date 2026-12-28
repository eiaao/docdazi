import { beforeEach, describe, expect, it, vi } from 'vitest';
import { VersionsOnPage } from '../../src/lib/versionsOnPage.js';
import tables from '../table-cases.json';
import { compareTexts } from '../../src/platform/memory.js';

/** The article for two versions of a file. */
function draw(old, now, { kind = 'markdown', state = 'modified', source = false } = {}) {
  const reader = document.createElement('section');
  const article = document.createElement('article');
  article.className = 'markdown';
  reader.append(article);
  document.body.replaceChildren(reader);
  const page = new VersionsOnPage(article, reader, { act: (job) => job, platform: { assetURL: (path) => path }, invoke: async () => ({}) });
  page.show({ versions: { old, new: now, ...compareTexts(old, now) }, state, kind, path: '/r/a.md', dark: false }, source);
  return { article, page, texts: (selector) => [...article.querySelectorAll(selector)].map((node) => node.textContent.trim()) };
}

beforeEach(() => { for (const name of ['requestAnimationFrame', 'requestIdleCallback', 'cancelIdleCallback']) vi.stubGlobal(name, () => 0); });

describe('two versions on one page', () => {
  it('words that changed stand beside those that were there', () => {
    const { texts } = draw('# T\n\nReady in ten minutes.\n', '# T\n\nReady in five minutes.\n');
    expect(texts('del')).toEqual(['ten']);
    expect(texts('ins')).toEqual(['five']);
    expect(texts('p')).toEqual(['Ready in tenfive minutes.']);
  });

  it('blocks that came or went stand in their place', () => {
    const { article } = draw('one\n\ngone\n\ntwo\n', 'one\n\ntwo\n\nnew\n');
    expect([...article.querySelectorAll('p')].map((node) => [node.textContent, node.classList.contains('taken'), node.classList.contains('fresh')])).toEqual([['one', false, false], ['gone', true, false], ['two', false, false], ['new', false, true]]);
  });

  it('items stay in their list, also inside another', () => {
    const { texts, article } = draw('- a\n  - a1\n  - a2\n- b\n', '- a\n  - a1\n- b\n- c\n');
    expect(texts('li.taken')).toEqual(['a2']);
    expect(texts('li.fresh')).toEqual(['c']);
    expect(article.querySelectorAll(':scope > .part > ul')).toHaveLength(1);
  });

  it('a box that was ticked and an address that is another show both', () => {
    const { article, texts } = draw('- [ ] do it\n\n[here](a.md)\n', '- [x] do it\n\n[here](b.md)\n');
    expect([...article.querySelectorAll('input')].map(({ checked, disabled }) => [checked, disabled])).toEqual([[false, true], [true, true]]);
    expect(texts('p.taken')).toEqual(['here']);
    expect(texts('p.fresh')).toEqual(['here']);
  });

  it('code and what stands before the text go by lines', () => {
    const { texts } = draw('---\ntitle: a\n---\n\n```js\nlet a;\nlet b;\n```\n', '---\ntitle: b\n---\n\n```js\nlet a;\nlet c;\n```\n');
    expect(texts('.version-lines .taken')).toEqual(['title: a', 'let b;']);
    expect(texts('.version-lines .fresh')).toEqual(['title: b', 'let c;']);
  });

  it('a text that is all new, or gone, or has nothing of the other', () => {
    expect(draw('', '# T\n\nx\n', { state: 'added' }).texts('.fresh')).toEqual(['T', 'x']);
    expect(draw('# T\n\nx\n', '', { state: 'deleted' }).texts('.taken')).toEqual(['T', 'x']);
    const { texts } = draw('alpha beta\n\ngamma\n', '# One\n\ntwo\n');
    expect(texts('.taken')).toEqual(['alpha beta', 'gamma']);
    expect(texts('.fresh')).toEqual(['One', 'two']);
  });

  it('cells of a table: changed ones, rows and columns that came or went', () => {
    const { article, texts } = draw('id,old,n\n1,x,10\n2,y,20\n3,z,30\n', 'id,n,new\n1,10,p\n3,33,q\n4,40,r\n', { kind: 'csv' });
    expect(texts('th')).toEqual(['id', 'old', 'n', 'new']);
    expect(texts('th.taken')).toEqual(['old']);
    expect([...article.querySelectorAll('tr')].map((row) => [row.className.replace(' hit', ''), [...row.cells].map((cell) => cell.textContent).join('|')])).toEqual([
      ['', 'id|old|n|new'], ['', '1|x|10|p'], ['taken', '2|y|20|'], ['', '3|z|3033|q'], ['fresh', '4||40|r'],
    ]);
  });

  /** A row as the cases write it: `a→b` a changed cell, `+x` and `-x` in what came or went. */
  const written = (row) => [...row.cells].map((cell) => {
    const [old, now] = [cell.querySelector('del')?.textContent ?? '', [...cell.childNodes].filter((node) => node.localName !== 'del').map((node) => node.textContent).join('')];
    const sign = row.matches('.taken') || cell.matches('.taken') ? '-' : row.matches('.fresh') || cell.querySelector('ins') ? '+' : '';
    if (cell.matches('.other') && !sign) return `${old}→${now}`;
    expect(old).toBe('');
    return now && sign + now;
  }).join('|').replace(/\|+$/, '');
  it.each(tables)('$why', ({ old, new: now, rows }) => {
    const { article, page } = draw(old, now, { kind: 'csv' });
    expect([...article.querySelectorAll('tr')].map(written)).toEqual(rows);
    page.step(1);
    expect(article.querySelector('.current').textContent).not.toBe('');
  });

  it('the next place comes round again', () => {
    const { article, page } = draw('one\n\ntwo\n\nthree\n', 'ONE\n\ntwo\n\nTHREE\n', { source: true });
    const at = () => article.querySelector('.current').textContent;
    const seen = [1, 1, 1, -1, -1].map((by) => { page.step(by); return at(); });
    expect(seen).toEqual(['one', 'three', 'one', 'three', 'one']);
  });
});

import { test as base, expect } from '@playwright/test';

export const mod = 'ControlOrMeta';

/** A page with the app ready and some files in the in-memory disk. */
export const test = base.extend({
  app: async ({ page }, use) => {
    const errors = [];
    page.on('pageerror', (error) => errors.push(error.message));
    await page.goto('/');
    await page.waitForFunction(() => window.docdazi?.workbench.ready);
    const app = {
      page,
      errors,
      async write(path, text) { await page.evaluate(([p, t]) => window.docdazi.platform.writeFile(p, t), [path, text]); },
      async open(path, text, options) {
        if (text !== undefined) await this.write(path, text);
        await page.evaluate(([p, o]) => window.docdazi.workbench.openPath(p, o), [path, options]);
        await expect(page.locator('.p-doc-title')).toHaveText(path.split('/').pop().replace(/\.md$/, ''));
      },
      /** A folder that was looked at, and then changed by another program: `{ path: [before, now] }`, null where there is no file. */
      async changed(folder, files) {
        await page.evaluate(async ([root, list]) => {
          const { platform, workbench } = window.docdazi;
          for (const [path, [before]] of list) if (before !== null) platform.writeFile(path, before);
          await workbench.openFolder(root);
          await workbench.changes.refresh();
          for (const [path, [, now]] of list) if (now === null) platform.externalDelete(path); else platform.externalWrite(path, now);
          platform.folderChanged();
          await workbench.changes.refresh();
        }, [folder, Object.entries(files)]);
      },
      file(path) { return page.evaluate((p) => window.docdazi.platform.file(p)?.text ?? null, path); },
      tabs() { return page.evaluate(() => window.docdazi.workbench.pane.tabs.map((tab) => ({ title: tab.doc.path ?? tab.doc.origin, mode: tab.mode, dirty: tab.doc.dirty }))); },
      editorText() { return page.evaluate(() => window.docdazi.view.editor.view.state.doc.toString()); },
      docText() { return page.evaluate(() => window.docdazi.workbench.doc.text); },
    };
    await use(app);
    expect(errors).toEqual([]);
  },
});

/** A PDF of blank pages with a word and a web link on each. */
export function pdf(pages) {
  const objects = ['<</Type/Catalog/Pages 2 0 R>>', `<</Type/Pages/Count ${pages}/Kids[${Array.from({ length: pages }, (_, i) => `${4 + i * 3} 0 R`).join(' ')}]>>`, '<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>'];
  for (let i = 0; i < pages; i++) {
    const text = `BT /F1 24 Tf 40 340 Td (Page ${i + 1}) Tj ET`;
    objects.push(`<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 400]/Resources<</Font<</F1 3 0 R>>>>/Contents ${5 + i * 3} 0 R/Annots[${6 + i * 3} 0 R]>>`,
      `<</Length ${text.length}>>stream\n${text}\nendstream`, '<</Type/Annot/Subtype/Link/Rect[40 200 140 240]/Border[0 0 0]/A<</S/URI/URI(https://x.test/a)>>>>');
  }
  let file = '%PDF-1.4\n';
  const at = objects.map((object, i) => { const offset = file.length; file += `${i + 1} 0 obj${object}endobj\n`; return offset; });
  const xref = file.length;
  file += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n${at.map((offset) => `${String(offset).padStart(10, '0')} 00000 n \n`).join('')}trailer<</Size ${objects.length + 1}/Root 1 0 R>>\nstartxref\n${xref}\n%%EOF`;
  return `data:application/pdf;base64,${Buffer.from(file, 'latin1').toString('base64')}`;
}

export { expect };

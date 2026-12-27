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

export { expect };

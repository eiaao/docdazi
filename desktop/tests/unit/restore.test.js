// The browser's stand-in takes changes back as the Rust side does: the cases of restore-cases.json, without the line
// endings and marks it does not have.
import { describe, expect, test } from 'vitest';
import { createMemoryPlatform } from '../../src/platform/memory.js';
import cases from '../restore-cases.json';

const plain = (text) => text.replace(/^\ufeff/, '').replaceAll('\r\n', '\n');

describe('the shared cases', () => {
  for (const { why, file, old, new: now, places, whole } of cases) {
    test(why, async () => {
      const path = `/w/${file}`;
      const platform = createMemoryPlatform({ files: { [path]: old } });
      await platform.invoke('unseen_files', { folder: '/w' });
      platform.writeFile(path, plain(now));
      const hash = async () => (await platform.invoke('stat_document', { path })).hash;
      const compared = async () => platform.invoke('compare_seen', { folder: '/w', path, hash: await hash(), text: null });
      const { changes } = await compared();
      expect(changes.length).toBe(places.length);
      const back = async (command, more, wanted) => {
        const done = await platform.invoke(command, { folder: '/w', path, hash: await hash(), encoding: null, ...more });
        expect(platform.file(path).text).toBe(plain(wanted));
        expect(done.compared).toMatchObject({ state: (await compared()).state, changes: (await compared()).changes });
        await platform.invoke('undo_step', { step: done.step });
        expect(platform.file(path).text).toBe(plain(now));
        expect((await compared()).changes).toEqual(changes);
      };
      for (const [i, { back: wanted, rows = [] }] of places.entries()) {
        await back('restore_place', { place: changes[i] }, wanted);
        expect((changes[i].rows ?? []).length).toBe(rows.length);
        for (const [j, row] of rows.entries()) await back('restore_place', { place: changes[i].rows[j] }, row);
      }
      await back('restore_file', {}, whole ?? old);
    });
  }
});

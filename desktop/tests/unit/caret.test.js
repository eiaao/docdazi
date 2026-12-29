// Where a place in a text is in another version of it: the cases of caret-cases.json, which the macOS app has as well.
import { expect, test } from 'vitest';
import { follower } from '../../src/lib/caret.js';
import cases from '../caret-cases.json';

for (const { why, before, after } of cases) {
  test(why, () => {
    const [old, now] = [before.replace('|', ''), after.replace('|', '')];
    const at = follower(old, now)(before.indexOf('|'));
    expect(`${now.slice(0, at)}|${now.slice(at)}`).toBe(after);
  });
}

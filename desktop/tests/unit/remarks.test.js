// What is said about remarks that were handed on, and who can take the next ones.
import { describe, expect, it } from 'vitest';
import { PATIENCE, hasFailed, progressOf, samePath, targetOf } from '../../src/lib/notes.svelte.js';

const T = 1_000_000;
const note = (id, state, more = {}) => ({ id, state, to: 'a', toName: 'A', batch: 'x', at: T, ...more });
const session = (presence, at = T - 60_000, more = {}) => ({ key: 'a', cwd: '/w', presence, at, ...more });
const kind = (notes, sessions, untaken, after = 1000) => progressOf(notes, sessions, untaken, T + after)?.kind;

describe('what became of what was handed on', () => {
  const sent = [note(1, 'sent'), note(2, 'sent')];
  const got = [note(1, 'got'), note(2, 'got')];

  it('is nothing while nothing is under way', () => {
    expect(progressOf([note(1, 'draft'), note(2, 'replied'), note(3, 'copied')], [], [], T)).toBeNull();
  });

  it('is never "received" before the AI said so', () => {
    expect(kind(sent, [session('waiting')], ['x'])).toBe('sending');
    expect(kind(sent, [session('busy')], ['x'])).toBe('queued');
    expect(kind(sent, [session('busy')], [])).toBe('taken');
    expect(kind(got, [session('busy')], [])).toBe('working');
  });

  it('fails when nobody takes it', () => {
    expect(kind(sent, [session('away')], ['x'])).toBe('missed');
    expect(kind(sent, [], ['x'])).toBe('missed');
    expect(kind(sent, [session('waiting')], ['x'], PATIENCE.taken + 1)).toBe('missed');
    // Queued for long, it has waited only since the work was done.
    expect(kind(sent, [session('waiting', T + 500_000)], ['x'], 501_000)).toBe('sending');
  });

  it('fails when it was taken and nothing was said', () => {
    expect(kind(sent, [session('away')], [])).toBe('unconfirmed');
    expect(kind(sent, [session('busy')], [], PATIENCE.confirmed + 1)).toBe('unconfirmed');
    // It came to rest after it had them; just then its word may still be on the way.
    expect(kind(sent, [session('waiting', T + 5_000)], [], 6_000)).toBe('taken');
    expect(kind(sent, [session('waiting', T + 5_000)], [], 30_000)).toBe('unconfirmed');
  });

  it('says when the AI stopped before it answered', () => {
    expect(kind([note(1, 'got'), note(2, 'replied')], [session('away')], [])).toBe('stopped');
    expect(kind(got, [session('waiting', T + 5_000)], [], 30_000)).toBe('stopped');
    expect(kind(got, [session('busy')], [], PATIENCE.working + 1)).toBe('quiet');
    // An answer to another one of them is a sign.
    expect(kind([note(1, 'got'), note(2, 'replied', { at: T + PATIENCE.working })], [session('busy')], [], PATIENCE.working + 1)).toBe('working');
  });

  it('waits a moment after a start', () => {
    expect(kind(sent, [session('unknown')], ['x'])).toBe('looking');
    expect(hasFailed('looking')).toBe(false);
  });
});

describe('who gets them', () => {
  const [a, b] = [session('waiting'), session('busy', T, { key: 'b', cwd: '/w/sub' })];
  it('the only one that works here', () => {
    expect(targetOf([a], undefined, '/w')).toBe(a);
    expect(targetOf([b], undefined, '/w')).toBe(b);
    expect(targetOf([a], undefined, '/w/docs')).toBe(a);
    expect(targetOf([a], undefined, '/w2')).toBeNull();
    expect(targetOf([session('unknown')], undefined, '/w')).toBeNull();
  });
  it('of several only the one that was chosen, while it is there', () => {
    expect(targetOf([a, b], undefined, '/w')).toBeNull();
    expect(targetOf([a, b], 'b', '/w')).toBe(b);
    expect(targetOf([a, { ...b, presence: 'away' }, { ...b, key: 'c' }], 'b', '/w')).toBeNull();
  });
  it('knows a Windows path in any spelling', () => {
    expect(samePath('D:\\W\\a.md', 'd:/w/A.md')).toBe(true);
    expect(samePath('/w/a.md', '/w/A.md')).toBe(false);
    expect(targetOf([session('waiting', T, { cwd: 'd:/w' })], undefined, 'D:\\W')).not.toBeNull();
  });
});

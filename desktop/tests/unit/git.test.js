import { describe, expect, it } from 'vitest';
import cases from '../git-cases.json';
import { MemoryGit } from '../../src/platform/git.js';
import { compareTexts, createMemoryPlatform } from '../../src/platform/memory.js';
import { Workbench } from '../../src/lib/workbench.svelte.js';
import { calls, settle } from './helpers.js';

/** Does the steps of a case. `ids`: by what they are of, `@message` for a commit and `=text` for contents. */
function repository(steps) {
  const disk = new Map();
  const git = new MemoryGit('/r', disk, compareTexts);
  const ids = new Map();
  const write = (files) => { for (const [path, text] of Object.entries(files)) if (text === null) disk.delete(`/r/${path}`); else disk.set(`/r/${path}`, { text }); };
  /** The files on the disk become those of what is checked out. */
  const out = () => { disk.clear(); for (const [path, id] of git.commits.get(git.head).tree) disk.set(`/r/${path}`, { text: git.blobs.get(id) }); };
  const does = {
    commit(message, files, options) { ids.set(`@${message.split('\n')[0]}`, git.commit(message, files, options)); out(); },
    merge(names, message) { ids.set(`@${message}`, git.merge(names, message)); out(); },
    branch(name) { git.checkout(name, { from: git.head }); },
    orphan(name) { git.checkout(name); disk.clear(); },
    checkout(name) { git.checkout(name); out(); },
    tag(name) { git.tags.set(git.head, [name]); },
    remote(name) { git.remotes.set(name, git.head); },
    write,
    detach(name) { git.detached = ids.get(name); out(); },
    shallow(name) { git.shallow.add(ids.get(name)); },
  };
  for (const [step, ...args] of steps) does[step](...args);
  for (const [id, text] of git.blobs) ids.set(`=${text}`, id);
  return { git, ids };
}

describe('the stand-in answers about Git as git_log.rs does', () => {
  for (const { why, do: steps, ask } of cases) {
    it.each(ask.map((one) => [JSON.stringify([one.command, one.folder, one.args]), one]))(`${why}: %s`, (_, { command, folder, args, answer }) => {
      const { git, ids } = repository(steps);
      const given = Object.fromEntries(Object.entries(args).map(([key, value]) => [key, ids.get(value) ?? value]));
      const told = git.answer(command, { folder: folder ? `/r/${folder}` : '/r', ...given });
      for (const [text, id] of git.blobs) ids.set(`=${id}`, text);
      let text = JSON.stringify(told);
      for (const [name, id] of ids) text = text.replaceAll(`"${id}"`, JSON.stringify(name));
      expect(JSON.parse(text)).toEqual(answer);
    });
  }
});

describe('the tab with the history', () => {
  async function start(session = null, files = { '/r/a.md': 'a\n' }) {
    const platform = createMemoryPlatform({ files, session });
    const git = platform.git('/r');
    git.commit('one', { 'a.md': 'a\n' });
    const workbench = new Workbench(platform);
    await workbench.init();
    return { platform, workbench };
  }

  it('is there once, and again after a restart; not without its folder', async () => {
    const { platform, workbench } = await start();
    await workbench.openFolder('/r');
    await workbench.showGitHistory();
    await workbench.newTab?.();
    await workbench.showGitHistory();
    expect(workbench.tabs.filter((tab) => tab.history)).toHaveLength(1);
    const { snapshot } = platform.session();

    const again = await start(snapshot);
    const { tab } = again.workbench;
    expect(tab.doc.origin).toBe('git');
    tab.history.shows(true);
    await settle();
    expect(tab.history.commits.map(({ subject }) => subject)).toEqual(['one']);

    const without = await start(snapshot, {});
    await settle(200);
    expect(without.workbench.tabs.some(({ history }) => history)).toBe(false);
  });

  it('asks for the line and for what the first commit changed side by side, and for no more until the page is there', async () => {
    const platform = createMemoryPlatform({ files: { '/r/a.md': 'three\n' } });
    const git = platform.git('/r');
    git.commit('one', { 'a.md': 'one\n' });
    git.checkout('side', { from: 'main' });
    git.commit('two', { 'a.md': 'two\n' });
    git.checkout('main');
    git.commit('three', { 'a.md': 'three\n' });
    const workbench = new Workbench(platform);
    await workbench.init();
    await workbench.openFolder('/r');
    await workbench.showGitHistory();
    const { history } = workbench.tab;
    const asked = () => platform.state.calls.map(({ cmd }) => cmd).filter((cmd) => /^git_(line|repository|commit|file)$/.test(cmd));
    const held = ['git_line', 'git_repository', 'git_commit'];
    platform.state.calls.length = 0;
    held.forEach((cmd) => platform.hold(cmd));
    history.shows(true);
    await settle();
    expect(asked().sort()).toEqual(['git_commit', 'git_line', 'git_repository']);
    held.forEach((cmd) => platform.resume(cmd));
    await settle(60);
    expect([history.page.entry.path, history.page.versions.new]).toEqual(['a.md', 'three\n']);
    expect(asked()).toHaveLength(3);

    platform.state.calls.length = 0;
    held.forEach((cmd) => platform.hold(cmd));
    history.pick({ name: 'side', remote: false });
    await settle();
    expect(asked().sort()).toEqual(['git_commit', 'git_line']);
    held.forEach((cmd) => platform.resume(cmd));
    await settle(60);
    expect(history.page.versions.new).toBe('two\n');
    expect(asked()).toHaveLength(2);

    platform.state.calls.length = 0;
    history.select(history.commits[1].id);
    await settle(60);
    expect(history.page.versions.new).toBe('one\n');
    expect(asked()).toEqual(['git_commit']);
  });

  it('ends what it asked for when it closes', async () => {
    const { platform, workbench } = await start();
    await workbench.openFolder('/r');
    await workbench.showGitHistory();
    const { history } = workbench.tab;
    platform.hold('git_line');
    history.shows(true);
    await settle();
    await workbench.closeTab();
    expect(calls(platform, 'git_stop').map(({ args }) => args.of)).toEqual([`${history.id}:`]);
  });
});

import { describe, expect, it } from 'vitest';
import cases from '../git-cases.json';
import { MemoryGit } from '../../src/platform/git.js';
import { compareTexts } from '../../src/platform/memory.js';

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

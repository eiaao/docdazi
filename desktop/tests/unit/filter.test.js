import { describe, it, expect } from 'vitest';
import groups from '../filter-cases.json';
import types from '../../src-tauri/src/file_types.json';
import { knownNames } from '../../src/lib/fileTypes.js';
import { countsOf, findIn, listOf, shownOf } from '../../src/platform/filter.js';

const part = (text, parts) => {
  let result = '';
  let at = 0;
  for (let i = 0; i < parts.length; i += 2) {
    result += `${text.slice(at, parts[i])}[${text.slice(parts[i], parts[i] + parts[i + 1])}]`;
    at = parts[i] + parts[i + 1];
  }
  return result + text.slice(at);
};
const marked = (path, [, name, folder]) => {
  const at = path.lastIndexOf('/');
  return at < 0 ? part(path, name) : `${part(path.slice(0, at), folder)}/${part(path.slice(at + 1), name)}`;
};
const filterOf = ({ types: chosen = [], extensions = [], rule = '', hidden = [] }, regex) => ({ types: chosen, extensions, rule, regex, hidden });

describe('the stand-in filters and finds as filter.rs does', () => {
  for (const { files, find, filter } of groups) {
    const list = listOf(files);
    it.each(find)('finds $query $why', ({ query, regex = false, rule_regex: ruleRegex = false, files: wanted, wrong, ...rest }) => {
      const answer = findIn(list, filterOf(rest, ruleRegex), query, regex);
      expect(answer.hits?.map((hit) => marked(files[hit[0]], hit))).toEqual(wanted);
      expect(answer.wrong).toBe(wrong);
    });
    it.each(filter)('shows $rule $types $extensions $hidden $why', ({ regex = false, files: wanted, wrong, ...rest }) => {
      expect(shownOf(list, filterOf(rest, regex))?.map((at) => files[at])).toEqual(wanted);
      expect(countsOf(list, [filterOf(rest, regex)]).filters).toEqual([wrong ? null : wanted.length]);
    });
  }

  it('every kind of file the reader knows by name has a type, and none has two', () => {
    for (const kind of ['extensions', 'names', 'prefixes']) {
      const all = Object.values(types).flatMap((type) => type[kind]);
      expect(all).toHaveLength(new Set(all).size);
    }
    const files = [...knownNames.extensions.map((extension) => `a.${extension}`), ...knownNames.names, ...knownNames.prefixes.map((prefix) => `${prefix}.local`)];
    expect(listOf(files).filter(({ type }) => !type)).toEqual([]);
  });
});

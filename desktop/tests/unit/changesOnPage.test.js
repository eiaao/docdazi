import { describe, it, expect } from 'vitest';
import { pairRows, wordDiff } from '../../src/lib/changesOnPage.js';
import { delimitedRows } from '../../src/lib/fileTypes.js';

describe('what changed inside a place', () => {
  it('words, joined over the one or two that stayed between', () => {
    const words = (text) => text.split('');
    expect(wordDiff(words('试用两周'), words('试用四周'))).toEqual({ old: [[2, 3]], now: [[2, 3]] });
    expect(wordDiff(words('axb'), words('cxd'))).toEqual({ old: [[0, 3]], now: [[0, 3]] });
    expect(wordDiff(words('axyzb'), words('cxyzd'))).toEqual({ old: [[0, 1], [4, 5]], now: [[0, 1], [4, 5]] });
  });

  it('rows are found again by their first cell, in order; else one by one when there are as many', () => {
    expect(pairRows([['a', '1'], ['b', '2'], ['c', '3']], [['a', '9'], ['c', '3'], ['d', '4']])).toEqual([[0, 0], [2, 1]]);
    expect(pairRows([['a', '1']], [['b', '1']])).toEqual([[0, 0]]);
    expect(pairRows([['a', '1'], ['b', '2']], [['c', '1']])).toEqual([]);
    expect(pairRows([['x', '1'], ['x', '2']], [['x', '1'], ['x', '3']])).toEqual([[0, 0], [1, 1]]);
  });

  it('rows of a CSV know their lines, over quoted line breaks and blank lines', () => {
    expect(delimitedRows('a,b\r\n"x\ny",2\n\nz,3', ',').map(({ line }) => line)).toEqual([0, 1, 4]);
  });
});

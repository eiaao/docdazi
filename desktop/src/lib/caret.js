/** How many characters two texts have in common at the beginning (`from`), and at the end after that (`same`). */
export function common(before, after) {
  const most = Math.min(before.length, after.length);
  let from = 0;
  while (from < most && before[from] === after[from]) from++;
  let same = 0;
  while (same < most - from && before[before.length - 1 - same] === after[after.length - 1 - same]) same++;
  return { from, same };
}

const isInCharacter = (text, at) => /^[\ud800-\udbff][\udc00-\udfff]$/.test(text.slice(at - 1, at + 1));

/** Within one line that is now another: what stands on either side stays there. */
function along(before, after, column) {
  const { from, same } = common(before, after);
  if (column <= from) return column;
  if (column >= before.length - same) return column + after.length - before.length;
  const at = Math.min(column, after.length - same);
  return isInCharacter(after, at) ? at - 1 : at;
}

/** Tells where a place in `before` is in `after`: at the same words. The macOS app does the same (Caret.swift). */
export function follower(before, after) {
  const { from, same } = common(before, after);
  // The lines that are not the same, whole.
  const start = from ? before.lastIndexOf('\n', from - 1) + 1 : 0;
  const ending = before.indexOf('\n', before.length - same);
  const end = ending < 0 ? before.length : ending;
  const grown = after.length - before.length;
  return (place) => {
    if (place < start) return place;
    if (place > end) return place + grown;
    const [old, now] = [before.slice(start, end).split('\n'), after.slice(start, end + grown).split('\n')];
    const line = before.slice(start, place).split('\n').length - 1;
    const column = place - start - old.slice(0, line).reduce((sum, text) => sum + text.length + 1, 0);
    // Counted from the nearest line above, or itself, that is there once in both.
    const once = (lines) => {
      const seen = new Map();
      lines.forEach((text, i) => seen.set(text, seen.has(text) ? -1 : i));
      return (text) => seen.get(text) ?? -1;
    };
    const [inOld, inNow] = [once(old), once(now)];
    let to = line;
    for (let i = line; i >= 0; i--) {
      if (!old[i] || inOld(old[i]) < 0 || inNow(old[i]) < 0) continue;
      to = inNow(old[i]) + line - i;
      break;
    }
    to = Math.min(to, now.length - 1);
    return start + now.slice(0, to).reduce((sum, text) => sum + text.length + 1, 0) + along(old[line], now[to], column);
  };
}

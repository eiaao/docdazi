// The menu under the pointer and the place of a file: one of each for the window.

/** `target` is `{ tab }`, `{ path, recent? }` for a file that is read here, `{ node }` for any other, `{ folder, root? }`, `{ recentFolder }`, `{ changes }`, `{ actions: [[label, run], …] }`, or `{ words, target, noteOf }` for what is selected on the page of the tab `noteOf`. */
export const contextMenu = $state({ target: null, x: 0, y: 0 });

/**
 * Whether the last thing pressed was a key for menus. The event itself does not tell in every web view: in WebView2 it
 * looks like one of the mouse, in the middle of what has the focus.
 */
let keyed = false;
window.addEventListener('keydown', ({ key, shiftKey }) => { if (key !== 'Shift') keyed = key === 'ContextMenu' || (key === 'F10' && shiftKey); }, true);
window.addEventListener('pointerdown', () => { keyed = false; }, true);
export const byKeyboard = () => keyed;

export function openMenu(event, target) {
  event.preventDefault();
  Object.assign(contextMenu, { target, x: event.clientX, y: event.clientY });
}

export const filePlace = $state({ tab: null, x: 0, y: 0 });

export function openPlace(event, tab) {
  const box = event.currentTarget.getBoundingClientRect();
  Object.assign(filePlace, { tab, x: box.left, y: box.bottom + 4 });
}

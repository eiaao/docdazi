<script>
  // A table cell beside itself: what it was before when it changed, and the way to write about it.
  import { getContext } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import { canNote } from '../lib/notesOnPage.js';
  import Icon from './Icon.svelte';
  const wb = getContext('wb');
  const view = getContext('view');
  const pane = getContext('pane');
  const { cell } = view;
  const changed = cell.was !== undefined;
  const noted = wb.notes.engaged && canNote(pane.selected.doc);
  function write() {
    const target = view.noteOnCell(cell.element);
    pop.hidePopover();
    if (target) wb.act(wb.notes.write(pane.selected, target)); else wb.notify(t('Aquí no se sabe de qué línea es. Selecciónalo en el código fuente.'));
  }
  let pop = $state();
  // A popover closes by itself on Escape and on a click elsewhere.
  $effect(() => {
    const { left, top, bottom } = view.cell.box;
    pop.showPopover();
    const { width, height } = pop.getBoundingClientRect();
    pop.style.left = `${Math.max(8, Math.min(left, window.innerWidth - width - 8))}px`;
    pop.style.top = `${bottom + 6 + height <= window.innerHeight ? bottom + 6 : Math.max(8, top - height - 6)}px`;
  });
</script>

<div class="cell-pop" popover="auto" bind:this={pop} ontoggle={(event) => { if (event.newState === 'closed') view.cell = null; }}>
  {#if changed}<dl><dt>{t('Antes')}</dt><dd>{cell.was || t('vacío')}</dd><dt>{t('Ahora')}</dt><dd class="now">{cell.now || t('vacío')}</dd></dl>{:else}<div class="now">{cell.now || t('vacío')}</div>{/if}
  {#if noted}<button class="note-button" onclick={write}><Icon name="bubble" size={13} />{t('Escribir una nota')}</button>{/if}
</div>

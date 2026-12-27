<script>
  // What a changed table cell was before, beside it.
  import { getContext } from 'svelte';
  import { t } from '../i18n.svelte.js';
  const view = getContext('view');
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
  <dl><dt>{t('Antes')}</dt><dd>{view.cell.was || t('vacío')}</dd><dt>{t('Ahora')}</dt><dd class="now">{view.cell.now || t('vacío')}</dd></dl>
</div>

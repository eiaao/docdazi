<script>
  // Where a remark is written, beside what it is about. Closing it keeps the words.
  import { getContext, onMount } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import NoteQuote from './NoteQuote.svelte';
  const wb = getContext('wb');
  const { notes } = wb;
  let pop = $state(), field = $state();
  const draft = $derived(notes.book.draft);
  const empty = $derived(!draft?.words.trim());

  onMount(() => {
    const { left, top, bottom } = notes.writing;
    pop.showPopover();
    const { width, height } = pop.getBoundingClientRect();
    const below = bottom + 8;
    pop.style.left = `${Math.max(8, Math.min(left, window.innerWidth - width - 8))}px`;
    // Beside the words where there is room, and always on screen.
    pop.style.top = `${Math.max(8, below + height <= window.innerHeight - 8 ? below : Math.min(top - height - 8, window.innerHeight - height - 8))}px`;
    field.focus();
    field.setSelectionRange(field.value.length, field.value.length);
  });

  function close() { wb.act(notes.close()); wb.view.focus(); }
  async function add() {
    if (!(await notes.add())) { field.focus(); return; }
    // In a narrow pane the column would lie over the text.
    if (wb.panes.at(-1).width >= 600) notes.open = true;
    else if (!notes.open) wb.notify(t('Nota añadida'), { label: t('Ver'), run: async () => { notes.open = true; } });
    window.getSelection().removeAllRanges();
    wb.view.focus();
  }
  function keydown(event) {
    if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); close(); }
    if (event.key === 'Enter' && (event.ctrlKey || event.metaKey) && !event.shiftKey && !event.altKey) { event.preventDefault(); event.stopPropagation(); wb.act(add()); }
  }
</script>

{#if draft}
  <!-- svelte-ignore a11y_no_static_element_interactions -->
  <div class="compose" popover="manual" role="dialog" aria-label={t('Escribir una nota')} tabindex="-1" bind:this={pop} onkeydown={keydown}>
    <NoteQuote note={draft} named />
    <textarea class="note-field" bind:this={field} aria-label={t('Escribir una nota')} placeholder={t('¿Qué debe cambiar la IA?')} value={draft.words} oninput={(event) => notes.type(event.target.value)}></textarea>
    <div class="note-row">
      <button class="note-button primary" disabled={empty} onclick={() => wb.act(add())}>{t('Añadir')}</button>
      <button class="note-button" onclick={close}>{t('Cerrar')}</button>
      <span class="hint">{empty ? 'Ctrl+Enter' : t('Ctrl+Enter la añade; si cierras, queda a medias')}</span>
    </div>
  </div>
{/if}

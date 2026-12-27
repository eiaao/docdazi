<script>
  import { getContext, tick } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import { wordDiff } from '../lib/changesOnPage.js';
  import { isPending } from '../lib/notes.svelte.js';
  import NoteQuote from './NoteQuote.svelte';
  let { note } = $props();
  const wb = getContext('wb');
  const { notes } = wb;
  /** Text being typed into the card: `{ words, more }`, more: asking again. */
  let editing = $state(null);
  let comparing = $state(false);
  let field = $state();
  const place = $derived(notes.placeOf(note));
  const answered = $derived(note.state === 'replied' || note.state === 'copied');
  const changed = $derived(!note.secret && (place?.standing === 'changed' || place?.standing === 'gone'));
  const hint = $derived.by(() => {
    if (!place || note.state === 'solved') return '';
    if (place.missing) return t('El archivo ya no está');
    if (note.secret) return place.standing === 'lost' ? t('El archivo cambió: la línea puede ser otra') : '';
    if (answered && changed) return '';
    if (place.standing === 'gone') return t('Este texto ya no está');
    if (place.standing === 'lost' || !place.quoted || place.standing === 'changed') return t('Este texto ya cambió');
    return '';
  });

  /** Words and what stands between them, so that nothing is lost in between. */
  const pieces = (text) => text.match(/[\p{Script=Latin}\p{M}\p{N}_]+(?:\.\p{N}+)*|\s+|./gsu) ?? [];
  const both = $derived.by(() => {
    if (!comparing || !changed) return null;
    const [old, now] = [pieces(place.was), pieces(place.now)];
    const found = wordDiff(old, now) ?? { old: [], now: [] };
    const cut = (list, stretches) => {
      const parts = [];
      let at = 0;
      for (const [from, to] of [...stretches, [list.length, list.length]]) { parts.push({ text: list.slice(at, from).join('') }, { text: list.slice(from, to).join(''), marked: true }); at = to; }
      return parts.filter(({ text }) => text);
    };
    return { old: cut(old, found.old), now: cut(now, found.now) };
  });

  async function edit(more) {
    editing = { words: more ? '' : note.messages.at(-1).text, more };
    await tick();
    field.focus();
  }
  async function save() {
    const words = editing.words.trim();
    if (!words) { field.focus(); return; }
    await (editing.more ? notes.askAgain(note.id, words) : notes.edit(note.id, words));
    editing = null;
    comparing = false;
  }
  function keydown(event) {
    if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); editing = null; }
    if (event.key === 'Enter' && (event.ctrlKey || event.metaKey) && !event.shiftKey) { event.preventDefault(); event.stopPropagation(); wb.act(save()); }
  }
</script>

<div class="note" class:current={notes.current === note.id} data-note={note.id} data-state={note.state}>
  <button class="note-place" data-tip={t('Ir a este lugar')} onclick={() => wb.act(notes.goTo(note))}><NoteQuote {note} number={String(note.id)} />{#if hint}<span class="hint">{hint}</span>{/if}</button>
  <!-- Plain text, whoever wrote it. -->
  {#each note.messages as message, i (i)}
    <div class="note-message" class:ai={message.ai}><span class="who">{message.ai ? 'AI' : t('Tú')}</span>{message.text}</div>
  {/each}
  {#if both}
    <div class="note-compare">
      <div class="old"><small>{t('Al enviarla')}</small>{#each both.old as { text, marked }, i (i)}{#if marked}<del>{text}</del>{:else}{text}{/if}{:else}{t('vacío')}{/each}</div>
      <div class="new"><small>{t('Ahora')}</small>{#each both.now as { text, marked }, i (i)}{#if marked}<ins>{text}</ins>{:else}{text}{/if}{:else}{t('vacío')}{/each}</div>
    </div>
  {/if}
  {#if editing}
    <textarea class="note-field" bind:this={field} bind:value={editing.words} aria-label={editing.more ? t('¿Qué falta por cambiar?') : t('Editar la nota')} placeholder={t('¿Qué falta por cambiar?')} onkeydown={keydown}></textarea>
    <div class="note-row"><button class="note-button primary" data-tip="Ctrl+Enter" onclick={() => wb.act(save())}>{editing.more ? t('Añadir') : t('Guardar')}</button><button class="note-button" onclick={() => { editing = null; }}>{t('Cancelar')}</button></div>
  {:else if !isPending(note)}
    <div class="note-row">
      {#if note.state === 'draft'}
        <button class="note-button" onclick={() => wb.act(edit(false))}>{t('Editar')}</button>
        <button class="note-button" onclick={() => wb.act(notes.remove(note.id))}>{t('Borrar')}</button>
      {:else if note.state === 'solved'}
        <button class="note-button" onclick={() => wb.act(notes.reopen(note.id))}>{t('Reabrir')}</button>
        <button class="note-button" onclick={() => wb.act(notes.remove(note.id))}>{t('Borrar')}</button>
      {:else}
        {#if changed}<button class="note-button" class:active={comparing} aria-pressed={comparing} onclick={() => { comparing = !comparing; }}>{t('Comparar')}</button>{/if}
        <button class="note-button" onclick={() => wb.act(notes.solve(note.id))}>{t('Resuelta')}</button>
        <button class="note-button" onclick={() => wb.act(edit(true))}>{t('Pedir más')}</button>
      {/if}
    </div>
  {/if}
</div>

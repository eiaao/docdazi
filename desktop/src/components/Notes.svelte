<script>
  // The remarks, beside the text: what waits for the user first, and at the foot who they go to.
  import { getContext, tick } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import { hasFailed, isPending } from '../lib/notes.svelte.js';
  import Icon from './Icon.svelte';
  import NoteCard from './NoteCard.svelte';
  import NoteQuote from './NoteQuote.svelte';
  let { over = false } = $props();
  const wb = getContext('wb');
  const { notes } = wb;
  let list = $state();
  let solvedOpen = $state(false);
  const groups = $derived([
    ['Por revisar', notes.mine.filter(({ state }) => state === 'replied')],
    ['Sin enviar', notes.drafts],
    ['Copiadas para la IA', notes.mine.filter(({ state }) => state === 'copied')],
    ['Enviadas a la IA', notes.mine.filter(isPending)],
  ].filter(([, own]) => own.length));
  const solved = $derived(notes.mine.filter(({ state }) => state === 'solved'));
  const { progress, sessions, target } = $derived(notes);
  const unfinished = $derived(notes.book.draft?.words.trim() && !notes.writing ? notes.book.draft : null);
  const count = $derived(notes.drafts.length);

  // What takes a while is told by the clock.
  $effect(() => {
    if (!progress) return;
    const timer = setInterval(() => { notes.now = Date.now(); }, 5000);
    return () => clearInterval(timer);
  });
  $effect(() => {
    const id = notes.current;
    void notes.mine;
    if (id !== null) tick().then(() => list?.querySelector(`[data-note="${id}"]`)?.scrollIntoView({ block: 'nearest' }));
  });

  const state = $derived.by(() => {
    if (!progress) return null;
    const { kind, left, name } = progress;
    const each = left === 1;
    return {
      looking: ['busy', t('Buscando a %s…', name)],
      sending: ['busy', t('Enviadas. Esperando a que %s las reciba…', name)],
      queued: ['busy', t('En cola: %s está trabajando y las recibirá al terminar', name)],
      taken: ['busy', t('Enviadas. Esperando a que %s confirme que las recibió…', name)],
      working: ['busy', each ? t('Recibidas. La IA está en ello: queda 1') : t('Recibidas. La IA está en ello: quedan %d', left)],
      missed: ['bad', each ? t('No llegó: %s ya no está esperando. La nota sigue aquí.', name) : t('No llegaron: %s ya no está esperando. Las %d notas siguen aquí.', name, left)],
      unconfirmed: ['bad', each ? t('%s no ha confirmado que la recibió. La nota sigue aquí.', name) : t('%s no ha confirmado que las recibió. Las %d notas siguen aquí.', name, left)],
      stopped: ['bad', each ? t('La IA se detuvo y falta 1 respuesta') : t('La IA se detuvo y faltan %d respuestas', left)],
      quiet: ['bad', t('Hace 10 minutos que la IA no da señales. Faltan: %d', left)],
    }[kind];
  });
  const failed = $derived(!!progress && hasFailed(progress.kind));
</script>

{#snippet pick()}
  <select class="note-target" aria-label={t('A qué IA enviarlas')} value={target?.key ?? ''} onchange={(event) => { if (event.target.value) wb.act(notes.choose(event.target.value)); }}>
    <option value="">{t('Elige una IA…')}</option>
    {#each sessions as session (session.key)}<option value={session.key}>{notes.nameOf(session)}</option>{/each}
  </select>
{/snippet}

{#snippet copy(label, primary)}<button class="note-button wide" class:primary onclick={() => wb.act(notes.copy())} data-tip={primary ? 'Ctrl+Shift+Enter' : null}>{label}</button>{/snippet}

<aside class="p-notes" class:over aria-label={t('Notas')}>
  <div class="outline-head">
    <span class="section-label">{t('NOTAS')}</span><span class="spacer"></span>
    <button class="p-notes-close icon-button tiny" data-tip={t('Ocultar las notas')} aria-label={t('Ocultar las notas')} onclick={() => { notes.open = false; }}><Icon name="close" size={12} /></button>
  </div>
  <div class="note-list" bind:this={list}>
    {#if unfinished}
      <h3 class="note-group">{t('A medias')}</h3>
      <div class="note unfinished"><NoteQuote note={unfinished} named /><div class="note-message">{unfinished.words}</div>
        <div class="note-row">
          <button class="note-button" onclick={(event) => { const { left, top, bottom } = event.currentTarget.closest('.note').getBoundingClientRect(); notes.writing = { left, top, bottom }; }}>{t('Seguir escribiendo')}</button>
          <button class="note-button" onclick={() => wb.act(notes.drop())}>{t('Descartar')}</button>
        </div>
      </div>
    {/if}
    {#each groups as [title, own] (title)}
      <h3 class="note-group">{t(title)}<span class="count">{own.length}</span></h3>
      {#each own as note (note.id)}<NoteCard {note} />{/each}
    {:else}
      {#if !unfinished && !solved.length}<p class="empty">{t('Selecciona un texto o haz clic en una celda para escribir una nota.')}</p>{/if}
    {/each}
    {#if solved.length}
      <button class="note-group" aria-expanded={solvedOpen} onclick={() => { solvedOpen = !solvedOpen; }}><span class="chevron" class:closed={!solvedOpen}><Icon name="chevron" size={10} /></span>{t('Resueltas')}<span class="count">{solved.length}</span></button>
      {#if solvedOpen}{#each solved as note (note.id)}<NoteCard {note} />{/each}{/if}
    {/if}
    {#if notes.elsewhere > 0}<p class="empty">{t('En otras carpetas hay más notas: %d', notes.elsewhere)}</p>{/if}
  </div>
  {#if progress || count}
    <div class="note-foot">
      {#if progress}
        <div class="note-state" role="status"><span class="dot {state[0]}"></span><span>{state[1]}{#if count && !failed}. {count === 1 ? t('La nota nueva se enviará después') : t('Las %d notas nuevas se enviarán después', count)}{/if}</span></div>
        {#if failed}
          {#if sessions.length}
            {#if sessions.length > 1 || !target}{@render pick()}{/if}
            <div class="note-row"><button class="note-button wide primary" disabled={!target} data-tip="Ctrl+Shift+Enter" onclick={() => wb.act(notes.send())}>{t('Enviar otra vez')}</button>{@render copy(t('Copiar para la IA'), false)}</div>
          {:else}{@render copy(t('Copiar para la IA'), true)}{/if}
        {/if}
      {:else if sessions.length}
        {#if sessions.length > 1 || !target}{@render pick()}{/if}
        {#if target}<div class="note-state" role="status"><span class="dot live"></span><span>{target.presence === 'busy' ? t('%s está trabajando: las recibirá al terminar', target.name) : t('%s espera tus notas', target.name)}</span></div>{/if}
        <button class="note-button wide primary" disabled={!target} data-tip="Ctrl+Shift+Enter" onclick={() => wb.act(notes.send())}>{count === 1 ? t('Enviar 1 nota a la IA') : t('Enviar %d notas a la IA', count)}</button>
      {:else}
        <div class="note-state" role="status"><span class="dot"></span><span>{notes.looking ? t('Mirando si hay una IA esperando…') : t('Ninguna IA está esperando. Cópialas y pégalas en tu conversación con la IA.')}</span></div>
        {@render copy(count === 1 ? t('Copiar 1 nota para la IA') : t('Copiar %d notas para la IA', count), true)}
        <button class="note-link" onclick={() => { notes.connecting = true; }}>{t('Que la IA las reciba sola…')}</button>
      {/if}
    </div>
  {/if}
</aside>

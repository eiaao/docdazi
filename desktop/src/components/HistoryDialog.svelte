<script>
  // Earlier versions of a file, what changed since each one, and a way back.
  import { getContext, onMount, untrack } from 'svelte';
  import { t, currentLanguage } from '../i18n.svelte.js';
  import { titleOf } from '../lib/workbench.svelte.js';
  import { fileName } from '../lib/fileTypes.js';
  import { lineDiff } from '../lib/versions.js';
  import VirtualList from './VirtualList.svelte';
  const wb = getContext('wb');
  const file = untrack(() => wb.historyOf);
  const { path, tab } = file;
  let dialog = $state();
  /** `{ secret, left, versions }`: nothing is kept of a file with keys; `left` tells why something of it still is. */
  let history = $state.raw(null);
  /** `{ time, text }` of the version looked at. */
  let chosen = $state.raw(null);
  let onlyChanges = $state(true);
  // What cannot be read as text has nothing to be compared with.
  const lines = $derived(chosen ? lineDiff(chosen.text, tab ? tab.doc.text : chosen.text).map((line, id) => ({ ...line, id })) : []);
  const shown = $derived(tab && onlyChanges ? lines.filter(({ kind }) => kind !== 'same') : lines);

  onMount(() => {
    dialog.showModal();
    wb.act((async () => {
      history = await wb.invoke('file_versions', { path });
      if (history.versions.length) await choose(history.versions[0].time);
    })());
  });

  async function choose(time) { chosen = { time, text: await wb.invoke('version_text', { path, time }) }; }

  const moment = $derived(new Intl.DateTimeFormat(currentLanguage(), { dateStyle: 'medium', timeStyle: 'short' }));
  function ago(time) {
    const format = new Intl.RelativeTimeFormat(currentLanguage(), { numeric: 'auto' });
    const minutes = Math.round((time - Date.now()) / 60_000);
    if (minutes > -60) return format.format(minutes, 'minute');
    if (minutes > -24 * 60) return format.format(Math.round(minutes / 60), 'hour');
    return format.format(Math.round(minutes / 60 / 24), 'day');
  }

  function restore() {
    const version = chosen;
    dialog.close();
    wb.act(wb.restoreVersion(file, version));
  }
</script>

{#snippet line({ kind, text })}
  <div class="diff-line {kind}"><span class="sign">{kind === 'added' ? '+' : kind === 'removed' ? '−' : ''}</span>{text}</div>
{/snippet}

<dialog id="history" bind:this={dialog} onclose={() => { wb.historyOf = null; }}>
  <div class="history-head">
    <h2>{t('Historial de versiones')}</h2><span class="muted">{tab ? titleOf(tab.doc) : fileName(path)}</span><span class="spacer"></span>
    {#if tab}<label><input type="checkbox" bind:checked={onlyChanges}>{t('Solo cambios')}</label>{/if}
  </div>
  {#if history?.versions.length}
    <div class="history-body">
      <div class="history-list">
        {#each history.versions as { time } (time)}
          <button class:active={chosen?.time === time} onclick={() => wb.act(choose(time))}><span>{moment.format(time)}</span><span class="where">{ago(time)}</span></button>
        {/each}
      </div>
      <div class="history-diff">
        {#if chosen}
          <VirtualList items={shown} height={19} key={({ id }) => id} row={line}>
            {#snippet empty()}<p class="picker-empty">{t('Igual al documento actual.')}</p>{/snippet}
          </VirtualList>
        {/if}
      </div>
    </div>
  {:else if history?.secret}
    <p class="picker-empty">{t('Este archivo puede contener contraseñas o claves, así que no se guardan versiones anteriores.')}</p>
    {#if history.left}<p class="picker-empty">{t('No se pudieron borrar las versiones anteriores de un archivo con claves. Se intentará de nuevo al abrirlo o al iniciar DocDazi.')} ({history.left})</p>{/if}
  {:else if history}
    <p class="picker-empty">{t('Todavía no hay versiones anteriores. DocDazi guarda una antes de cada guardado, cada pocos minutos.')}</p>
  {/if}
  <div class="dialog-foot">
    <button onclick={() => dialog.close()}>{t('Cerrar')}</button><span class="spacer"></span>
    <button class="default" id="history-restore" disabled={!chosen} onclick={restore}>{t('Restaurar esta versión')}</button>
  </div>
</dialog>

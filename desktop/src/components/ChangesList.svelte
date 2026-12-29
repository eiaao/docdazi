<script>
  // The files other programs changed since the user looked at them. Not there while there are none.
  import { getContext } from 'svelte';
  import { SvelteSet } from 'svelte/reactivity';
  import { t } from '../i18n.svelte.js';
  import Icon from './Icon.svelte';
  import { fileName, iconOf, kindOfName } from '../lib/fileTypes.js';
  import { openMenu } from '../lib/contextMenu.svelte.js';
  import { reasonOf, wholeOf } from '../lib/changes.svelte.js';
  /** Past this many files they are listed by folder. */
  const MANY = 200;
  const wb = getContext('wb');
  const { changes } = wb;
  const open = $derived(wb.prefs.values.changesOpen);
  const opened = new SvelteSet();
  const folderOf = (path) => { const inside = wb.folder?.relative(path) ?? path; return inside.slice(0, Math.max(0, inside.lastIndexOf('/'))); };
  // A name shared by two files also shows its folder.
  const names = $derived(Map.groupBy(changes.files, ({ path }) => fileName(path)));
  const groups = $derived(changes.files.length > MANY ? [...Map.groupBy(changes.files, ({ path }) => folderOf(path))] : null);

  function what({ state, count, why }) {
    if (state === 'new') return t('Nuevo');
    if (state === 'deleted') return t('Eliminado');
    if (state === 'renamed') return t('Otro nombre');
    if (why) return t('Cambió');
    if (count === null) return t('Reescrito');
    return count === 0 ? t('Espacios') : count === 1 ? t('1 cambio') : t('%d cambios', count);
  }
  function menu(event, { path, state, why }) {
    const whole = wholeOf(state, why);
    if (whole) openMenu(event, { actions: [[whole, () => changes.restoreFile(path, state)]] });
  }
  const hint = (file) => [file.path, file.from && `← ${file.from}`, file.why && reasonOf(file.why)].filter(Boolean).join('\n');
</script>

{#snippet row(file)}
  <button class="change-row" class:active={wb.tab?.lines.path === file.path} data-state={file.state} title={hint(file)} onclick={() => wb.act(changes.open(file))} oncontextmenu={(event) => menu(event, file)}>
    <Icon name={iconOf(kindOfName(file.path) ?? 'text')} size={13} /><span class="name">{fileName(file.path)}</span>
    {#if !groups && names.get(fileName(file.path)).length > 1}<span class="folder">{folderOf(file.path).split('/').pop()}</span>{/if}
    <span class="what">{what(file)}</span>
  </button>
{/snippet}

{#if changes.files.length}
  <div id="changes-block" class="sidebar-block">
    <div class="disclosure-line" role="presentation" oncontextmenu={(event) => openMenu(event, { changes: true })}>
      <button class="disclosure" aria-expanded={open} title={t('Archivos que cambiaron otros programas desde la última vez que los viste')} onclick={() => wb.act(wb.prefs.update({ changesOpen: !open }))}>
        <span class="chevron" class:closed={!open}><Icon name="chevron" size={10} /></span><span class="name">{t('CAMBIOS')}</span><span class="count fresh">{changes.files.length}</span>
      </button>
    </div>
    {#if open}
      {#if changes.switched || groups}
        <div class="changes-note"><span>{changes.switched ? t('Cambiaste de rama') : t('Son muchos cambios')}</span><button id="changes-see-all" onclick={() => wb.act(changes.seeAll())}>{t('Marcar todo como visto')}</button></div>
      {/if}
      <div id="changes" class="block-list">
        {#if groups}
          {#each groups as [folder, files] (folder)}
            {const shown = $derived(opened.has(folder))}
            <button class="change-row folder-row" aria-expanded={shown} title={folder} onclick={() => { if (!opened.delete(folder)) opened.add(folder); }}>
              <span class="chevron" class:closed={!shown}><Icon name="chevron" size={10} /></span><span class="name">{folder || '/'}</span><span class="what">{files.length === 1 ? t('1 archivo') : t('%d archivos', files.length)}</span>
            </button>
            {#if shown}{#each files as file (file.path)}{@render row(file)}{/each}{/if}
          {/each}
        {:else}
          {#each changes.files as file (file.path)}{@render row(file)}{/each}
        {/if}
      </div>
    {/if}
  </div>
{:else if changes.finished}
  <div id="changes-block" class="sidebar-block all-seen"><Icon name="done" size={13} />{t('Ya viste todos los cambios')}</div>
{/if}

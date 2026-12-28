<script>
  import { getContext } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import { offersOutline, titleOf } from '../lib/workbench.svelte.js';
  import Icon from './Icon.svelte';
  import { extensionOf, hasNoText, iconOf } from '../lib/fileTypes.js';
  import { openMenu, openPlace } from '../lib/contextMenu.svelte.js';
  import { hasSlides } from '../lib/slides.js';
  let { actions } = $props();
  const wb = getContext('wb');
  const view = getContext('view');
  const pane = getContext('pane');
  const tab = $derived(pane.selected);
  const doc = $derived(tab?.doc);
  // The sidebar button belongs to the first pane, what every pane shares to the last.
  const first = $derived(wb.panes[0] === pane || wb.focusMode);
  const last = $derived(wb.panes.at(-1) === pane || wb.focusMode);
  const blank = $derived(!!doc && hasNoText(doc));
  const extension = $derived(blank || doc?.link ? '' : doc?.path ? extensionOf(doc.path) : 'md');
  const viewer = $derived(doc?.viewer);
  const script = $derived(!!doc && !!wb.scriptShellOf(doc));
  const slides = $derived(!!doc && hasSlides(doc));
  const copied = $derived(!!tab?.copied);
  const copyLabel = $derived(copied ? t('Copiado') : t(doc?.tail ? 'Copiar la parte cargada, el final del registro' : 'Copiar todo el texto'));
  // The column beside the text has room for one of the two.
  const noted = $derived(last && wb.notes.any);
  const outline = $derived(wb.prefs.values.outline && !(last && wb.notes.open));
  function showOutline() {
    if (last && wb.notes.open) { wb.notes.open = false; if (wb.prefs.values.outline) return; }
    wb.act(wb.prefs.update({ outline: !outline }));
  }
  const notesLabel = $derived(wb.notes.open ? t('Ocultar las notas') : t('Mostrar las notas'));
  const outlineLabel = $derived(outline ? t('Ocultar el esquema') : t('Mostrar el esquema'));
  const modes = [['read', 'book', 'Lectura', 'Ctrl+1'], ['edit', 'pencil', 'Editor', 'Ctrl+2'], ['source', 'code', 'Código', 'Ctrl+3'], ['split', 'split', 'Dividida', 'Ctrl+4']];
</script>

<header class="p-toolbar">
  <button class="p-sidebar-button icon-button" hidden={!first} data-tip="{t('Mostrar u ocultar la barra lateral')} · Ctrl+\" aria-label={t('Mostrar u ocultar la barra lateral')} onclick={actions.toggleSidebar}><Icon name="sidebar" /></button>
  <div class="title" role="presentation" oncontextmenu={(event) => openMenu(event, { tab })} onclick={(event) => { if (!blank) openPlace(event, tab); }}>
    <span class="muted"><Icon name={iconOf(doc?.kind ?? 'markdown')} /></span><span class="p-doc-title">{doc ? titleOf(doc) : ''}</span>
    <span class="p-dirty-dot" hidden={!doc?.dirty}></span><span class="ext" hidden={doc?.dirty || !extension}>.{extension}</span>
  </div>
  <div class="spacer"></div>
  <div class="p-modes segmented" hidden={doc?.readOnly || blank}>
    {#each modes as [mode, iconName, label, keys] (mode)}
      <button data-mode={mode} hidden={mode === 'edit' && (doc?.kind !== 'markdown' || !!doc?.fixed)} class:active={tab?.mode === mode} aria-pressed={tab?.mode === mode} data-tip="{t(label)} · {keys}" aria-label={t(label)}
        onclick={() => view.setMode(mode)}><Icon name={iconName} /><span class="label">{t(label)}</span></button>
    {/each}
  </div>
  <button class="p-run-button icon-button" hidden={!script} data-tip="{t('Ejecutar')} · Ctrl+Alt+R" aria-label={t('Ejecutar')} onclick={() => wb.act(wb.runScript(tab))}><Icon name="play" /></button>
  <button class="p-present-button icon-button" hidden={!slides} data-tip="{t('Presentar')} · Ctrl+Alt+Enter" aria-label={t('Presentar')} onclick={() => wb.present(tab)}><Icon name="present" /></button>
  <button class="p-find-button icon-button" hidden={blank || !!viewer} data-tip="{t('Buscar')} · Ctrl+F" aria-label={t('Buscar')} onclick={() => view.showFind()}><Icon name="search" /></button>
  <button class="p-copy-button icon-button" class:active={copied} hidden={blank || !!viewer} data-tip={copied ? copyLabel : `${copyLabel} · Ctrl+Shift+C`} aria-label={copyLabel} onclick={() => wb.act(wb.copyAll(tab))}><Icon name={copied ? 'done' : 'copy'} /></button>
  {#if noted}
    <button class="p-notes-button" class:active={wb.notes.open} aria-pressed={wb.notes.open} data-tip={wb.notes.answered ? `${notesLabel} · ${t('Por revisar')}: ${wb.notes.answered}` : notesLabel} aria-label={notesLabel} onclick={() => { wb.notes.open = !wb.notes.open; }}><Icon name="bubble" /><span class="label">{t('Notas')}</span>{#if wb.notes.count}<span class="count" class:fresh={wb.notes.answered > 0}>{wb.notes.count}</span>{/if}</button>
  {/if}
  <button class="p-outline-button icon-button" class:active={outline} hidden={!offersOutline(tab)} aria-pressed={outline} data-tip={outlineLabel} aria-label={outlineLabel} onclick={showOutline}><Icon name="outline" /></button>
  {#if viewer}
    <button class="p-open-button icon-button" data-tip={t('Abrir con la aplicación predeterminada')} aria-label={t('Abrir con la aplicación predeterminada')} onclick={() => wb.act(wb.invoke('open_with_system', { path: doc.path }))}><Icon name="external" /></button>
  {/if}
  {#if viewer === 'image' || viewer === 'pdf'}
    <div class="zoom p-viewer-zoom">
      {#each [['zoomOut', 'Reducir', 'Ctrl+−', () => tab.viewer?.zoom(-1)], ['fit', 'Ajustar a la ventana', 'Ctrl+0', () => tab.viewer?.fit()], ['zoomIn', 'Ampliar', 'Ctrl++', () => tab.viewer?.zoom(1)]] as [iconName, label, keys, run] (iconName)}
        <button data-tip="{t(label)} · {keys}" aria-label={t(label)} onclick={run}><Icon name={iconName} /></button>
      {/each}
    </div>
  {/if}
  <div class="zoom" hidden={!last || !!viewer}>
    <button class="p-zoom-out" data-tip="{t('Reducir texto')} · Ctrl+−" aria-label={t('Reducir texto')} onclick={() => actions.zoom(-1)}>A−</button><button class="p-zoom-reset" data-tip="{t('Tamaño original')} · Ctrl+0" aria-label={t('Tamaño original')} onclick={() => actions.zoom(0)}>{wb.prefs.values.fontSize}</button><button class="p-zoom-in" data-tip="{t('Aumentar texto')} · Ctrl++" aria-label={t('Aumentar texto')} onclick={() => actions.zoom(1)}>A+</button>
  </div>
  <button class="p-pin-button icon-button" class:active={wb.floating} hidden={!last} aria-pressed={wb.floating} data-tip={t('Mantener encima')} aria-label={t('Mantener encima')} onclick={() => wb.act(wb.setFloating(!wb.floating))}><Icon name="pin" /></button>
  <button class="p-settings-button icon-button" hidden={!last} data-tip="{t('Preferencias')} · Ctrl+," aria-label={t('Preferencias')} onclick={actions.openSettings}><Icon name="sliders" /></button>
</header>

<script>
  import { getContext, untrack } from 'svelte';
  import { SvelteMap } from 'svelte/reactivity';
  import { t, currentLanguage } from '../i18n.svelte.js';
  import FilterMenu from './FilterMenu.svelte';
  import Icon from './Icon.svelte';
  import PopMenu from './PopMenu.svelte';
  import VirtualList from './VirtualList.svelte';
  import { startDrag } from '../lib/drag.js';
  import { openMenu } from '../lib/contextMenu.svelte.js';
  import { folderName, generatedFolders, gitLabels } from '../lib/folder.svelte.js';
  import { iconOf, kindOfName } from '../lib/fileTypes.js';
  import { typeNames } from '../lib/filters.js';
  import { merged } from '../lib/merged.js';
  let { openFolder } = $props();
  const wb = getContext('wb');
  // Keyed by folder in Sidebar.svelte.
  const { folder } = wb;
  const prefs = $derived(wb.prefs.values);
  const active = $derived(prefs.allFiles || prefs.showHidden || (prefs.hideIgnored && !!folder?.git?.canHideIgnored) || !!folder?.filtered);
  /** Folders the user opened (true) or closed (false). */
  const chosen = new SvelteMap();
  let query = $state('');
  let regex = $state(false);
  let choosing = $state(false);
  let width = $state(0);

  const rows = $derived.by(() => {
    const result = [];
    const current = wb.doc?.path ?? '';
    const walk = (nodes, depth) => {
      for (const node of nodes) {
        const open = !!node.children && (chosen.get(node.path)
          ?? ((depth === 0 && !generatedFolders.includes(node.name)) || /^[\\/]/.test(current.startsWith(node.path) ? current.slice(node.path.length) : '')));
        result.push({ node, depth, open });
        if (open) walk(node.children, depth + 1);
      }
    };
    walk(folder.tree, 0);
    return result;
  });
  // Every open level shares a quarter of the row, so names deep down stay readable.
  const indent = $derived(Math.min(14, width / (4 * Math.max(1, rows.reduce((most, row) => Math.max(most, row.depth), 0)))));

  /** What is looked for, in which files. */
  const wanted = $derived(folder && query.trim() ? { query, regex, all: folder.all, filter: folder.filter } : null);
  /** The last answer: `{ wanted, files, hits, wrong }`, the hits as filter.rs gives them. It stays until the next is there. */
  let found = $state.raw(null);
  const searching = $derived(!!wanted && !!found);
  const search = merged(async () => {
    const asked = wanted;
    if (!asked) return;
    const { files, answer } = await folder.ask('find_files', { filter: asked.filter, query: asked.query, regex: asked.regex });
    if (wanted) found = { wanted: asked, files, hits: answer.hits ?? [], wrong: answer.wrong };
  });
  $effect(() => { if (wanted) untrack(() => wb.act(search())); else found = null; });

  const number = (value) => value.toLocaleString(currentLanguage());
  const note = $derived.by(() => {
    if (!searching || !found.hits.length) return '';
    const many = found.hits.length === 1 ? t('1 archivo encontrado') : t('%s archivos encontrados', number(found.hits.length));
    return folder.filtered ? `${many} · ${t('solo entre los filtrados')}` : many;
  });
  const chosenNow = $derived.by(() => {
    if (!folder?.filtered) return '';
    const { types, extensions, rule, hidden } = folder.filter;
    const kinds = [...types.map((type) => t(typeNames[type])), ...extensions.map((extension) => `.${extension}`)].join(', ');
    return folder.saved ?? [kinds, rule.trim(), hidden.length ? `${t('sin')} ${hidden.join(', ')}` : ''].filter(Boolean).join(' · ');
  });

  /** A text in pieces, `{ text, hit }`; `parts`: start, length, start, length… */
  function pieces(text, parts) {
    const result = [];
    let at = 0;
    for (let i = 0; i < parts.length; i += 2) {
      const end = parts[i] + parts[i + 1];
      result.push({ text: text.slice(at, parts[i]) }, { text: text.slice(parts[i], end), hit: true });
      at = end;
    }
    return [...result, { text: text.slice(at) }];
  }

  function open(node, event) {
    if (node.open === 'reader') wb.act(wb.openPath(node.path, { newTab: event.ctrlKey || event.metaKey }));
    else if (node.open === 'system') wb.act(wb.invoke('open_with_system', { path: node.path }));
    else wb.act(wb.invoke('reveal_in_folder', { path: node.path }));
  }

  function hint(node, git) {
    const action = { reader: t('Ctrl+clic para abrir en una pestaña nueva'), system: t('Abrir con la aplicación predeterminada'), reveal: t('Mostrar en la carpeta') }[node.open];
    return `${node.path}${git ? ` · Git: ${t(gitLabels[git][1])}` : ''}\n${action}`;
  }

  function searchKey(event) {
    if (event.key === 'Enter' && !event.isComposing && wanted) wb.act(openFirst(event));
    else if (event.key === 'Escape') query = '';
  }

  /** Of what is typed now, which may not have been answered yet. */
  async function openFirst(event) {
    if (found?.wanted !== wanted) await search();
    if (found?.hits.length) open(found.files[found.hits[0][0]].node, event);
  }

  // The answer to a filter the user just changed, in every window.
  const filter = (patch) => wb.act(wb.prefs.update(patch));
  let lastFilter = `${wb.prefs.values.allFiles} ${wb.prefs.values.showHidden}`;
  $effect(() => {
    const now = `${prefs.allFiles} ${prefs.showHidden}`;
    if (now === lastFilter) return;
    lastFilter = now;
    if (folder) wb.act(wb.refreshWorkspace());
  });
</script>

{#snippet marked(text, parts)}{#each pieces(text, parts) as { text, hit }}{#if hit}<mark>{text}</mark>{:else}{text}{/if}{/each}{/snippet}

{#snippet match([at, inName, inFolder])}{@render file({ ...found.files[at], inName, inFolder })}{/snippet}

{#snippet file({ node, folder: inside, depth = 0, inName, inFolder })}
  {const kind = $derived(kindOfName(node.path))}
  {const git = $derived(folder.git?.stateOf(folder.relative(node.path)))}
  <button class="tree-row file" class:active={wb.doc?.path === node.path} data-git={git} style:--inset="{depth * indent}px" title={hint(node, git)}
    onpointerdown={(event) => { if (node.open === 'reader') startDrag(event, wb, { path: node.path, title: node.name }); }}
    oncontextmenu={(event) => openMenu(event, node.open === 'reader' ? { path: node.path } : { node })}
    onclick={(event) => open(node, event)}>
    {#if inside === undefined}<span class="chevron" hidden></span>{/if}
    <Icon name={kind ? iconOf(kind) : node.open === 'reader' ? 'text' : 'file'} size={13} />
    {#if inside === undefined}
      <span class="name">{kind === 'markdown' ? node.name.replace(/\.[^.]+$/, '') : node.name}</span>
    {:else}
      <span class="found"><span class="name">{@render marked(node.name, inName)}</span>{#if inside}<span class="folder">{@render marked(inside, inFolder)}</span>{/if}</span>
    {/if}
    {#if wb.recent.favorites.includes(node.path)}<span class="star"><Icon name="starFilled" size={10} /></span>{/if}
    {#if git && gitLabels[git][0]}<span class="git-letter" aria-label={t(gitLabels[git][1])}>{gitLabels[git][0]}</span>{/if}
  </button>
{/snippet}

{#snippet item({ node, depth, open })}
  {#if node.children}
    {const path = $derived(folder.relative(node.path))}
    {const git = $derived(folder.git?.stateOf(path))}
    {const changed = $derived(folder.git?.containsChanges(path))}
    <button class="tree-row folder" data-git={git} style:--inset="{depth * indent}px" aria-expanded={open} title={git ? `Git: ${t(gitLabels[git][1])}` : changed ? `Git: ${t('Contiene cambios')}` : null} oncontextmenu={(event) => openMenu(event, { folder: node.path })} onclick={() => chosen.set(node.path, !open)}>
      <span class="chevron" class:closed={!open} hidden={!node.children.length}><Icon name="chevron" size={10} /></span><Icon name="folder" size={13} /><span class="name">{node.name}</span>
      {#if changed}<span class="git-dot" role="img" aria-label={t('Contiene cambios')}></span>{/if}
    </button>
  {:else}
    {@render file({ node, depth })}
  {/if}
{/snippet}

<div id="workspace" bind:clientWidth={width}>
  {#if !folder}
    <button class="doc-row" id="open-folder" title="{t('Abrir carpeta de trabajo')} · Ctrl+Shift+O" onclick={openFolder}>
      <Icon name="folder" /><span class="name">{t('Abrir carpeta de trabajo')}</span><kbd>Ctrl+Shift+O</kbd>
    </button>
  {:else}
    <div class="search-box" class:bad={searching && found.wrong === 'query'}>
      <Icon name="search" size={12} />
      <input id="file-search" type="text" spellcheck="false" placeholder={regex ? '^docs/.*\\.md$' : t('Buscar archivos o rutas…')} aria-label={t('Buscar archivos o rutas…')} bind:value={query} onkeydown={searchKey}>
      {#if query}<button id="file-search-clear" class="icon-button tiny" title={t('Limpiar búsqueda')} aria-label={t('Limpiar búsqueda')} onclick={() => { query = ''; }}><Icon name="close" size={11} /></button>{/if}
      <button id="file-search-regex" class="regex" aria-pressed={regex} title="" data-tip={t('Usar una expresión regular')} aria-label={t('Usar una expresión regular')} onclick={() => { regex = !regex; }}>.*</button>
    </div>
    <p id="search-note" role="status" class:bad={searching && !!found.wrong} hidden={!note && !(searching && found.wrong)}>{searching && found.wrong === 'query' ? t('La expresión no está terminada o no es válida.') : searching && found.wrong ? t('No se entiende la regla del filtro.') : note}</p>
    <div id="workspace-head" role="presentation" title={folder.path} oncontextmenu={(event) => openMenu(event, { folder: folder.path, root: true })}>
      <span class="section-label with-icon"><Icon name="folder" /><span id="workspace-name">{folderName(folder.path)}</span></span>
      <PopMenu id="workspace-filter" icon="filter" label={t('Filtrar archivos')} {active} bind:open={choosing}>
        {#if choosing}<FilterMenu {folder} /><hr>{/if}
        <button role="menuitemradio" aria-checked={!prefs.allFiles} onclick={() => filter({ allFiles: false })}><span>{t('Archivos compatibles')}</span></button>
        <button role="menuitemradio" aria-checked={prefs.allFiles} onclick={() => filter({ allFiles: true })}><span>{t('Todos los archivos')}</span></button>
        <hr>
        <button role="menuitemcheckbox" aria-checked={prefs.showHidden} onclick={() => filter({ showHidden: !prefs.showHidden })}><span>{t('Mostrar archivos ocultos')}</span></button>
        <button role="menuitemcheckbox" aria-checked={prefs.hideIgnored} disabled={!folder.git?.canHideIgnored} onclick={() => filter({ hideIgnored: !prefs.hideIgnored })}><span>{t('Ocultar archivos ignorados por Git')}</span></button>
      </PopMenu>
      {#if folder.git}<button class="icon-button tiny" id="workspace-git" title="" data-tip={t('Historial de Git')} aria-label={t('Historial de Git')} onclick={() => wb.act(wb.showGitHistory())}><Icon name="branch" size={13} /></button>{/if}
      <button class="icon-button tiny" id="workspace-refresh" title="" data-tip={t('Actualizar carpeta')} aria-label={t('Actualizar carpeta')} onclick={() => wb.act(wb.refreshWorkspace())}><Icon name="refresh" size={13} /></button>
      <button class="icon-button tiny" id="workspace-close" title="" data-tip={t('Cerrar carpeta')} aria-label={t('Cerrar carpeta')} onclick={() => wb.act(wb.closeFolder())}><Icon name="close" size={13} /></button>
    </div>
    {#if folder.filtered}
      <div id="filter-bar">
        <div><span class="what" title={chosenNow}>{t('Viendo: ')}<b>{chosenNow}</b></span> <span class="count">· {number(folder.count)} / {number(folder.all.length)}</span></div>
        <button class="icon-button tiny" id="filter-end" title="" data-tip={t('Quitar el filtro')} aria-label={t('Quitar el filtro')} onclick={() => wb.act(folder.use(null))}><Icon name="close" size={12} /></button>
      </div>
    {/if}
    <!-- Kept while searching: it comes back with its open folders and place. -->
    <div class="tree-area">
      <VirtualList id="workspace-tree" inert={searching} items={rows} height={28} key={(row) => row.node.path} row={item}>
        {#snippet empty()}{#if !folder.scanning && !folder.filtering}<p class="empty">{t(folder.wrong ? 'No se entiende la regla del filtro.' : folder.filtered ? 'Ningún archivo pasa este filtro.' : 'No hay archivos visibles.')}</p>{/if}{/snippet}
      </VirtualList>
      {#if searching}
        {#key `${found.wanted.regex} ${found.wanted.query}`}
          <VirtualList id="file-matches" items={found.hits} height={40} key={([at]) => found.files[at].node.path} row={match}>
            {#snippet empty()}{#if !folder.scanning && !found.wrong}<p class="empty">{t(folder.filtered ? 'Nada coincide entre los archivos filtrados.' : 'Nada coincide.')}</p>{/if}{/snippet}
          </VirtualList>
        {/key}
      {/if}
    </div>
  {/if}
</div>

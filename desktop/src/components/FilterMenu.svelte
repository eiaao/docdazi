<script>
  // What the funnel offers besides the listing itself: the user's own filters, types, extensions, and the folders left out.
  // It stays open while things are chosen, so the tree can be seen to follow.
  import { getContext, tick, untrack } from 'svelte';
  import { t, currentLanguage } from '../i18n.svelte.js';
  import Icon from './Icon.svelte';
  import { contentOf, flip, noFilter, typeNames, withSaved, withoutSaved } from '../lib/filters.js';
  import { merged } from '../lib/merged.js';
  let { folder } = $props();
  const wb = getContext('wb');
  const prefs = $derived(wb.prefs.values);
  const { filter, saved, filtered } = $derived(folder);
  let box = $state();
  let showExtensions = $state(false);
  /** The filter being written, with its name and the name it had, `from`; null in the menu itself. */
  let draft = $state(null);
  /** What was counted last, and for which filters. */
  let counts = $state.raw(null);

  const wanted = $derived(JSON.stringify(draft ? [contentOf(draft)] : prefs.savedFilters.map(contentOf)));
  const count = merged(async () => {
    const asked = wanted;
    const { files, answer } = await folder.ask('count_files', { filters: JSON.parse(asked) });
    counts = { ...answer, asked, total: files.length };
  });
  $effect(() => { void wanted; void folder.all; untrack(() => wb.act(count())); });
  /** Those of the filters now asked about; null until they are there. */
  const fitting = $derived(counts?.asked === wanted ? counts.filters : null);

  const number = (value) => value?.toLocaleString(currentLanguage()) ?? '';
  const act = (promise) => wb.act(promise);

  const name = $derived(draft?.name.trim());
  const taken = $derived(!!draft && prefs.savedFilters.some((other) => other.name === name && name !== draft.from));
  const wrong = $derived(!!draft && fitting?.[0] === null);
  const ready = $derived(!!name && !taken && !!fitting && !wrong);

  async function edit(filter, from) {
    draft = { ...structuredClone($state.snapshot(filter)), name: from ?? '', from };
    await tick();
    box.querySelector('input').focus();
  }

  async function leave() {
    draft = null;
    await tick();
    box.querySelector('button').focus();
  }

  function save(event) {
    event.preventDefault();
    if (!ready) return;
    const patch = withSaved(prefs, { ...contentOf(draft), rule: draft.rule.trim(), name }, draft.from);
    act(wb.prefs.update({ ...patch, folderFilters: { ...patch.folderFilters, [folder.path]: { saved: name } } }));
    act(leave());
  }

  function remove(name) {
    act(wb.prefs.update(withoutSaved(prefs, name)));
    box.querySelector('button').focus();
  }

  /** Out of the form, not out of the menu. */
  function formKey(event) {
    if (event.key !== 'Escape') return;
    event.preventDefault();
    act(leave());
  }
</script>

{#snippet choice(on, text, small, pick)}
  <button type="button" role="menuitemcheckbox" aria-checked={on} title={text} onclick={pick}><span>{text}</span><small>{small}</small></button>
{/snippet}

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
<div class="filter-menu" bind:this={box} onclick={(event) => event.stopPropagation()}>
  {#if draft}
    <!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
    <form onsubmit={save} onkeydown={formKey} aria-label={t(draft.from === null ? 'Nuevo filtro' : 'Cambiar el filtro')}>
      <div class="menu-label">{t(draft.from === null ? 'Nuevo filtro' : 'Cambiar el filtro')}</div>
      <div class="field" class:bad={taken}><input type="text" id="filter-name" spellcheck="false" autocomplete="off" placeholder={t('Nombre, por ejemplo: Solo documentos')} aria-label={t('Nombre del filtro')} bind:value={draft.name}></div>
      <div class="menu-label">{t('Tipos (ninguno: todos)')}</div>
      <div class="two">
        {#each Object.entries(typeNames) as [type, text] (type)}{@render choice(draft.types.includes(type), t(text), '', () => { draft.types = flip(draft.types, type); })}{/each}
      </div>
      {#if draft.extensions.length || draft.hidden.length}
        <div class="menu-label">{t('También')}</div>
        {#each draft.extensions as extension (extension)}{@render choice(true, `.${extension}`, '', () => { draft.extensions = flip(draft.extensions, extension); })}{/each}
        {#each draft.hidden as path (path)}{@render choice(true, `${t('sin')} ${path}`, '', () => { draft.hidden = flip(draft.hidden, path); })}{/each}
      {/if}
      <div class="menu-label">{t('Regla (opcional)')}</div>
      <div class="field" class:bad={wrong}>
        <input type="text" id="filter-rule" spellcheck="false" autocomplete="off" placeholder={draft.regex ? '^docs/.*\\.md$' : '*.md, docs/**, !*.test.*'} aria-label={t('Regla (opcional)')} bind:value={draft.rule}>
        <button type="button" id="filter-rule-regex" class="regex" aria-pressed={draft.regex} title={t('Usar una expresión regular')} aria-label={t('Usar una expresión regular')} onclick={() => { draft.regex = !draft.regex; }}>.*</button>
      </div>
      <p class="hint">{t(draft.regex ? 'La expresión se busca en la ruta dentro de la carpeta, con “/”, sin distinguir mayúsculas.' : 'Separa con comas; ! deja fuera. * es cualquier texto y docs/** la carpeta entera.')}</p>
      <p class="hint" id="filter-fits" role="status" class:bad={wrong || taken}>
        {#if wrong}{t('La expresión no está terminada o no es válida.')}{:else if taken}{t('Ya hay un filtro con ese nombre.')}{:else if fitting}{t('Muestra %s de %s archivos', number(fitting[0]), number(counts.total))}{/if}
      </p>
      <div class="form-buttons">
        <button type="submit" class="primary" disabled={!ready}>{t('Guardar y usar')}</button>
        <button type="button" onclick={() => act(leave())}>{t('Cancelar')}</button>
      </div>
    </form>
  {:else}
    <div class="menu-label">{t('Mis filtros')}</div>
    {#each prefs.savedFilters as own, i (own.name)}
      <div class="own-filter">
        {@render choice(saved === own.name, own.name, number(fitting?.[i]), () => act(folder.use(saved === own.name ? null : { saved: own.name })))}
        <button type="button" class="icon-button tiny" title={t('Cambiar')} aria-label="{t('Cambiar')} {own.name}" onclick={() => act(edit(own, own.name))}><Icon name="pencil" size={12} /></button>
        <button type="button" class="icon-button tiny" title={t('Eliminar')} aria-label="{t('Eliminar')} {own.name}" onclick={() => remove(own.name)}><Icon name="close" size={12} /></button>
      </div>
    {/each}
    <button type="button" role="menuitem" onclick={() => act(edit(noFilter, null))}><span>{t('Nuevo filtro…')}</span></button>
    <!-- Always there, so nothing moves under the pointer when a type is chosen. -->
    <button type="button" role="menuitem" disabled={!filtered || !!saved} onclick={() => act(edit(filter, null))}><span>{t('Guardar el filtro actual…')}</span></button>
    <div class="menu-label">{t('Por tipo')}</div>
    <div class="two">
      {#each Object.entries(typeNames) as [type, text], i (type)}{@render choice(filter.types.includes(type), t(text), number(counts?.types[i][1]), () => act(folder.change({ types: flip(filter.types, type) })))}{/each}
    </div>
    <button type="button" role="menuitem" class="expander" aria-expanded={showExtensions} onclick={() => { showExtensions = !showExtensions; }}><span class="chevron" class:closed={!showExtensions}><Icon name="chevron" size={10} /></span><span>{t('Por extensión')}</span>{#if filter.extensions.length}<small>{number(filter.extensions.length)} ✓</small>{/if}</button>
    {#if showExtensions}
      <div class="two">
        {#each counts?.extensions ?? [] as [extension, many] (extension)}{@render choice(filter.extensions.includes(extension), `.${extension}`, number(many), () => act(folder.change({ extensions: flip(filter.extensions, extension) })))}{/each}
      </div>
    {/if}
    {#if filter.hidden.length}
      <div class="menu-label">{t('Carpetas que no se muestran')}</div>
      {#each filter.hidden as path (path)}
        <button type="button" role="menuitem" class="hidden-folder" title={path} onclick={() => act(folder.change({ hidden: flip(filter.hidden, path) }))}><span>{path}</span><small>{t('Volver a mostrar')}</small></button>
      {/each}
    {/if}
  {/if}
</div>

<script>
  // The Git history of the working folder in a tab: commits at the left, what they changed at the right.
  import { getContext, onMount, tick, untrack } from 'svelte';
  import { t, currentLanguage } from '../i18n.svelte.js';
  import { fileName } from '../lib/fileTypes.js';
  import { foldersApart } from '../lib/folder.svelte.js';
  import { nameOf, shortId, WORK } from '../lib/gitHistory.svelte.js';
  import { contextMenu } from '../lib/contextMenu.svelte.js';
  import GitChoice from './GitChoice.svelte';
  import GitPage from './GitPage.svelte';
  import Icon from './Icon.svelte';
  let { tab, shown } = $props();
  const wb = getContext('wb');
  const pane = getContext('pane');
  const { history } = untrack(() => tab);
  /** Below this width the two halves stand one above the other. */
  const NARROW = 560;
  let root = $state(), list = $state(), field = $state();
  let width = $state(0), height = $state(0), top = $state(0);
  /** The list to choose from that is open: the properties of GitChoice. */
  let choice = $state.raw(null);
  const { comparison, only } = $derived(history);

  $effect(() => { const on = shown && !!wb.folder; untrack(() => history.shows(on)); });
  onMount(() => { history.focus = () => list?.focus({ preventScroll: true }); history.find = find; tick().then(reveal); return () => { history.focus = history.find = () => {}; }; });
  $effect(() => { if (shown && wb.pane === pane) untrack(() => { if (!root.contains(document.activeElement)) history.focus(); }); });

  // ------------------------------------------------------------ rows

  const day = (time) => { const date = new Date(time); date.setHours(0, 0, 0, 0); return date.getTime(); };
  const ages = $derived([t('Hoy'), t('Ayer'), t('Anteriores')]);
  const clock = $derived(new Intl.DateTimeFormat(currentLanguage(), { hour: '2-digit', minute: '2-digit' }));
  const dates = $derived([new Intl.DateTimeFormat(currentLanguage(), { month: 'long', day: 'numeric' }), new Intl.DateTimeFormat(currentLanguage(), { year: 'numeric', month: 'long', day: 'numeric' })]);
  /** 0: today, 1: yesterday, 2: before. */
  function age(commit, now) {
    const at = day(commit.time * 1000);
    return at >= day(now) ? 0 : at >= day(day(now) - 1) ? 1 : 2;
  }
  function when(commit) {
    const date = new Date(commit.time * 1000);
    if (age(commit, Date.now()) < 2) return clock.format(date);
    return dates[date.getFullYear() === new Date().getFullYear() ? 0 : 1].format(date);
  }

  const folders = $derived(foldersApart((history.changed?.files ?? []).map(({ path }) => path)));

  /** `{ key, kind, height, … }` of everything in the list. */
  const rows = $derived.by(() => {
    const result = [];
    const { changed, commits, flat } = history;
    const filesOf = (of, tall, more = {}) => { if (changed?.of === of) for (const entry of changed.files) result.push({ key: `file ${entry.path}`, kind: 'file', height: tall, entry, ...more }); };
    if (comparison) {
      filesOf(comparison, 32, { flat: true });
      return result;
    }
    if (!commits) return result;
    // With one file there is nothing to choose.
    const under = (id, more) => { if (!only && changed?.of === id && changed.files.length > 1) filesOf(id, 28, { flat, ...more }); };
    const work = !flat && history.hasWork;
    if (work) { result.push({ key: WORK, kind: 'commit', height: 44, id: WORK, first: true, open: true }); under(WORK); }
    const now = Date.now();
    let last = -1;
    commits.forEach((commit, i) => {
      // Never back to a later day: clocks of other computers may be wrong.
      const at = Math.max(last, age(commit, now));
      if (at !== last) result.push({ key: `day ${at}`, kind: 'day', height: 30, text: ages[at], flat, joined: i > 0 || work });
      last = at;
      const inside = flat ? null : history.opened.get(commit.id);
      result.push({ key: commit.id, kind: 'commit', height: 44, id: commit.id, commit, flat, first: !i && !work, last: i === commits.length - 1 && !history.line.next, merge: commit.parents.length > 1, inside: !!inside?.commits.length, count: flat ? 0 : history.counts[commit.id] ?? 0 });
      under(commit.id, { branch: !!inside?.commits.length, beside: !!inside?.commits.length });
      inside?.commits.forEach((one, j) => {
        const end = j === inside.commits.length - 1 && inside.next === null;
        result.push({ key: `in ${one.id}`, kind: 'commit', height: 44, id: one.id, commit: one, inner: true, end, more: j === inside.commits.length - 1 && !end ? commit.id : null });
        under(one.id, { branch: !end, beside: true });
      });
    });
    if (!commits.length) result.push({ key: 'none', kind: 'none', height: 96, text: t(!flat ? 'Todavía no hay confirmaciones.' : 'Ninguna confirmación coincide.') });
    if (history.cut) result.push({ key: 'cut', kind: 'none', height: 64, text: t('Aquí termina la parte del historial que se descargó.') });
    return result;
  });
  const tops = $derived.by(() => { let at = 0; return rows.map((row) => { const own = at; at += row.height; return own; }); });
  const total = $derived(rows.length ? tops.at(-1) + rows.at(-1).height + 12 : 0);

  /** The first row that ends below a height. */
  function rowAt(y) {
    let [low, high] = [0, rows.length - 1];
    while (low < high) { const middle = (low + high) >> 1; if (tops[middle] + rows[middle].height <= y) low = middle + 1; else high = middle; }
    return low;
  }
  const visible = $derived.by(() => {
    if (!rows.length) return [];
    const [first, last] = [Math.max(0, rowAt(top) - 6), Math.min(rows.length, rowAt(top + height) + 7)];
    return rows.slice(first, last).map((row, i) => ({ ...row, top: tops[first + i] }));
  });

  $effect(() => {
    void rows;
    if (height && top + 3 * height > total) untrack(() => history.more());
    for (const { more } of visible) if (more) untrack(() => wb.act(history.moreOfMerge(more)));
  });

  // ------------------------------------------------------------ the place in the list

  const cursor = $derived(history.onFile || comparison ? `file ${history.file}` : history.selected);
  const current = $derived(rows.findIndex((row) => row.key === cursor || row.key === `in ${cursor}`));
  /** Every list has a place of its own, and gets it back. */
  const mode = $derived(comparison ? 'comparison' : only ? 'file' : history.flat ? `found ${history.query}` : `line ${history.line.choice}`);
  const places = new Map();
  let before = { rows: [], tops: [], mode: null };
  $effect(() => {
    const now = { rows, tops, mode };
    if (now.rows === before.rows && now.mode === before.mode) return;
    untrack(() => {
      const from = list.scrollTop;
      if (now.mode !== before.mode) {
        places.set(before.mode, from);
        list.scrollTop = places.get(now.mode) ?? 0;
      } else if (from > 0) {
        // What is looked at stays where it is while files come and go around it; or else what is at the top.
        const find = (key) => [before.rows.findIndex((row) => row.key === key), now.rows.findIndex((row) => row.key === key)];
        const inSight = ([a, b]) => a >= 0 && b >= 0 && before.tops[a] + before.rows[a].height > from && before.tops[a] < from + height;
        const own = [cursor, `in ${cursor}`, history.selected, `in ${history.selected}`].map(find).find(inSight) ?? before.rows.map((row) => find(row.key)).find(inSight);
        if (own) list.scrollTop = from + now.tops[own[1]] - before.tops[own[0]];
      }
      top = list.scrollTop;
      before = now;
    });
  });

  function reveal() {
    if (current < 0) return;
    // The day above a commit comes with it.
    const from = tops[current] - (rows[current - 1]?.kind === 'day' ? 30 : 0);
    if (from < list.scrollTop) list.scrollTop = from;
    else if (tops[current] + rows[current].height > list.scrollTop + height) list.scrollTop = tops[current] + rows[current].height - height + 4;
  }

  function choose(row) {
    if (row.kind === 'file') history.selectFile(row.entry.path); else history.select(row.id);
  }

  // ------------------------------------------------------------ keys and menus

  function listKey(event) {
    if (event.ctrlKey || event.metaKey || event.altKey) return;
    const row = rows[current];
    const stop = () => { event.preventDefault(); event.stopPropagation(); };
    const canOpen = row?.kind === 'commit' && row.merge && !row.flat && !row.inner && row.count > 0;
    if (canOpen && ((event.key === 'ArrowRight' && !row.inside) || (event.key === 'ArrowLeft' && row.inside) || event.key === 'Enter')) { stop(); history.toggle(row.id); return; }
    const page = Math.max(1, Math.floor(height / 44) - 1);
    const by = { ArrowDown: 1, ArrowUp: -1, PageDown: page, PageUp: -page, Home: -Infinity, End: Infinity }[event.key];
    if (!by) return;
    stop();
    const places = [...rows.keys()].filter((i) => rows[i].kind === 'commit' || rows[i].kind === 'file');
    if (!places.length) return;
    const at = places.indexOf(current);
    const to = places[at < 0 ? 0 : Math.max(0, Math.min(places.length - 1, at + by))];
    if (to === current) return;
    choose(rows[to]);
    tick().then(reveal);
  }

  function key(event) {
    if (event.defaultPrevented) return;
    if (event.key === 'F8' && !event.ctrlKey && !event.metaKey && !event.altKey) { event.preventDefault(); history.step(event.shiftKey ? -1 : 1); return; }
    // An input method takes its own first.
    if (event.key === 'Escape' && !event.isComposing && history.back()) { event.preventDefault(); tick().then(history.focus); }
  }

  const boxOf = (event) => (event.clientX || event.clientY) && event.button === 2 ? { x: event.clientX, y: event.clientY } : null;

  function commitActions({ commit }, box) {
    return [
      [t('Comparar con los archivos actuales'), () => history.compare({ commit }, { work: true })],
      [t('Comparar con otra confirmación…'), () => choosing({ left: box.x, bottom: box.y }, {
        title: t('¿Con qué confirmación?'), placeholder: t('Buscar confirmaciones'), items: listed(history.line.commits, commit),
        find: async (query) => { const found = await history.commitsLike(query); return found && listed(found, commit); },
        pick: (item) => history.compareCommits(commit, item.commit),
      })],
      [t('Copiar el identificador'), () => history.copyId(commit.id)],
    ];
  }
  const listed = (commits, except) => commits.filter(({ id }) => id !== except.id).map((commit) => ({ key: commit.id, name: nameOf(commit), commit }));

  function fileActions({ entry }) {
    if (entry.kind === 'submodule') return [];
    return [
      [t('Abrir el archivo actual'), () => history.openNow(entry)],
      [t('Historial de este archivo'), () => history.historyOf(entry.path)],
      [t('Guardar esta versión como…'), () => history.saveVersion(entry)],
    ];
  }

  /** By the pointer on a row, or by the key for the one the keyboard is on. */
  function menu(event, row = rows[current]) {
    event.preventDefault();
    event.stopPropagation();
    if (!row || row.id === WORK || !['commit', 'file'].includes(row.kind)) return;
    const at = list.getBoundingClientRect();
    const box = boxOf(event) ?? { x: at.left + 40, y: at.top + tops[current] + row.height - list.scrollTop };
    const actions = row.kind === 'file' ? fileActions(row) : commitActions(row, box);
    if (actions.length) Object.assign(contextMenu, { target: { actions }, ...box });
  }

  function choosing(box, props) { choice = { box, ...props }; }
  const under = (event) => event.currentTarget.getBoundingClientRect();
  const branches = (current) => history.repository.branches.map((branch) => ({ key: `${branch.remote} ${branch.name}`, name: branch.name, branch, mark: !!current && branch.name === current.name && branch.remote === current.remote }));

  function chooseBranch(event) {
    choosing(under(event), { placeholder: t('Buscar una rama'), items: branches(history.tip), pick: ({ branch }) => history.pick(branch) });
  }
  function chooseSide(event, side) {
    const items = branches(comparison[side].branch);
    if (side === 'to') items.unshift({ key: WORK, name: t('Archivos actuales'), mark: !!comparison.to.work });
    choosing(under(event), { title: side === 'from' ? t('Desde') : t('Hasta'), placeholder: t('Buscar una rama'), items, pick: ({ branch }) => history.change({ [side]: branch ? { branch: { name: branch.name, remote: branch.remote } } : { work: true } }) });
  }

  async function toggleSearch() {
    history.toggleSearch();
    await tick();
    if (field) field.focus(); else history.focus();
  }

  /** Not beside a comparison, which has no commits to search. */
  function find() {
    if (comparison || !history.tip?.id) return;
    if (history.query === null) wb.act(toggleSearch()); else field.select();
  }

  function fieldKey(event) {
    if (event.key !== 'ArrowDown' || event.isComposing) return;
    event.preventDefault();
    history.focus();
    const row = rows.find(({ kind }) => kind === 'commit');
    if (row && current < 0) choose(row);
  }
  const marks = { added: () => t('nuevo'), deleted: () => t('eliminado') };
</script>

{#snippet wires(row)}
  <span class="wire" aria-hidden="true">
    <i class:a={row.first} class:z={row.last && !row.inside}></i>
    {#if row.kind === 'commit'}
      {#if row.inside}<s class="dn"></s>{/if}
      {#if row.inner}<i class="b" class:z={row.end}></i>{#if row.end}<s class="up"></s>{/if}{/if}
      <u class:b={row.inner} class:o={row.merge || row.open}></u>
    {:else if row.branch}<i class="b"></i>{/if}
  </span>
{/snippet}

{#snippet item(row)}
  {#if row.kind === 'day'}
    <div class="git-day" class:flat={row.flat} role="presentation" style:top="{row.top}px" style:height="{row.height}px">{#if !row.flat && row.joined}{@render wires(row)}{/if}{row.text}</div>
  {:else if row.kind === 'none'}
    <div class="none" role="presentation" style:top="{row.top}px" style:height="{row.height}px">{row.text}</div>
  {:else if row.kind === 'file'}
    {const on = $derived(history.file === row.entry.path)}
    <!-- svelte-ignore a11y_click_events_have_key_events -->
    <div class="git-file" class:active={on} class:flat={row.flat} class:beside={row.beside} id="git {row.key}" role="treeitem" tabindex="-1" aria-level="3" aria-selected={on && history.onFile} title={row.entry.from ? `${row.entry.from} → ${row.entry.path}` : row.entry.path} style:top="{row.top}px" style:height="{row.height}px"
      onclick={() => choose(row)} oncontextmenu={(event) => menu(event, row)}>
      {#if !row.flat}{@render wires(row)}{/if}<span>{fileName(row.entry.path)}</span>{#if folders.has(row.entry.path)}<small>{folders.get(row.entry.path)}</small>{/if}{#if marks[row.entry.state]}<em class={row.entry.state}>{marks[row.entry.state]()}</em>{/if}
    </div>
  {:else}
    {const { commit, id } = $derived(row)}
    {const on = $derived(history.selected === id)}
    <!-- svelte-ignore a11y_click_events_have_key_events -->
    <div class="git-row" class:active={on} class:flat={row.flat} class:inner={row.inner} class:opened={row.inside} id="git {row.key}" role="treeitem" tabindex="-1" aria-level={row.inner ? 2 : 1} aria-selected={on && !history.onFile} aria-expanded={row.count ? row.inside : undefined}
      title={commit ? commit.message || shortId(id) : null} style:top="{row.top}px" style:height="{row.height}px" onclick={() => choose(row)} oncontextmenu={(event) => menu(event, row)}>
      {#if !row.flat}{@render wires(row)}{/if}
      <span class="what"><b>{commit ? nameOf(commit) : t('Cambios sin confirmar')}</b><small>{commit ? `${commit.author} · ${when(commit)}` : t('Ahora')}</small></span>
      {#if commit?.tags.length}<span class="tag">{commit.tags.join(' · ')}</span>{/if}
      {#if row.count}
        {const text = $derived(row.count === 1 ? t('1 confirmación') : t('%d confirmaciones', row.count))}
        <button class="git-count" tabindex="-1" title={row.inside ? t('Ocultar lo que trajo esta fusión: %s', text) : t('Mostrar lo que trajo esta fusión: %s', text)} onclick={(event) => { event.stopPropagation(); history.toggle(id); }}>{text} {row.inside ? '▴' : '▾'}</button>
      {/if}
    </div>
  {/if}
{/snippet}

<!-- svelte-ignore a11y_no_static_element_interactions -->
<section class="git-history" class:behind={!shown} class:narrow={width > 0 && width < NARROW} bind:this={root} bind:clientWidth={width} onkeydown={key}>
  {#if history.problem}
    <p class="none" role="status">{history.problem}</p>
  {/if}
  <div class="git-left" hidden={!!history.problem}>
    {#if comparison}
      <div class="git-top"><button class="icon-button git-back" data-tip="{t('Volver')} · Esc" aria-label={t('Volver')} onclick={() => { history.back(); history.focus(); }}><Icon name="back" size={15} /></button><b>{t('Comparación')}</b></div>
      <div class="git-sides">
        {#each ['from', 'to'] as side (side)}
          <button class="git-side" data-side={side} onclick={(event) => chooseSide(event, side)}><small>{side === 'from' ? t('Desde') : t('Hasta')}</small><span>{history.labelOf(comparison[side])}</span><Icon name="down" size={12} /></button>
        {/each}
      </div>
      {#if history.twoBranches}
        <p class="git-own">{comparison.own ? t('Solo lo que cambió %s', history.labelOf(comparison.to)) : t('Todas las diferencias entre las dos')} <button onclick={() => history.toggleOwn()}>{comparison.own ? t('Ver todas las diferencias') : t('Ver solo lo suyo')}</button></p>
      {/if}
    {:else if history.repository}
      <div class="git-top">
        <button class="git-pick" title={t('Ver otra rama')} disabled={!history.repository.branches.length} onclick={chooseBranch}><Icon name="branch" size={15} /><span>{history.tip.name ?? (history.tip.id ? shortId(history.tip.id) : '')}</span><Icon name="down" size={12} /></button>
        <span class="spacer"></span>
        <button class="icon-button git-search" class:active={history.query !== null} aria-pressed={history.query !== null} disabled={!history.tip.id} data-tip={t('Buscar confirmaciones')} aria-label={t('Buscar confirmaciones')} onclick={toggleSearch}><Icon name="search" size={15} /></button>
        <button class="icon-button git-compare" disabled={!history.tip.id} data-tip={t('Comparar dos versiones')} aria-label={t('Comparar dos versiones')} onclick={() => { history.compareBranches(); history.focus(); }}><Icon name="compare" size={15} /></button>
      </div>
      {#if history.query !== null}
        <div class="git-find"><input type="text" spellcheck="false" placeholder={t('Buscar por mensaje o autor')} aria-label={t('Buscar por mensaje o autor')} value={history.query} bind:this={field} oninput={(event) => history.search(event.currentTarget.value)} onkeydown={fieldKey}></div>
      {/if}
      {#if only}
        <div class="git-crumb"><span title={only.path}>{t('Historial de %s', fileName(only.path))}</span><button title={t('Ver todas las confirmaciones')} aria-label={t('Ver todas las confirmaciones')} onclick={() => { history.query = null; history.back(); history.focus(); }}><Icon name="close" size={12} /></button></div>
      {/if}
    {/if}
    <!-- The keyboard stays in the list itself: its rows come and go. -->
    <!-- svelte-ignore a11y_no_noninteractive_tabindex -->
    <div class="git-list" role="tree" tabindex="0" aria-label={t('Historial de Git')} aria-activedescendant={current < 0 ? null : `git ${rows[current].key}`} bind:this={list} bind:clientHeight={height} onscroll={() => { top = list.scrollTop; }} onkeydown={listKey} oncontextmenu={menu} onfocusin={() => history.focus()}>
      <div style:height="{total}px" role="presentation">
        {#each visible as row (row.key)}{@render item(row)}{/each}
      </div>
    </div>
  </div>
  <div class="git-right" hidden={!!history.problem}><GitPage {history} /></div>
  {#if choice}{#key choice}<GitChoice {...choice} close={() => { choice = null; }} />{/key}{/if}
</section>

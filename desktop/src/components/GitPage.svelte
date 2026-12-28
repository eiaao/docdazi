<script>
  // One file of a commit or a comparison, both versions on one page (versionsOnPage.js).
  import { getContext, onMount, untrack } from 'svelte';
  import { t, currentLanguage } from '../i18n.svelte.js';
  import { fileName, kindOfName, viewerOf } from '../lib/fileTypes.js';
  import { linkedPath } from '../lib/paths.js';
  import { isTable, VersionsOnPage } from '../lib/versionsOnPage.js';
  import Icon from './Icon.svelte';
  let { history } = $props();
  const wb = getContext('wb');
  const view = getContext('view');
  const { page } = $derived(history);
  let reader = $state(), article = $state(), pdf = $state();
  let drawn = null;
  let failed = $state(false);
  let picture = $state(null);
  const laidOut = $derived(!!page?.versions && (page.kind === 'markdown' || isTable(page.kind)));

  onMount(() => {
    drawn = new VersionsOnPage(article, reader, wb);
    history.viewer = { step: (by) => { if (history.page?.versions) drawn.step(by); } };
    const resized = new ResizeObserver(() => drawn.drawNear());
    resized.observe(reader);
    return () => { resized.disconnect(); drawn.clear(); history.viewer = null; };
  });

  $effect(() => {
    void currentLanguage();
    const { dark } = view;
    const lines = history.source;
    if (page?.versions) untrack(() => drawn.show({ versions: page.versions, state: page.entry.state, kind: page.kind, path: history.pathOf(page.entry.path), dark }, lines));
    else drawn.clear();
  });

  $effect(() => {
    failed = false;
    picture = null;
    if (viewerOf(page?.kind) !== 'image') return;
    if (!page.bytes) { picture = page.url; return; }
    const type = /\.svg$/i.test(page.entry.path) ? 'image/svg+xml' : '';
    const url = URL.createObjectURL(new Blob([page.bytes], { type }));
    picture = url;
    return () => URL.revokeObjectURL(url);
  });

  $effect(() => {
    if (viewerOf(page?.kind) !== 'pdf' || !pdf) return;
    let gone = false;
    let file = null;
    (async () => {
      const { openPDF } = await import('../lib/pdf.js');
      if (gone) return;
      const opened = await openPDF(pdf, page.bytes?.slice(0) ?? page.url, { page: 1, onPage: () => {} });
      if (gone) await opened.close(); else file = opened;
    })().catch((error) => { console.error(error); if (!gone) failed = true; });
    return () => { gone = true; file?.close().catch((error) => console.error(error)); };
  });

  /** Nothing on the page leads anywhere but out: to the browser, or to the file as it is now. */
  async function click(event) {
    const link = event.target.closest('a[href]');
    if (!link) return;
    event.preventDefault();
    const href = link.getAttribute('href');
    if (/^(https?:|mailto:)/i.test(href)) { await wb.invoke('open_external', { url: href }); return; }
    const file = decodeURIComponent(href.split('#')[0]);
    if (file && kindOfName(file)) await wb.openPath(linkedPath(history.pathOf(page.entry.path), file), { newTab: true });
  }
</script>

<div class="git-page">
  <header class="git-head">
    <b title={page?.entry?.path}>{page?.entry ? fileName(page.entry.path) : ''}</b>
    {#if page?.versions}
      {#if laidOut}<button class="git-source" class:active={history.source} aria-pressed={history.source} data-tip={t('Comparar línea por línea en el código fuente')} onclick={() => { history.source = !history.source; }}>{t('Código')}</button>{/if}
      <button class="icon-button git-previous" data-tip="{t('Cambio anterior')} · Shift+F8" aria-label={t('Cambio anterior')} onclick={() => history.step(-1)}><Icon name="arrowUp" size={15} /></button>
      <button class="icon-button git-next" data-tip="{t('Cambio siguiente')} · F8" aria-label={t('Cambio siguiente')} onclick={() => history.step(1)}><Icon name="arrowDown" size={15} /></button>
    {/if}
  </header>
  <div class="git-body">
    <!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_noninteractive_element_interactions -->
    <section class="git-reader" tabindex="0" aria-label={page?.entry ? fileName(page.entry.path) : null} hidden={!page?.versions} bind:this={reader} onscroll={() => drawn.drawNear()}>
      <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
      <article class="markdown" bind:this={article} onclick={(event) => wb.act(click(event))}></article>
    </section>
    {#if page?.note}<p class="none" role="status">{page.note}</p>
    {:else if failed}<p class="none" role="status">{t('No se puede mostrar.')}</p>
    {:else if page?.said}
      <p class="git-said">{page.said}</p>
      {#if picture}<div class="git-picture"><img src={picture} alt="" onerror={() => { failed = true; }}></div>{/if}
      {#if viewerOf(page.kind) === 'pdf'}<div class="p-viewer git-pdf"><div class="pdf" bind:this={pdf}><div class="pdfViewer"></div></div></div>{/if}
    {/if}
  </div>
</div>

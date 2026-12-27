<script>
  import { linkedPath } from '../lib/paths.js';
  import { isOffice, kindOfName } from '../lib/fileTypes.js';
  import { isWeb, webName } from '../lib/web.js';
  import { getContext } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import { codeOf } from '../lib/changesOnPage.js';
  import CellWas from './CellWas.svelte';
  let { reader = $bindable(), article = $bindable(), marks = $bindable(), hidden } = $props();
  const wb = getContext('wb');
  const view = getContext('view');
  const pane = getContext('pane');

  /** What a change was before: its bar, the line where something was taken out, a cell. */
  function openChange(event) {
    const line = event.target.closest('[data-key]');
    if (line) { view.toggleChange(Number(line.dataset.key)); return true; }
    const cell = event.target.closest('[data-was]');
    if (!cell || !window.getSelection().isCollapsed || event.target.closest('a[href]')) return false;
    view.showCell(cell);
    return true;
  }

  function keydown(event) {
    if (event.key === 'Enter' && event.target === reader && !event.ctrlKey && !event.metaKey && !event.altKey && view.openChange()) event.preventDefault();
  }

  async function click(event) {
    if (openChange(event)) return;
    const copy = event.target.closest('.copy');
    if (copy) {
      const box = copy.closest('.codeblock');
      const code = box ? codeOf(box) : '';
      await navigator.clipboard.writeText(code);
      copy.classList.add('copied');
      copy.title = t('Copiado');
      setTimeout(() => { copy.classList.remove('copied'); copy.title = t('Copiar'); }, 1500);
      return;
    }
    const run = event.target.closest('.run');
    if (run) {
      const box = run.closest('.codeblock');
      if (box) await wb.runCode(pane.selected, codeOf(box), box.dataset.language ?? '');
      return;
    }
    const task = event.target.closest('input.task');
    if (task) {
      event.preventDefault();
      if (task.dataset.line) view.toggleTask(view.page.lineOf(task));
      return;
    }
    const link = event.target.closest('a[href]');
    if (!link) return;
    event.preventDefault();
    if (link.dataset.wiki) { await wb.openWikiLink(link.dataset.wiki, pane.selected); return; }
    let href = link.getAttribute('href');
    if (href.startsWith('#')) {
      view.goToName(decodeURIComponent(href.slice(1)));
      return;
    }
    // In a document from the web, links are relative to it.
    const { link: base } = pane.selected.doc;
    if (base && URL.canParse(href, base)) href = new URL(href, base).href;
    if (isWeb(href) && URL.canParse(href) && kindOfName(webName(href)) === 'markdown') { await wb.openLink(href, { pane }); return; }
    if (/^(https?:|mailto:)/i.test(href)) { await wb.invoke('open_external', { url: href }); return; }
    const path = pane.selected.doc.path;
    const file = decodeURIComponent(href.split('#')[0]);
    if (path && (kindOfName(file) || isOffice(file))) await wb.openPath(linkedPath(path, file), { pane });
  }
</script>

<!-- svelte-ignore a11y_no_noninteractive_element_interactions, a11y_no_noninteractive_tabindex -->
<section class="p-reader" tabindex="-1" {hidden} bind:this={reader} onkeydown={keydown}>
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
  <article class="p-doc markdown" bind:this={article} onclick={(event) => wb.act(click(event))}></article>
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
  <div class="p-marks" bind:this={marks} onclick={openChange}></div>
</section>
{#if view.cell}<CellWas />{/if}

<script>
  import { linkedPath } from '../lib/paths.js';
  import { isOffice, kindOfName } from '../lib/fileTypes.js';
  import { isWeb, webName } from '../lib/web.js';
  import { getContext } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import { codeOf } from '../lib/changesOnPage.js';
  import { canNote } from '../lib/notesOnPage.js';
  import { byKeyboard, openMenu } from '../lib/contextMenu.svelte.js';
  import CellWas from './CellWas.svelte';
  import Icon from './Icon.svelte';
  let { reader = $bindable(), article = $bindable(), marks = $bindable(), hidden } = $props();
  const wb = getContext('wb');
  const view = getContext('view');
  const pane = getContext('pane');

  /** A cell of a table that a remark can be written on, for one who works with an AI. */
  function cellToNote(target) {
    const cell = target.closest('td:not(.cut), th');
    if (!cell || !wb.notes.engaged || cell.closest('.was, .row-was') || target.closest('input, button')) return null;
    const { doc } = pane.selected;
    return canNote(doc) && ['markdown', 'csv', 'tsv'].includes(doc.kind) ? cell : null;
  }

  /** The button beside a selection: where it goes, or null. */
  let offer = $state.raw(null);
  function selected(event) {
    offer = null;
    if (event.button || !wb.notes.engaged || wb.notes.writing) return;
    // The selection is settled after the event.
    requestAnimationFrame(() => {
      const target = view.shown && view.shown.mode !== 'edit' && view.shown.mode !== 'source' && !view.cell ? view.noteTarget : null;
      if (target && !window.getSelection().isCollapsed) offer = { left: Math.max(8, Math.min(event.clientX, window.innerWidth - 140)), top: Math.min(target.box.bottom + 6, window.innerHeight - 44) };
    });
  }
  $effect(() => {
    if (!offer) return;
    const gone = () => { if (window.getSelection().isCollapsed) offer = null; };
    const leave = () => { offer = null; };
    document.addEventListener('selectionchange', gone);
    reader.addEventListener('scroll', leave);
    window.addEventListener('resize', leave);
    return () => { document.removeEventListener('selectionchange', gone); reader.removeEventListener('scroll', leave); window.removeEventListener('resize', leave); };
  });
  $effect(() => { void pane.selected; void pane.selected?.mode; offer = null; });

  function restore({ place, unit }) {
    // The button goes with its place; the keyboard goes back to where it was.
    view.focus();
    wb.act(wb.changes.restore(pane.selected, place, unit.change));
  }

  /** On a place that changed, unless words are selected. By the keyboard it is the place gone to, or what has the focus. */
  function changeMenu(event) {
    if (!window.getSelection().isCollapsed) return false;
    const keyed = byKeyboard();
    const box = event.target.getBoundingClientRect();
    const spot = view.placeAt(!keyed ? event.clientY : event.target === reader ? null : box.top + 2);
    if (!spot) return false;
    const { key, opens } = spot;
    const at = keyed ? { preventDefault: () => event.preventDefault(), clientX: spot.box.left ?? box.left + 40, clientY: spot.box.top + 8 } : event;
    openMenu(at, { actions: [
      ...(opens ? [[t(pane.selected.lines.isOpen(key) ? 'Ocultar el texto anterior' : 'Ver el texto anterior'), () => view.toggleChange(key)]] : []),
      [t('Restaurar este cambio'), () => restore(spot)],
    ] });
    return true;
  }

  /** On words of the page: copy, or write about them. Anywhere else the menu is the system's. */
  function menu(event) {
    if (changeMenu(event)) return;
    const text = window.getSelection().toString();
    if (!text || !article.contains(window.getSelection().anchorNode) || !canNote(pane.selected.doc)) return;
    offer = null;
    openMenu(event, { words: text, target: view.noteTarget, noteOf: pane.selected });
  }

  /** What a change was before: its bar, the line where something was taken out, a cell. */
  function openChange(event) {
    const line = event.target.closest('[data-key]');
    if (line) { view.toggleChange(Number(line.dataset.key)); return true; }
    const pin = event.target.closest('[data-note]');
    if (pin) { wb.notes.show(Number(pin.dataset.note)); return true; }
    const cell = event.target.closest('[data-was]') ?? cellToNote(event.target);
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
<section class="p-reader" tabindex="-1" {hidden} bind:this={reader} onkeydown={keydown} onpointerup={selected} oncontextmenu={menu}
  onpointermove={(event) => view.pointAt(event.clientY)} onpointerleave={() => view.pointAt(null)} onfocusin={(event) => view.focusAt(event.target)} onfocusout={(event) => view.focusAt(event.relatedTarget)}>
  <!-- Before the page, so that the button of a place gone to is the next one for the keyboard. -->
  <div class="p-backs">
    {#each view.backs as back (back.id)}
      <button class="p-back" data-back={back.id} style:left="{back.left}px" style:top="{back.top}px" aria-label={t('Restaurar el cambio %d', back.place + 1)} onclick={() => restore(back)}>{t('Restaurar')}</button>
    {/each}
  </div>
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions -->
  <article class="p-doc markdown" class:restorable={!!pane.selected?.lines.result && wb.changes.canRestore(pane.selected.lines.result) && wb.prefs.values.lineChanges} bind:this={article} onclick={(event) => wb.act(click(event))}></article>
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
  <div class="p-marks" bind:this={marks} onclick={openChange}></div>
</section>
{#if view.cell}<CellWas />{/if}
<!-- The selection stays while the button is pressed. -->
{#if offer}<button class="note-offer" style:left="{offer.left}px" style:top="{offer.top}px" onpointerdown={(event) => event.preventDefault()} onclick={() => { offer = null; wb.act(wb.writeNote()); }}><Icon name="bubble" size={14} />{t('Escribir una nota')}</button>{/if}

<script>
  import { getContext } from 'svelte';
  import { t, currentLanguage } from '../i18n.svelte.js';
  import Icon from './Icon.svelte';
  import { extensionOf, iconOf, isProse, labelOf } from '../lib/fileTypes.js';
  import { encodingNames } from '../lib/workbench.svelte.js';
  import { wordCount } from '../lib/words.js';
  const wb = getContext('wb');
  const pane = getContext('pane');
  const view = getContext('view');
  const tab = $derived(pane.selected);
  const doc = $derived(tab?.doc);
  const words = $derived(wordCount(doc?.text ?? '', currentLanguage()));
  const lines = $derived(doc?.text ? doc.text.split('\n').length : 0);
  const saveState = $derived.by(() => {
    if (!doc) return '';
    if (doc.conflict) return t('El archivo cambió en el disco mientras lo editabas.');
    if (doc.dirty) return doc.path ? t('Guardando…') : t('Sin guardar · Ctrl+S');
    if (doc.path && doc.savedAt) return '✓ ' + t('Guardado');
    return '';
  });
  const modeLabel = $derived({ read: t('LECTURA'), edit: t('EDITOR'), source: t('CÓDIGO FUENTE'), split: t('DIVIDIDA') }[pane.selected?.mode]);
</script>

<footer class="p-status">
  {#if !tab?.history}
  <span class="muted"><Icon name={doc?.viewer ? iconOf(doc.kind) : 'text'} /></span>
  {#if doc?.viewer}
    <span class="p-stat-kind">{extensionOf(doc.path).toUpperCase()}</span><span>·</span><span class="p-stat-viewed">{pane.selected.viewed}</span>
  {:else if isProse(doc?.kind ?? 'markdown')}
    <span class="p-stat-words">{words} {t('palabras')}</span><span>·</span><span class="p-stat-minutes">{Math.max(1, Math.ceil(words / 220))} {t('min de lectura')}</span><span>·</span>
  {:else}
    <span class="p-stat-lines">{lines} {t('líneas')}</span><span>·</span><span class="p-stat-kind">{labelOf(doc.kind)}</span><span>·</span>
  {/if}
  {#if !doc?.viewer}<span class="p-stat-progress">{Math.round(view.progress * 100)}%</span>{/if}
  {/if}
  <span class="spacer"></span>
  {#if pane.selected?.lines.result}
    <button class="p-git-toggle" class:active={wb.prefs.values.lineChanges} aria-pressed={wb.prefs.values.lineChanges}
      title={t('Marca en el texto lo que cambiaron otros programas desde la última vez que lo viste. No es lo mismo que el estado de Git.')}
      onclick={() => wb.act(wb.prefs.update({ lineChanges: !wb.prefs.values.lineChanges }))}>± {t('Marcas de cambios')}</button>
  {/if}
  {#if wb.updates.ready && wb.panes.at(-1) === pane}
    <button class="p-update" title={t('Reinicia DocDazi y vuelve a abrir tus documentos. Si no, se instala al salir.')} onclick={() => wb.act(wb.updates.install())}>{t('Actualizar a %s', wb.updates.ready)}</button>
  {/if}
  {#if doc?.earlier}<span class="p-source" title={doc.earlier.path}>{t('Versión anterior')} · {t('Solo lectura')}</span>{/if}
  {#if doc?.link}<span class="p-source" title={doc.link}>{new URL(doc.link).host} · {t('Solo lectura')}</span>{/if}
  {#if !doc?.viewer && !tab?.history}
    <span class="p-save-state">{saveState}</span>
    <span class="accent-dot"></span>
    <span class="p-mode-label">{modeLabel}</span>
    <span class="p-encoding">{encodingNames[doc?.encoding ?? 'utf-8']}</span>
  {/if}
</footer>

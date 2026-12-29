<script>
  // Above the text while the file has changes that were not looked at.
  import { getContext } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import { fileName } from '../lib/fileTypes.js';
  import { reasonOf, wholeOf } from '../lib/changes.svelte.js';
  import Icon from './Icon.svelte';
  const wb = getContext('wb');
  const pane = getContext('pane');
  const view = getContext('view');
  const tab = $derived(pane.selected);
  const lines = $derived(tab.lines);
  const result = $derived(lines.result);
  /** Places to go to one by one. */
  const count = $derived(lines.offPage ? 0 : result?.changes.length ?? 0);
  const next = $derived(wb.changes.beside(lines.path));
  /** After the last place comes the next file. */
  const onward = $derived(!!next && (!count || lines.at === count - 1));
  const whole = $derived(result && wholeOf(result.state, result.why));
  const text = $derived.by(() => {
    if (!result) return '';
    const { state, from, why, changes, rewritten } = result;
    if (state === 'new') return t('Archivo nuevo: todo es nuevo');
    if (state === 'renamed') return t('Cambió de nombre: antes era %s. El contenido es el mismo', fileName(from));
    if (state === 'deleted') return why || result.old === null ? `${t('Este archivo se eliminó')} · ${reasonOf(why)}` : t('Este archivo se eliminó. Esto es lo que tenía');
    if (why) return `${t('Cambió, pero no se puede ver qué tenía antes')} · ${reasonOf(why)}`;
    if (rewritten) return t('Reescrito casi por completo');
    if (!changes.length) return t('Solo cambiaron espacios o líneas en blanco');
    if (lines.offPage) return changes.length === 1 ? t('1 cambio, que se ve en el código fuente') : t('%d cambios, que se ven en el código fuente', changes.length);
    if (lines.at !== null) return t('Cambio %d de %d', lines.at + 1, changes.length);
    return changes.length === 1 ? t('1 cambio desde la última vez que lo viste') : t('%d cambios desde la última vez que lo viste', changes.length);
  });
</script>

<div class="p-changebar" role="toolbar" aria-label={t('Cambios')}>
  <span class="where" title={text} aria-live="polite">{text}</span>
  {#if count}
    <button class="p-change-previous" disabled={!lines.at && !next} data-tip="{t('Cambio anterior')} · Shift+F8" aria-label={t('Cambio anterior')} onclick={() => wb.act(wb.changes.step(-1))}><Icon name="up" size={12} /><span class="label">{t('Anterior')}</span></button>
  {/if}
  {#if onward}
    <button class="p-change-next onward" data-tip="{t('Siguiente archivo')}: {fileName(next.path)} · F8" onclick={() => wb.act(wb.changes.step(1))}><span class="label">{t('Siguiente archivo')}:</span><span class="name">{fileName(next.path)}</span><Icon name="chevron" size={11} /></button>
  {:else if count}
    <button class="p-change-next" disabled={lines.at === count - 1} data-tip="{t('Cambio siguiente')} · F8" aria-label={t('Cambio siguiente')} onclick={() => wb.act(wb.changes.step(1))}><Icon name="down" size={12} /><span class="label">{t('Siguiente')}</span></button>
  {/if}
  {#if result?.rewritten}<button class="p-change-old" onclick={() => wb.changes.showOld(tab)}>{t('Ver el texto anterior')}</button>
  {:else if lines.offPage}<button class="p-change-source" onclick={() => view.showInSource()}>{t('Ver el código fuente')}</button>
  {:else if count}<button class="p-change-originals" class:active={lines.originals} aria-pressed={lines.originals} data-tip={t('Muestra u oculta el texto anterior de todos los cambios')} onclick={() => view.toggleOriginals()}>{t('Texto anterior')}</button>{/if}
  <span class="spacer"></span>
  {#if whole}<button class="p-change-restore" onclick={() => { view.focus(); wb.act(wb.changes.restoreFile(lines.path, result.state)); }}>{whole}</button>{/if}
  <button class="p-change-seen primary" data-tip="{t('Quita el archivo de la lista. Si vuelve a cambiar, aparece otra vez')} · Ctrl+D" onclick={() => { view.focus(); wb.act(wb.changes.see(tab)); }}><Icon name="done" size={13} />{t('Visto')}</button>
</div>

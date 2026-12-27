<script>
  // What a remark is about: where it is, and the words.
  import { t } from '../i18n.svelte.js';
  import { fileName } from '../lib/fileTypes.js';
  let { note, named = false, number = '' } = $props();
  const { cell, heading, start, end, quote } = $derived(note.place);
  const where = $derived(cell ? t('%s, columna “%s”', cell.row || '—', cell.name || cell.column + 1) : note.secret || !quote ? (end === start + 1 ? t('línea %d', end) : t('líneas %d–%d', start + 1, end)) : heading);
</script>

<span class="note-where">{[number, (named || number) && fileName(note.file), where].filter(Boolean).join(' · ')}</span>
<span class="note-quote">{note.secret ? t('Puede contener claves: solo se anota la línea') : quote || (cell ? t('vacío') : t('Sin texto'))}</span>

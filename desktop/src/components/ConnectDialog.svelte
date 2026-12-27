<script>
  // One sentence to give to the AI, which then connects itself: it shows what it would write before it does.
  import { getContext, onMount } from 'svelte';
  import { t } from '../i18n.svelte.js';
  const wb = getContext('wb');
  let dialog = $state();
  let how = $state.raw(null);
  const text = $derived(how ? `${t('Conecta DocDazi con este Claude Code. Si trabajas dentro de WSL, ejecuta:')}\n${how.wsl}\n${t('Si trabajas en Windows, ejecuta:')}\n${how.windows}\n${t('El comando solo muestra lo que escribiría y dónde. Enséñamelo tal cual y, cuando te diga que sí, ejecuta el mismo comando con --yes al final.')}` : '');
  onMount(() => {
    for (const open of document.querySelectorAll('dialog[open]')) open.close();
    dialog.showModal();
    wb.act((async () => { how = await wb.invoke('how_to_connect'); })());
  });
  async function copy() {
    await navigator.clipboard.writeText(text);
    dialog.close();
    wb.notify(t('Copiado: pégalo en tu conversación con Claude Code'));
  }
</script>

<dialog id="connect" bind:this={dialog} onclose={() => { wb.notes.connecting = false; }}>
  <form method="dialog">
    <h2>{t('Que la IA reciba tus notas sola')}</h2>
    <p>{t('Copia esto y pégaselo a Claude Code. Te enseñará lo que va a escribir y no escribe nada hasta que digas que sí. Se hace una sola vez.')}</p>
    <pre class="connect-text">{text}</pre>
    <p class="muted">{t('Funciona con Claude Code. Con otras IA, usa el botón de copiar.')} {t('Para quitarlo: docdazi disconnect.')}</p>
    <div class="dialog-foot"><span class="spacer"></span><button value="close">{t('Cerrar')}</button><button type="button" class="default" id="copy-connect" disabled={!how} onclick={() => wb.act(copy())}>{t('Copiar')}</button></div>
  </form>
</dialog>

<script>
  import { getContext, onMount } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import { accents } from '../lib/prefs.svelte.js';
  import { fileSize } from '../lib/fileTypes.js';
  let { dialog = $bindable(), openShortcuts, openChangelog, checkUpdates } = $props();
  const wb = getContext('wb');
  let terminals = $state.raw([]);
  onMount(() => wb.act((async () => { terminals = await wb.invoke('list_terminals'); })()));
  /** What is kept to compare with, in bytes. */
  let kept = $state(null);
  async function measure() { kept = await wb.invoke('seen_size'); }
  export function opened() { wb.act(measure()); }
  async function track(on) {
    await wb.prefs.update({ trackChanges: on });
    await wb.changes.refresh();
    await measure();
  }
  async function forget() {
    const question = `${t('¿Borrar las copias de lo que has visto?')}\n\n${t('Se borran las de todas las carpetas, y los cambios que no hayas visto dejan de mostrarse. Tus archivos no se tocan. Las carpetas abiertas empiezan de nuevo desde ahora.')}`;
    if (!(await wb.platform.confirm(question, t('Borrar las copias'), t('Cancelar')))) return;
    await wb.changes.forget();
    await measure();
  }
  const values = $derived(wb.prefs.values);
  const set = (patch) => wb.act(wb.prefs.update(patch));
  const groups = [
    ['theme', 'Apariencia', [['system', 'Sistema'], ['light', 'Claro'], ['dark', 'Oscuro']]],
    ['width', 'Ancho del texto', [['narrow', 'Estrecho'], ['normal', 'Normal'], ['wide', 'Ancho'], ['full', 'Completo']]],
    ['language', 'Idioma', [['system', 'Sistema'], ['zh-Hans', '简体中文', true], ['en', 'English', true], ['es', 'Español', true]]],
  ];
</script>

<dialog id="settings" bind:this={dialog}>
  <form method="dialog">
    <h2>{t('Preferencias')}</h2>
    {#each groups as [key, label, options] (key)}
      <!-- svelte-ignore a11y_label_has_associated_control -->
      <label class="field"><span>{t(label)}</span>
        <div class="segmented wide" data-setting={key}>
          {#each options as [value, text, literal] (value)}
            <button type="button" {value} class:active={values[key] === value} onclick={() => set({ [key]: value })}>{literal ? text : t(text)}</button>
          {/each}
        </div>
      </label>
    {/each}
    <div class="field"><span>{t('Color de acento')}</span>
      <div id="accents">
        {#each Object.entries(accents).filter(([name]) => name !== 'system') as [name, color] (name)}
          <button type="button" data-accent={name} title={name} style:background={color} class:active={values.accent === name} onclick={() => set({ accent: name })}></button>
        {/each}
      </div>
    </div>
    {#if terminals.length > 1}
      <label class="field inline"><span>{t('Terminal')}</span>
        <select id="terminal-setting" value={terminals.find(({ id }) => id === values.terminal)?.id ?? terminals[0].id} onchange={(event) => set({ terminal: event.target.value })}>
          {#each terminals as { id, name } (id)}<option value={id}>{name}</option>{/each}
        </select>
      </label>
    {/if}
    <hr>
    <div class="field"><span>{t('Ver los cambios')}</span>
      <label class="toggle"><input type="checkbox" id="track-setting" checked={values.trackChanges} onchange={(event) => wb.act(track(event.target.checked))}><span>{t('Mostrar lo que cambian otros programas en la carpeta de trabajo')}</span></label>
      <p class="setting-note">{t('Para comparar se guarda en este equipo una copia de los archivos que has visto. De los que pueden contener claves solo se anota si cambiaron. Si lo apagas, no se guardan copias nuevas; las que ya hay se quedan en este equipo hasta que pulses «Borrar las copias». Al encenderlo se compara con ellas, y también aparece lo que hayas guardado aquí mientras tanto.')}</p>
      <div class="setting-line"><button type="button" id="forget-seen" disabled={!kept} onclick={() => wb.act(forget())}>{t('Borrar las copias')}</button>{#if kept !== null}<span class="muted">{fileSize(kept)}</span>{/if}</div>
    </div>
    <div class="field"><span>{t('Notas para la IA')}</span>
      <p class="setting-note">{t('Conectado, Claude Code recibe tus notas en cuanto las envías y puede abrirte documentos aquí. Todo pasa por archivos de este equipo.')}</p>
      <div class="setting-line"><button type="button" id="connect-ai" onclick={() => { wb.notes.connecting = true; }}>{t('Conectar una IA…')}</button></div>
    </div>
    <hr>
    <label class="toggle"><input type="checkbox" id="remote-setting" checked={values.remote} onchange={(event) => set({ remote: event.target.checked })}><span>{t('Cargar siempre imágenes remotas')}</span></label>
    <label class="toggle"><input type="checkbox" id="update-setting" checked={values.updates} onchange={(event) => set({ updates: event.target.checked })}><span>{t('Buscar actualizaciones automáticamente')}</span></label>
    <div class="dialog-foot">
      <button type="button" class="link-button" id="settings-shortcuts" onclick={openShortcuts}>{t('Atajos de teclado')}</button>
      <button type="button" class="link-button" id="check-updates" onclick={checkUpdates}>{t('Buscar actualizaciones')}</button>
      <button type="button" class="link-button" id="open-changelog" onclick={openChangelog}>{t('Novedades')}</button>
      <span class="spacer"></span>
      <button value="close" class="default">{t('Cerrar')}</button>
    </div>
  </form>
</dialog>

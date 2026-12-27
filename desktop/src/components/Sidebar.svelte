<script>
  import { getContext } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import mark from '../../../docs/brand/docdazi-mark.svg';
  import Icon from './Icon.svelte';
  import PopMenu from './PopMenu.svelte';
  import WorkspaceTree from './WorkspaceTree.svelte';
  import Recent from './Recent.svelte';
  import ChangesList from './ChangesList.svelte';
  import Favorites from './Favorites.svelte';
  import Mentions from './Mentions.svelte';
  import { openMenu } from '../lib/contextMenu.svelte.js';
  import { folderTitle } from '../lib/folder.svelte.js';
  let { actions } = $props();
  const wb = getContext('wb');
  const folders = $derived(wb.recent.folders);
</script>

<aside id="sidebar">
  <div class="sidebar-head">
    <img class="brand-mark" src={mark} alt=""><span class="brand-name">{t('DocDazi')}</span>
    <span class="spacer"></span>
    <button id="new-button" class="icon-button" data-tip="{t('Nueva nota')} · Ctrl+N" aria-label={t('Nueva nota')} onclick={actions.newNote}><Icon name="note" /></button>
    <PopMenu id="open-more" icon="down" size={10} text={t('Abrir')} label={t('Abrir desde un archivo, un enlace o una carpeta')}>
      <button role="menuitem" onclick={actions.openDialog}><span>{t('Archivo de este equipo…')}</span><kbd>Ctrl+O</kbd></button>
      <button role="menuitem" onclick={actions.openFolder}><span>{t('Carpeta de trabajo…')}</span><kbd>Ctrl+Shift+O</kbd></button>
      <button role="menuitem" onclick={actions.openFolderInNewWindow}><span>{t('Abrir carpeta en una ventana nueva…')}</span></button>
      <button role="menuitem" onclick={actions.openLink}><span>{t('Abrir enlace…')}</span><kbd>Ctrl+L</kbd></button>
      <hr>
      <button role="menuitem" onclick={() => actions.openPicker('files')}><span>{t('Abrir rápido…')}</span><kbd>Ctrl+Alt+P</kbd></button>
      <button role="menuitem" onclick={() => actions.openPicker('text')}><span>{t('Buscar en la carpeta…')}</span><kbd>Ctrl+Alt+Shift+F</kbd></button>
      {#if folders.length}
        <hr>
        <div class="menu-label">{t('Carpetas recientes')}</div>
        {#each folders as path (path)}
          <button role="menuitem" class="recent-folder" title="{path}\n{t('Ctrl+clic: en una ventana nueva')}" onclick={(event) => actions.openRecentFolder(event, path)} oncontextmenu={(event) => openMenu(event, { recentFolder: path })}><span>{folderTitle(path, folders)}</span></button>
        {/each}
        <hr>
        <button role="menuitem" onclick={() => wb.act(wb.invoke('clear_recent_folders'))}><span>{t('Vaciar la lista de carpetas recientes')}</span></button>
      {/if}
    </PopMenu>
  </div>
  <!-- One per folder: the search and the open folders belong to it. -->
  {#key wb.folder}<WorkspaceTree openFolder={actions.openFolder} />{/key}
  <Favorites />
  <ChangesList />
  <Mentions />
  <Recent />
  <div class="sidebar-foot">
    <button id="sidebar-settings" data-tip="{t('Ajustes')} · Ctrl+," onclick={actions.openSettings}><Icon name="gear" size={14} />{t('Ajustes')}</button>
  </div>
</aside>

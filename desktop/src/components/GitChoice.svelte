<script>
  // A list to choose from, under the button that opened it. With many entries it can be searched.
  import { onMount } from 'svelte';
  import { t } from '../i18n.svelte.js';
  import VirtualList from './VirtualList.svelte';
  /** `items`: `{ key, name, mark }`; `find(query)`: the items for what is typed, when the list has not all of them; null: a later answer comes. */
  let { items, title = '', placeholder, box, find = null, pick, close } = $props();
  const MANY = 12;
  const HEIGHT = 32;
  let pop = $state(), field = $state();
  let query = $state('');
  let answered = $state.raw(null);
  const many = $derived(!!find || items.length > MANY);
  const shown = $derived.by(() => {
    const words = query.trim().toLowerCase();
    if (!words) return items;
    return find ? answered ?? items : items.filter(({ name }) => name.toLowerCase().includes(words));
  });
  let at = $state(0);

  async function type() {
    at = 0;
    if (!find) return;
    if (!query.trim()) { answered = null; return; }
    const found = await find(query);
    if (found && query.trim()) answered = found;
  }

  onMount(() => {
    pop.showPopover();
    at = Math.max(0, items.findIndex(({ mark }) => mark));
    const { width, height } = pop.getBoundingClientRect();
    pop.style.left = `${Math.max(6, Math.min(box.left, window.innerWidth - width - 8))}px`;
    pop.style.top = `${Math.max(6, Math.min(box.bottom + 4, window.innerHeight - height - 8))}px`;
    (field ?? pop).focus();
    reveal();
  });

  function reveal() {
    const list = pop.querySelector('.virtual');
    if (at * HEIGHT < list.scrollTop) list.scrollTop = at * HEIGHT;
    else if ((at + 1) * HEIGHT > list.scrollTop + list.clientHeight) list.scrollTop = (at + 1) * HEIGHT - list.clientHeight;
  }

  function choose(item) {
    pop.hidePopover();
    pick(item);
  }

  function key(event) {
    const by = { ArrowDown: 1, ArrowUp: -1 }[event.key];
    if (event.isComposing || (!by && event.key !== 'Enter')) return;
    event.preventDefault();
    event.stopPropagation();
    if (!shown.length) return;
    if (!by) { choose(shown[Math.min(at, shown.length - 1)]); return; }
    at = (at + by + shown.length) % shown.length;
    reveal();
  }
</script>

{#snippet row(item)}
  <button role="option" tabindex="-1" aria-selected={shown[at] === item} class:at={shown[at] === item} title={item.name} onclick={() => choose(item)}><span>{item.name}</span>{#if item.mark}<small>✓</small>{/if}</button>
{/snippet}

<!-- A popover closes by itself on Escape and on a click elsewhere. -->
<div class="menu git-choice" popover="auto" role="listbox" tabindex="-1" aria-label={title || placeholder} bind:this={pop} onkeydown={key} ontoggle={(event) => { if (event.newState === 'closed') close(); }}>
  {#if title}<div class="menu-label">{title}</div>{/if}
  {#if many}<input type="text" spellcheck="false" {placeholder} aria-label={placeholder} bind:this={field} bind:value={query} oninput={type}>{/if}
  <div class="git-choices" style:height="{Math.min(shown.length || 1, 11) * HEIGHT}px">
    <VirtualList items={shown} height={HEIGHT} key={(item) => item.key} {row}>
      {#snippet empty()}<p class="none">{t('Nada coincide.')}</p>{/snippet}
    </VirtualList>
  </div>
</div>

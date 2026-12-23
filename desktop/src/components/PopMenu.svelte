<script>
  import Icon from './Icon.svelte';
  // A button and the menu it opens. The browser closes it on Escape and on a click elsewhere.
  // With `text` the button shows its name, and `label` only explains it.
  let { id, icon, size = 13, text, label, active = false, children } = $props();
  let button = $state(), menu = $state();

  function place() {
    const at = button.getBoundingClientRect();
    menu.style.left = `${Math.min(at.left, window.innerWidth - menu.offsetWidth - 4)}px`;
    menu.style.top = `${at.bottom + 4}px`;
  }
</script>

<button {id} class={text ? 'text-button' : 'icon-button tiny'} class:active bind:this={button} popovertarget="{id}-menu" aria-haspopup="menu" title="" data-tip={label} aria-label={text ?? label}>{text}<Icon name={icon} {size} /></button>
<!-- svelte-ignore a11y_click_events_have_key_events, a11y_interactive_supports_focus -->
<div id="{id}-menu" class="menu" popover="auto" role="menu" bind:this={menu} ontoggle={(event) => { if (event.newState === 'open') place(); }} onclick={() => menu.hidePopover()}>
  {@render children()}
</div>

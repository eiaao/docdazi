<script>
  import Icon from './Icon.svelte';
  // A button and the menu it opens. The browser closes it on Escape and on a click elsewhere.
  // With `text` the button shows its name, and `label` only explains it. `open`: whether it is.
  let { id, icon, size = 13, text, label, active = false, open = $bindable(false), children } = $props();
  let button = $state(), menu = $state();

  function place() {
    const at = button.getBoundingClientRect();
    menu.style.left = `${Math.max(4, Math.min(at.left, window.innerWidth - menu.offsetWidth - 4))}px`;
    menu.style.top = `${at.bottom + 4}px`;
    menu.style.maxHeight = `${window.innerHeight - at.bottom - 12}px`;
  }

  /** The arrows go through what can be chosen or typed in. */
  function move(event) {
    const step = { ArrowDown: 1, ArrowUp: -1 }[event.key];
    if (!step || !open) return;
    event.preventDefault();
    const items = [...menu.querySelectorAll('button:enabled, input')];
    const at = items.indexOf(document.activeElement);
    items[at < 0 ? (step > 0 ? 0 : items.length - 1) : (at + step + items.length) % items.length].focus();
  }
</script>

<button {id} class={text ? 'text-button' : 'icon-button tiny'} class:active bind:this={button} popovertarget="{id}-menu" aria-haspopup="menu" title="" data-tip={label} aria-label={text ?? label} onkeydown={move}>{text}<Icon name={icon} {size} /></button>
<!-- svelte-ignore a11y_click_events_have_key_events, a11y_interactive_supports_focus -->
<div id="{id}-menu" class="menu" popover="auto" role="menu" bind:this={menu} onbeforetoggle={(event) => { open = event.newState === 'open'; }} ontoggle={(event) => { if (event.newState === 'open') place(); }} onkeydown={move} onclick={() => menu.hidePopover()}>
  {@render children()}
</div>

<script>
  import { getContext } from 'svelte';
  const wb = getContext('wb');
  let visible = $state(false);
  $effect(() => {
    if (!wb.message) { visible = false; return; }
    visible = true;
    const timer = setTimeout(() => { visible = false; }, wb.message.action ? 8000 : 4500);
    return () => clearTimeout(timer);
  });
</script>

<div id="toast" role="status" hidden={!visible}>
  <span>{wb.message?.text}</span>
  {#if wb.message?.action}<button onmousedown={(event) => event.preventDefault()} onclick={() => { visible = false; wb.act(wb.message.action.run()); }}>{wb.message.action.label}</button>{/if}
</div>

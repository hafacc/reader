<!-- @component
The two steps to join the Android beta, in a modal dialog opened from the app or by a link to `#beta`.
-->
<script lang="ts">
  import X from "@lucide/svelte/icons/x";
  import { beta } from "#lib/beta.svelte.ts";
  import { copy } from "#lib/copy.ts";
  import BetaSteps from "./beta-steps.svelte";

  let dialog = $state<HTMLDialogElement>();

  $effect(() => {
    if (beta.open && !dialog?.open) {
      dialog?.showModal();
    } else if (!beta.open && dialog?.open) {
      dialog.close();
    }
  });

  function close(): void {
    beta.open = false;
  }
</script>

<!-- a tap on the backdrop closes it, as Escape does -->
<dialog
  closedby="any"
  bind:this={dialog}
  class="bg-page text-ink m-auto w-[calc(100%-2rem)] max-w-md rounded-lg p-0 shadow-lg backdrop:bg-black/40"
  aria-labelledby="beta-title"
  onclose={close}
>
  <div class="flex flex-col gap-4 p-6">
    <div class="flex items-start justify-between gap-4">
      <h2 id="beta-title" class="font-reading text-2xl leading-tight font-bold">
        {copy.betaTitle}
      </h2>
      <button
        type="button"
        class="text-muted hover:bg-side -m-1.5 rounded-md p-1.5"
        aria-label={copy.close}
        onclick={close}
      >
        <X class="size-5" />
      </button>
    </div>
    <p class="text-muted">{copy.betaIntro}</p>
    <BetaSteps />
    <p class="text-muted text-sm">{copy.betaAnywhere}</p>
  </div>
</dialog>

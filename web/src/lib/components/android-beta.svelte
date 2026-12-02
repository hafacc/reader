<!-- @component
What Android browsers get in place of the app: it needs the Chrome extension, which Android can't run.
-->
<script lang="ts">
  import { openBeta } from "#lib/beta.svelte.ts";
  import { copy } from "#lib/copy.ts";
</script>

<main class="grid h-full place-items-center overflow-y-auto p-6">
  <div class="flex max-w-md flex-col gap-4">
    <h1 class="font-reading text-3xl font-bold text-balance">
      {copy.androidTitle}
    </h1>
    <p class="text-muted">{copy.androidBody}</p>
    <button
      type="button"
      class="bg-accent text-page self-start rounded px-4 py-2 text-sm font-semibold"
      onclick={openBeta}
    >
      {copy.joinBeta}
    </button>
  </div>
</main>

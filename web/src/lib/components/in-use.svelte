<!-- @component Says a sign-in was not connected because it, or its email address, belongs to another Reader account, and where to delete that one. -->
<script lang="ts">
  import { copy } from "#lib/copy.ts";
  import type { AccountProvider } from "#lib/sync/accounts.ts";

  const {
    provider,
    emailOnly,
  }: {
    /** The sign-in that was not connected. */
    provider: AccountProvider;
    /** Whether only its email address belongs to the other account. */
    emailOnly: boolean;
  } = $props();
</script>

{#if emailOnly}
  {copy.syncEmailTaken}
{:else if provider === "google.com"}
  {copy.syncGoogleInUse}
{:else}
  {copy.syncAppleInUse}
{/if}
<a class="underline" href="/delete" target="_blank" rel="noopener noreferrer"
  >{copy.deletePageLink}</a
>
{copy.syncInUseSteps}

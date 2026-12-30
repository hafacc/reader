<script lang="ts">
  import { onMount } from "svelte";
  import { fade } from "svelte/transition";
  import { AccountDeletion } from "#lib/account-deletion.svelte.ts";
  import AppleListed from "#lib/components/apple-listed.svelte";
  import Logo from "#lib/components/logo.svelte";
  import PageHead from "#lib/components/page-head.svelte";
  import ProviderButton from "#lib/components/provider-button.svelte";
  import { firebaseConfig } from "#lib/config.ts";
  import { copy } from "#lib/copy.ts";
  import { ACCOUNT_PROVIDERS } from "#lib/sync/accounts.ts";

  const deletion = new AccountDeletion(async () => {
    const { deletionBackend, finishSignOut } = await import(
      "#lib/sync/firebase.ts"
    );
    await finishSignOut(firebaseConfig);
    return deletionBackend(firebaseConfig);
  });

  // written at build time with no account known, the page shows its states only once running
  let mounted = $state(false);
  let reduceMotion = $state(false);
  onMount(() => {
    reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;
    mounted = true;
  });
  const shift = $derived({ duration: reduceMotion ? 0 : 200 });

  const button =
    "inline-flex min-h-11 w-full items-center justify-center gap-2.5 rounded-lg px-5 py-2.5 text-sm font-semibold transition-colors disabled:cursor-default disabled:opacity-60 sm:w-auto";
</script>

<PageHead
  path="delete"
  title={copy.deletePageTitle}
  description={copy.deleteSignInLine}
/>

<h1>{copy.deletePageTitle}</h1>

<div class="grid">
  {#if !mounted}
    <!-- nothing until the page knows who is signed in -->
  {:else if deletion.stage === "deleted"}
    <div class="col-start-1 row-start-1" in:fade={shift}>
      <p role="status">
        {#if deletion.appleListed}
          <AppleListed />
        {:else}
          {copy.deleteDone}
        {/if}
      </p>
      {@render inApps()}
    </div>
  {:else if deletion.view === "loading"}
    <div
      class="col-start-1 row-start-1 flex animate-[appear_200ms_ease-out_150ms_both] items-start justify-start pt-1 motion-reduce:animate-[appear_1ms_linear_150ms_both]"
      role="status"
      out:fade={shift}
    >
      <span aria-hidden="true"><Logo class="size-10" loading /></span>
      <span class="sr-only">{copy.deleteLoading}</span>
    </div>
  {:else if deletion.view === "signedIn"}
    <div class="col-start-1 row-start-1" in:fade={shift}>
      <p>
        {#if deletion.account}
          {copy.syncSignedInAs}
          <strong class="block [overflow-wrap:anywhere]"
            >{deletion.account}</strong
          >
        {:else}
          <strong>{copy.syncSignedInApple}</strong>
        {/if}
      </p>
      <p class="not-prose -mt-3 mb-5">
        <button
          type="button"
          class="text-accent text-sm underline underline-offset-4 hover:no-underline disabled:opacity-60"
          disabled={deletion.stage === "working"}
          onclick={() => deletion.useOtherAccount()}
        >
          {copy.deleteOtherAccount}
        </button>
      </p>
      <p>{copy.deleteExplain}</p>
      {#if deletion.stage === "failed"}
        {@render failed()}
      {:else if deletion.confirmBlocked}
        <p class="text-muted text-sm" role="alert">{copy.syncPopupBlocked}</p>
      {/if}
      <div class="not-prose mt-6">
        <button
          type="button"
          class="{button} bg-danger text-page hover:opacity-90"
          disabled={deletion.stage === "working"}
          onclick={() => deletion.remove()}
        >
          {copy.deleteEverything}
        </button>
      </div>
      {@render inApps()}
    </div>
  {:else}
    <div class="col-start-1 row-start-1" in:fade={shift}>
      {#if deletion.stage === "failed"}
        {@render failed()}
      {/if}
      <p>{copy.deleteSignInLine}</p>
      <div class="not-prose mt-6 flex flex-wrap gap-x-2 gap-y-3">
        {#each ACCOUNT_PROVIDERS as provider (provider)}
          <ProviderButton
            {provider}
            onpreload={() => deletion.preload()}
            onpress={() => deletion.signIn(provider)}
          />
        {/each}
      </div>
      {#if deletion.signInProblem === "blocked"}
        <p class="text-muted text-sm" role="alert">{copy.syncPopupBlocked}</p>
      {:else if deletion.signInProblem === "email-in-use"}
        <p class="text-muted text-sm" role="alert">{copy.deleteEmailInUse}</p>
      {:else if deletion.signInProblem === "failed"}
        <p class="text-muted text-sm" role="alert">{copy.syncSignInFailed}</p>
      {/if}
      {@render inApps()}
    </div>
  {/if}
</div>

{#snippet inApps()}
  <p class="text-muted mt-8 text-sm">{copy.deleteInApps}</p>
{/snippet}

{#snippet failed()}
  <p
    class="not-prose border-danger/40 bg-danger/10 text-danger my-5 rounded-lg border px-4 py-3 text-sm"
    role="alert"
  >
    {copy.deleteFailedPage}
  </p>
{/snippet}

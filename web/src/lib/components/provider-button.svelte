<!-- @component
  Signs in with one provider, in its own colors and with its own logo. Apple's is
  black on light and white on dark, its artwork as tall as the button and its
  title 43% of that height, as Apple's guidelines ask; Google's is the same size.
-->
<script lang="ts">
  import { copy } from "#lib/copy.ts";
  import type { AccountProvider } from "#lib/sync/accounts.ts";
  import AppleLogo from "./apple-logo.svelte";
  import GoogleMark from "./google-mark.svelte";

  const {
    provider,
    onpress,
    onpreload,
    disabled = false,
  }: {
    provider: AccountProvider;
    /** Called when it is pressed. */
    onpress: () => void;
    /** Called when a press is likely, to download sign-in ahead of it. */
    onpreload?: () => void;
    /** Whether the button is turned off. */
    disabled?: boolean;
  } = $props();
</script>

<button
  type="button"
  class="flex h-11 w-full max-w-sm items-center rounded-lg pr-10 pl-2 text-[19px] font-medium whitespace-nowrap transition-colors disabled:cursor-default disabled:opacity-60 {provider ===
  "apple.com"
    ? "bg-black text-white dark:bg-white dark:text-black"
    : "border border-line bg-page text-ink hover:bg-side"}"
  {disabled}
  onpointerenter={onpreload}
  onfocus={onpreload}
  onclick={onpress}
>
  {#if provider === "apple.com"}
    <AppleLogo />
    <span class="flex-1 text-center">{copy.syncContinueApple}</span>
  {:else}
    <span class="flex w-[31px] shrink-0 justify-center"><GoogleMark /></span>
    <span class="flex-1 text-center">{copy.syncContinueGoogle}</span>
  {/if}
</button>

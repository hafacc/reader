<!-- @component
  Signs in with one provider, in its own colors and with its own logo. Apple's is
  black on light and white on dark, its artwork as tall as the button and its
  title 43% of that height, as Apple's guidelines ask; Google's is the same size.
  It takes taps 4 pixels above and below what is drawn.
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
  class="relative flex h-9 w-49 shrink-0 items-center rounded-lg pr-3 text-[15.5px] font-medium whitespace-nowrap transition-colors after:absolute after:inset-x-0 after:top-1/2 after:h-11 after:-translate-y-1/2 disabled:cursor-default disabled:opacity-60 {provider ===
  "apple.com"
    ? "bg-black pl-1 text-white dark:bg-white dark:text-black"
    : "border border-line gap-1.25 bg-page pl-2 text-ink hover:bg-side"}"
  {disabled}
  onpointerenter={onpreload}
  onfocus={onpreload}
  onclick={onpress}
>
  {#if provider === "apple.com"}
    <AppleLogo />
    <span>{copy.syncContinueApple}</span>
  {:else}
    <GoogleMark />
    <span>{copy.syncContinueGoogle}</span>
  {/if}
</button>

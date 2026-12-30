<script lang="ts">
  import User from "@lucide/svelte/icons/user";
  import { accountInitial } from "#lib/sync/accounts.ts";
  import type { SyncStatus } from "#lib/sync/host.ts";

  const {
    email,
    name = "",
    photo = "",
    status,
    size = 22,
    big = false,
  }: {
    email: string;
    /** The account's name, whose letter shows when Apple hides the email or gives none. */
    name?: string;
    /** The account's picture; the letter, or a person without one, shows until it loads, and instead when there is none or it fails. */
    photo?: string;
    status: SyncStatus;
    /** Width and height in pixels. */
    size?: number;
    /** The larger dot, set against the panel rather than the sidebar. */
    big?: boolean;
  } = $props();

  /** The dot's color: green synced, pulsing blue at work, amber when it needs attention, gray otherwise. */
  const tone = $derived.by((): string => {
    const tones: Record<SyncStatus, string> = {
      synced: "bg-ok",
      syncing: "bg-accent motion-safe:animate-dot",
      connecting: "bg-accent motion-safe:animate-dot",
      error: "bg-star",
      waiting: "bg-star",
      offline: "bg-muted",
      off: "bg-muted",
    };
    return tones[status];
  });

  const initial = $derived(accountInitial(email, name));

  let loadedPhoto = $state("");
  let failedPhoto = $state("");
</script>

<span class="relative inline-flex" aria-hidden="true">
  <span
    class="bg-accent text-page inline-flex shrink-0 items-center justify-center rounded-full leading-none font-[650]"
    style:width="{size}px"
    style:height="{size}px"
    style:font-size="{size / 2}px"
    >{#if initial}
      {initial}
    {:else}
      <User class="size-2/3" />
    {/if}</span
  >
  {#if photo !== "" && photo !== failedPhoto}
    <!-- biome-ignore lint/a11y/noNoninteractiveElementInteractions: the letter shows until the picture loads, and stays when it fails -->
    <img
      src={photo}
      alt=""
      referrerpolicy="no-referrer"
      class="absolute inset-0 size-full rounded-full object-cover {loadedPhoto ===
      photo
        ? ""
        : "opacity-0"}"
      onload={() => {
        loadedPhoto = photo;
      }}
      onerror={() => {
        failedPhoto = photo;
      }}
    >
  {/if}
  <span
    class="absolute rounded-full border-2 {big
      ? "-right-px -bottom-px size-[13px] border-panel"
      : "-right-0.5 -bottom-0.5 size-[9px] border-side"} {tone}"
  ></span>
</span>

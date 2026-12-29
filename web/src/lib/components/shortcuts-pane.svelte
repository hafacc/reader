<script lang="ts">
  import ArrowLeft from "@lucide/svelte/icons/arrow-left";
  import LogOut from "@lucide/svelte/icons/log-out";
  import X from "@lucide/svelte/icons/x";
  import { untrack } from "svelte";
  import { feedbackUrl, sourceUrl } from "#lib/config.ts";
  import { copy } from "#lib/copy.ts";
  import type { Reader } from "#lib/reader.svelte.ts";
  import { ACCOUNT_PROVIDERS } from "#lib/sync/accounts.ts";
  import { type Retention, retentionFromDays } from "#lib/sync/documents.ts";
  import type { SyncStatus as Status } from "#lib/sync/host.ts";
  import type { InfoPage } from "#lib/types.ts";
  import AccountAvatar from "./account-avatar.svelte";
  import AppleListed from "./apple-listed.svelte";
  import ConfirmButton from "./confirm-button.svelte";
  import InUse from "./in-use.svelte";
  import PhoneBar from "./phone-bar.svelte";
  import ProviderButton from "./provider-button.svelte";
  import Segmented from "./segmented.svelte";
  import SyncStatus from "./sync-status.svelte";

  const {
    reader,
    onback,
    onpage,
  }: {
    reader: Reader;
    onback: () => void;
    /** Show the privacy policy, the terms or how to reach support. */
    onpage: (page: InfoPage) => void;
  } = $props();

  const pages: { page: InfoPage; label: string }[] = [
    { page: "privacy", label: copy.privacy },
    { page: "terms", label: copy.terms },
    { page: "contact", label: copy.contact },
  ];

  const sync = $derived(reader.sync);

  $effect(() => {
    if (sync.signedIn) {
      // its own state is not what this waits on
      untrack(() => reportFailure(sync.refreshAccount()));
    } else {
      sync.preload();
    }
  });

  const missingProviders = $derived(
    ACCOUNT_PROVIDERS.filter((provider) => !sync.providers.includes(provider)),
  );

  /** Show a failed account action in the usual sync notice. */
  function reportFailure(action: Promise<void>): void {
    action.catch((error: unknown) => {
      console.error("Reader sync:", error);
      reader.notify(copy.syncError);
    });
  }

  /** The status icon's color, matching the avatar's dot. */
  const statusColor: Record<Status, string> = {
    synced: "text-ok",
    syncing: "text-accent",
    connecting: "text-accent",
    error: "text-star",
    waiting: "text-star",
    offline: "text-muted",
    off: "text-muted",
  };

  type RetentionKey = "30" | "90" | "365" | "forever";

  const retentionOptions: { value: RetentionKey; label: string }[] = [
    { value: "30", label: copy.retention30 },
    { value: "90", label: copy.retention90 },
    { value: "365", label: copy.retention365 },
    { value: "forever", label: copy.retentionForever },
  ];

  function retentionKey(retention: Retention): RetentionKey {
    return (
      retentionOptions.find(({ value }) => value === String(retention))
        ?.value ?? "forever"
    );
  }

  function chooseRetention(key: RetentionKey): void {
    reportFailure(
      sync.setRetention(
        key === "forever" ? "forever" : retentionFromDays(Number(key)),
      ),
    );
  }

  const shortcuts: { keys: string[]; label: string; either?: boolean }[] = [
    { keys: ["j"], label: copy.keyNext },
    { keys: ["k"], label: copy.keyPrevious },
    { keys: ["v", "o"], label: copy.keyOriginal, either: true },
    { keys: ["s"], label: copy.keyStar },
    { keys: ["m"], label: copy.keyRead },
    { keys: ["Shift", "A"], label: copy.keyAllRead },
    { keys: ["r"], label: copy.keyRefresh },
    { keys: ["Shift", "R"], label: copy.keyRefreshAll },
    { keys: ["u"], label: copy.keyUnread },
    { keys: ["a"], label: copy.keyAdd },
    { keys: [","], label: copy.keySettings },
    { keys: ["b"], label: copy.keySidebar },
    { keys: ["]"], label: copy.keyNextFeed },
    { keys: ["["], label: copy.keyPreviousFeed },
    { keys: ["g", "a"], label: copy.keyGoAll },
    { keys: ["g", "s"], label: copy.keyGoStarred },
    { keys: ["Esc"], label: copy.keyClose },
    { keys: ["?"], label: copy.keyHelp },
  ];
</script>

<section class="flex h-full min-h-0 flex-col">
  <PhoneBar title={copy.syncHeading} label={copy.back} onpress={onback}>
    <ArrowLeft class="size-5" />
  </PhoneBar>
  <div class="min-h-0 flex-1 overflow-y-auto px-5 py-8 md:px-12 md:py-10">
    <div class="mx-auto flex max-w-xl flex-col gap-6">
      <!-- on a phone the account screen's title is in its bottom bar alone -->
      <div class="hidden items-start justify-between gap-4 md:flex">
        <h1 class="font-reading text-3xl leading-tight font-bold">
          {copy.accountTitle}
        </h1>
        <button
          type="button"
          class="text-muted hover:bg-side hidden rounded-md p-1.5 md:block"
          aria-label={copy.close}
          onclick={onback}
        >
          <X class="size-5" />
        </button>
      </div>

      <section
        class="border-line flex flex-col items-start gap-3 rounded-lg border p-4 text-sm"
      >
        <h2 class="hidden font-semibold md:block">{copy.syncHeading}</h2>
        {#if sync.status === "waiting"}
          <p class="text-muted">
            {#if sync.accountLabel}
              {copy.syncSignedInAs}
              <span class="text-ink [overflow-wrap:anywhere]"
                >{sync.accountLabel}</span
              >
            {:else}
              {copy.syncSignedInApple}
            {/if}
          </p>
          <p>{copy.syncSwitchBody}</p>
          <div class="flex flex-wrap gap-2">
            <button
              type="button"
              class="border-line hover:bg-side rounded-lg border px-3 py-2"
              onclick={() => reportFailure(sync.replaceLocal())}
            >
              {copy.syncSwitchReplace}
            </button>
            <button
              type="button"
              class="border-line hover:bg-side rounded-lg border px-3 py-2"
              onclick={() => reportFailure(sync.signOut())}
            >
              {copy.syncSwitchCancel}
            </button>
          </div>
        {:else if sync.hasAccount}
          <div class="flex w-full min-w-0 items-center gap-3">
            <AccountAvatar
              email={sync.email}
              name={sync.name}
              photo={sync.photo}
              status={sync.status}
              size={40}
              big
            />
            {#if sync.accountLabel}
              <span class="flex min-w-0 flex-col leading-snug">
                <span class="text-muted">{copy.syncSignedInAs}</span>
                <span class="text-ink [overflow-wrap:anywhere]"
                  >{sync.accountLabel}</span
                >
              </span>
            {:else}
              <span>{copy.syncSignedInApple}</span>
            {/if}
          </div>
          <p class="flex items-center gap-2">
            <SyncStatus
              status={sync.status}
              class="size-4 {statusColor[sync.status]}"
            />
            {sync.statusText}
          </p>
          {#if sync.loadingOlder}
            <p class="text-muted">{copy.syncLoadingOlder}</p>
          {/if}
          <div class="flex w-full flex-col gap-2">
            <span class="font-medium">{copy.syncSignIns}</span>
            {#each sync.providers as provider (provider)}
              <p class="flex justify-between gap-4">
                <span
                  >{provider === "google.com"
                    ? copy.syncGoogle
                    : copy.syncApple}</span
                >
                <span class="text-muted">{copy.syncConnected}</span>
              </p>
            {/each}
            {#each missingProviders as provider (provider)}
              <p class="text-muted">
                {provider === "google.com"
                  ? copy.syncConnectGoogle
                  : copy.syncConnectApple}
              </p>
              <ProviderButton
                {provider}
                disabled={sync.connecting || sync.deleting}
                onpress={() => reportFailure(sync.connect(provider))}
              />
              {#if sync.connectProblem}
                <p class="text-danger" role="alert">
                  {#if sync.connectProblem === "blocked"}
                    {copy.syncPopupBlocked}
                  {:else if sync.connectProblem === "failed"}
                    {copy.syncConnectFailed}
                  {:else}
                    <InUse
                      {provider}
                      emailOnly={sync.connectProblem === "email-in-use"}
                    />
                  {/if}
                </p>
              {/if}
            {/each}
          </div>
          <div class="flex w-full flex-col gap-2">
            <span class="font-medium">{copy.retentionLabel}</span>
            <Segmented
              label={copy.retentionLabel}
              options={retentionOptions}
              value={retentionKey(sync.retention)}
              onchange={chooseRetention}
            />
            <p class="text-muted">{copy.retentionNote}</p>
          </div>
          <button
            type="button"
            class="border-line hover:bg-side flex items-center gap-1.5 rounded-lg border px-3 py-2"
            onclick={() => reportFailure(sync.signOut())}
          >
            <LogOut class="size-3.5" />
            {copy.syncSignOut}
          </button>
          <p class="text-muted">{copy.syncDeleteHint}</p>
          <ConfirmButton
            label={sync.deleting ? copy.syncDeleting : copy.syncDeleteAccount}
            confirmLabel={copy.syncDeleteConfirm}
            disabled={sync.deleting}
            onconfirm={() => sync.deleteAccount()}
          />
          {#if sync.deleteProblem}
            <p class="text-muted" role="alert">
              {sync.deleteProblem === "blocked"
                ? copy.syncPopupBlocked
                : copy.syncDeleteFailed}
            </p>
          {/if}
        {:else}
          <p class="text-muted">{copy.syncExplain}</p>
          {#each ACCOUNT_PROVIDERS as provider (provider)}
            <ProviderButton
              {provider}
              disabled={sync.status === "connecting"}
              onpress={() => sync.signIn(provider)}
            />
          {/each}
          {#if sync.signInProblem === "blocked"}
            <p class="text-muted" role="alert">{copy.syncPopupBlocked}</p>
          {:else if sync.signInProblem === "email-in-use"}
            <p class="text-muted" role="alert">{copy.syncEmailInUse}</p>
          {:else if sync.signInProblem === "failed"}
            <p class="text-muted" role="alert">{copy.syncSignInFailed}</p>
          {:else if sync.deleteProblem}
            <p class="text-danger" role="alert">{copy.syncDeleteUnfinished}</p>
          {:else if sync.appleListed}
            <p class="text-muted" role="alert"><AppleListed /></p>
          {/if}
        {/if}
        <p class="text-muted flex flex-wrap gap-x-4 gap-y-1 text-xs">
          {#each pages as { page, label } (page)}
            <button
              type="button"
              class="hover:text-ink underline"
              onclick={() => onpage(page)}
            >
              {label}
            </button>
          {/each}
          <a
            class="hover:text-ink underline"
            href={feedbackUrl}
            target="_blank"
            rel="noopener noreferrer"
            >{copy.feedback}</a
          >
          <a
            class="hover:text-ink underline"
            href={sourceUrl}
            target="_blank"
            rel="noopener noreferrer"
            >{copy.source}</a
          >
        </p>
      </section>

      <!-- on a phone this pane is the account screen: no key list -->
      <h2 class="font-reading -mb-3 hidden text-lg font-bold md:block">
        {copy.shortcutsTitle}
      </h2>
      <ul class="divide-line hidden flex-col divide-y text-sm md:flex">
        {#each shortcuts as shortcut (shortcut.label)}
          <li class="flex items-center justify-between gap-4 py-2.5">
            <span>{shortcut.label}</span>
            <span class="flex shrink-0 items-center gap-1.5">
              {#each shortcut.keys as key, index (index)}
                {#if shortcut.either && index > 0}
                  <span class="text-muted text-xs">/</span>
                {/if}
                <kbd
                  class="border-line bg-side min-w-6 rounded-md border px-1.5 py-0.5 text-center font-mono text-xs"
                  >{key}</kbd
                >
              {/each}
            </span>
          </li>
        {/each}
      </ul>
    </div>
  </div>
</section>

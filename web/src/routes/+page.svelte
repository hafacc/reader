<script lang="ts">
  import Menu from "@lucide/svelte/icons/menu";
  import { onMount, untrack } from "svelte";
  import { fade, fly } from "svelte/transition";
  import { BETA_HASH, openBeta } from "#lib/beta.svelte.ts";
  import AddFeed from "#lib/components/add-feed.svelte";
  import AddPane from "#lib/components/add-pane.svelte";
  import AndroidBeta from "#lib/components/android-beta.svelte";
  import Article from "#lib/components/article.svelte";
  import BetaDialog from "#lib/components/beta-dialog.svelte";
  import EntryList from "#lib/components/entry-list.svelte";
  import InfoPane from "#lib/components/info-pane.svelte";
  import InstallExtension from "#lib/components/install-extension.svelte";
  import IosUnavailable from "#lib/components/ios-unavailable.svelte";
  import Logo from "#lib/components/logo.svelte";
  import PhoneBar from "#lib/components/phone-bar.svelte";
  import ProviderButton from "#lib/components/provider-button.svelte";
  import SettingsPane from "#lib/components/settings-pane.svelte";
  import ShortcutsPane from "#lib/components/shortcuts-pane.svelte";
  import Sidebar from "#lib/components/sidebar.svelte";
  import SyncStatus from "#lib/components/sync-status.svelte";
  import { copy } from "#lib/copy.ts";
  import { firstRun } from "#lib/first-run.ts";
  import { isEdgeSwipe, type Point } from "#lib/gestures.ts";
  import { isInfoPage } from "#lib/info-page.ts";
  import { shortcutKey } from "#lib/keys.ts";
  import { isNarrow, NARROW_WIDTH } from "#lib/layout.ts";
  import { detectPlatform, type Platform } from "#lib/platform.ts";
  import {
    COLLECT_MS,
    logFailure,
    Reader,
    viewKey,
  } from "#lib/reader.svelte.ts";
  import { applyReadingFont } from "#lib/reading-font.ts";
  import {
    ACCOUNT_PROVIDERS,
    type AccountProvider,
  } from "#lib/sync/accounts.ts";
  import type { InfoPage, Place } from "#lib/types.ts";
  import { goto } from "$app/navigation";
  import { asset } from "$app/paths";
  import { page } from "$app/state";

  // narrower than this, the sidebar stays an icon strip (opening over the list on hover) so the article keeps room
  const FULL_WIDTH = 1100;
  // how often to pick up what the extension found while the tab is hidden
  const HIDDEN_CHECK_MS = 60_000;
  // how long after g the second key of a go-to shortcut is awaited
  const GO_MS = 1200;
  const SIDEBAR_KEY = "h-reader:sidebar";

  const reader = new Reader();
  let lastSyncStatus = "";
  let screen = $state<Place["screen"]>("list");
  let detail = $state<Place["detail"]>("article");
  let menuOpen = $state(false);
  let collapsed = $state(false);
  let narrow = $state(false);
  let compact = $state(false);
  const sideCollapsed = $derived(collapsed || compact);
  let ready = $state(false);
  let platform = $state<Platform>("desktop");

  $effect.pre(() => {
    applyReadingFont(reader.readingFont);
  });

  onMount(() => {
    try {
      collapsed = localStorage.getItem(SIDEBAR_KEY) === "1";
    } catch {
      collapsed = false;
    }
    narrow = isNarrow();
    compact = isCompact();
    ready = true;
    platform = detectPlatform(navigator.userAgent, navigator.maxTouchPoints);
    openBetaFromHash();
    let stop: (() => void) | undefined;
    if (platform === "desktop") {
      stop = watchExtension();
    }
    return stop;
  });

  /** Show the Android beta steps when the address ends in `#beta`, as hafa.cc links here. */
  function openBetaFromHash(): void {
    if (location.hash === BETA_HASH) {
      openBeta();
    }
  }

  /** Start the reader and keep picking up what the extension finds; returns how to stop. */
  function watchExtension(): () => void {
    logFailure(reader.init());
    let lastCheck = Date.now();
    function check(): void {
      lastCheck = Date.now();
      if (reader.extension.version) {
        logFailure(reader.collect());
      } else if (reader.loaded) {
        logFailure(reader.connect());
      }
    }
    function onVisibility(): void {
      if (!document.hidden) {
        check();
      }
    }
    const timer = setInterval(() => {
      if (!document.hidden || Date.now() - lastCheck >= HIDDEN_CHECK_MS) {
        check();
      }
    }, COLLECT_MS);
    document.addEventListener("visibilitychange", onVisibility);
    // coming back from another window, as after installing the extension there, looks again at once
    window.addEventListener("focus", check);
    return () => {
      clearInterval(timer);
      document.removeEventListener("visibilitychange", onVisibility);
      window.removeEventListener("focus", check);
    };
  }

  /** The loading screen follows whether something that can still change the lists is loading. */
  $effect(() => {
    const busy = reader.loadingBusy;
    untrack(() => reader.updateGate(busy));
  });

  /** A sync error is said where the person is looking, not only in the sidebar. */
  $effect(() => {
    const { status } = reader.sync;
    if (status === "error" && lastSyncStatus !== "error") {
      reader.notify(copy.syncError);
    }
    lastSyncStatus = status;
  });

  $effect(() => {
    const place = here();
    if (ready) {
      remember(false, place);
    }
  });

  $effect(() => {
    const { place } = page.state;
    if (place && JSON.stringify(place) !== JSON.stringify(untrack(here))) {
      untrack(() => restore(place));
    }
  });

  function onResize(): void {
    narrow = isNarrow();
    compact = isCompact();
    if (!narrow) {
      menuOpen = false;
    }
  }

  function toggleCollapsed(): void {
    collapsed = !collapsed;
    try {
      localStorage.setItem(SIDEBAR_KEY, collapsed ? "1" : "0");
    } catch {
      // storage can be blocked; the choice just does not persist
    }
  }

  /** Whether the screen is wide enough for three columns only with the sidebar as an icon strip. */
  function isCompact(): boolean {
    return window.innerWidth >= NARROW_WIDTH && window.innerWidth < FULL_WIDTH;
  }

  function here(): Place {
    return {
      screen,
      detail,
      selection: $state.snapshot(reader.selection),
      entryId: reader.currentId,
    };
  }

  /** Record where the app is in the browser's history, as a new entry when `push`; the page itself does not change. */
  function remember(push: boolean, place: Place = here()): void {
    if (!push) {
      logFailure(
        goto(page.url.href, { state: { place }, shallow: true, replace: true }),
      );
    } else if (JSON.stringify(page.state.place) !== JSON.stringify(place)) {
      logFailure(goto(page.url.href, { state: { place }, shallow: true }));
    }
  }

  function restore(place: Place | undefined): void {
    screen = place?.screen ?? "list";
    detail = place?.detail ?? "article";
    reader.select(place?.selection ?? { kind: "all" });
    menuOpen = false;
    if (
      place?.entryId &&
      reader.entries.some((entry) => entry.id === place.entryId)
    ) {
      logFailure(reader.open(place.entryId));
    } else {
      logFailure(reader.close());
    }
  }

  function showList(): void {
    const leaving = screen !== "list";
    screen = "list";
    menuOpen = false;
    if (detail === "add") {
      detail = "article";
    }
    remember(leaving && isNarrow());
  }

  function showArticle(): void {
    const entering = screen !== "detail";
    screen = "detail";
    detail = "article";
    remember(entering && isNarrow());
  }

  const settingsShown = $derived(detail === "settings");
  const addShown = $derived(detail === "add");
  const helpShown = $derived(detail === "help");
  const infoShown = $derived(isInfoPage(detail) ? detail : undefined);

  function togglePane(kind: "settings" | "help"): void {
    if (detail === kind && (screen === "detail" || !isNarrow())) {
      back();
    } else {
      const entering = screen !== "detail";
      detail = kind;
      screen = "detail";
      remember(entering && isNarrow());
    }
  }

  /** What the reader with no feeds shows. */
  const emptyShows = $derived(
    firstRun(reader.sync.signedIn, reader.sync.status, reader.sync.feedsKnown),
  );

  /** Download sign-in ahead of a click, so its window opens straight from it. */
  function preloadSignIn(): void {
    if (!reader.sync.signedIn) {
      reader.sync.preload();
    }
  }

  /** Sign in from the empty reader; a failed or blocked sign-in opens the account to show why. */
  async function signInFromEmpty(provider: AccountProvider): Promise<void> {
    if (await reader.sync.signIn(provider)) {
      showAccount();
    }
  }

  function showAccount(): void {
    menuOpen = false;
    if (!(helpShown && (screen === "detail" || !isNarrow()))) {
      togglePane("help");
    }
  }

  /** Show the privacy policy, the terms or how to reach support. */
  function showInfo(shown: InfoPage): void {
    menuOpen = false;
    detail = shown;
    screen = "detail";
    remember(isNarrow());
  }

  function toggleSettings(): void {
    togglePane("settings");
  }

  function back(): void {
    if (isNarrow() && page.state.place !== undefined) {
      history.back();
    } else {
      detail = "article";
    }
  }

  function toggleMenu(): void {
    menuOpen = !menuOpen;
  }

  let edgeStart: Point | undefined;

  function onEdgeStart(event: TouchEvent): void {
    const [touch] = event.touches;
    edgeStart = touch && { x: touch.clientX, y: touch.clientY };
  }

  /** On a phone, a swipe in from the left edge opens the feed list. */
  function onEdgeEnd(event: TouchEvent): void {
    const [touch] = event.changedTouches;
    if (
      narrow &&
      touch &&
      edgeStart &&
      isEdgeSwipe(edgeStart, { x: touch.clientX, y: touch.clientY })
    ) {
      menuOpen = true;
    }
    edgeStart = undefined;
  }

  function startAdding(): void {
    const entering = screen !== "detail";
    menuOpen = false;
    detail = "add";
    screen = "detail";
    remember(entering && isNarrow());
  }

  function finishAdding(): void {
    detail = "article";
    screen = "list";
    remember(false);
  }

  let goPending = false;

  function startGo(): void {
    goPending = true;
    setTimeout(() => {
      goPending = false;
    }, GO_MS);
  }

  function goTo(key: string): void {
    const targets: Record<string, Place["selection"]> = {
      a: { kind: "all" },
      s: { kind: "starred" },
    };
    const target = targets[key];
    if (target) {
      reader.select(target);
      showList();
    }
  }

  function moveView(delta: number): void {
    reader.moveView(delta);
    showList();
  }

  const shortcuts: Record<string, () => void> = {
    j: () => logFailure(step(1)),
    k: () => logFailure(step(-1)),
    s: () => logFailure(reader.toggleStar()),
    m: () => logFailure(reader.toggleRead()),
    v: openOriginal,
    o: openOriginal,
    A: () => {
      if (reader.canMarkAllRead) {
        logFailure(reader.markAllRead());
      }
    },
    r: () => logFailure(reader.refreshView()),
    R: () => logFailure(reader.refresh()),
    u: () => reader.setUnreadOnly(!reader.unreadOnly),
    a: startAdding,
    ",": toggleSettings,
    "?": () => togglePane("help"),
    b: toggleCollapsed,
    "]": () => moveView(1),
    "[": () => moveView(-1),
    g: startGo,
    Escape: () => {
      if (menuOpen) {
        menuOpen = false;
      } else if (screen === "detail" || detail !== "article") {
        back();
      }
    },
  };

  async function step(delta: number): Promise<void> {
    const open = await reader.step(delta);
    if (open) {
      detail = "article";
      if (screen === "list" && isNarrow()) {
        showArticle();
      }
    } else if (isNarrow() && screen === "detail") {
      back();
    }
  }

  function openOriginal(): void {
    if (reader.current?.url) {
      window.open(reader.current.url, "_blank", "noopener,noreferrer");
    }
  }

  function onKeydown(event: KeyboardEvent): void {
    const { target } = event;
    const typing =
      target instanceof HTMLElement &&
      ["INPUT", "TEXTAREA", "SELECT"].includes(target.tagName);
    const modifier = event.metaKey || event.ctrlKey || event.altKey;
    if (reader.gateBlocks) {
      // the loading screen holds every key until it lets the person in
    } else if (typing) {
      if (event.key === "Escape" && target instanceof HTMLElement) {
        target.blur();
      }
    } else if (!modifier) {
      const key = shortcutKey(event.key, event.shiftKey);
      const action = shortcuts[key];
      if (goPending) {
        goPending = false;
        goTo(key);
        event.preventDefault();
      } else if (action && (key === "Escape" || !menuOpen)) {
        event.preventDefault();
        action();
      }
    }
  }
</script>

<!-- the title, description and link-preview tags are written into the built page by hooks.server.ts -->
<svelte:head>
  <link rel="manifest" href={asset("manifest.webmanifest")}>
</svelte:head>

<svelte:window
  onkeydown={onKeydown}
  onresize={onResize}
  onhashchange={openBetaFromHash}
/>

<BetaDialog />

{#if platform === "ios"}
  <IosUnavailable />
{:else if platform === "android"}
  <AndroidBeta />
{:else if !reader.checked}
  <main class="h-full"></main>
{:else if !reader.extension.version}
  <InstallExtension />
{:else}
  <main
    class="grid h-full grid-cols-1 overflow-x-clip md:grid-cols-[var(--side-width)_22rem_minmax(0,1fr)]"
    style:--side-width={sideCollapsed ? "3.5rem" : "14rem"}
    inert={reader.gateBlocks}
  >
    <div class="relative hidden min-h-0 md:block">
      <Sidebar
        {reader}
        collapsed={sideCollapsed}
        toggleable={!compact}
        ontoggle={toggleCollapsed}
        onpick={showList}
        onadd={startAdding}
        onaccount={showAccount}
        oncontact={() => showInfo("contact")}
      />
    </div>
    {#if reader.feeds.length === 0 && infoShown}
      <div class="min-h-0 md:col-span-2">
        <InfoPane page={infoShown} onback={back} onpage={showInfo} />
      </div>
    {:else if reader.feeds.length === 0 && helpShown}
      <div class="min-h-0 md:col-span-2">
        <ShortcutsPane {reader} onback={back} onpage={showInfo} />
      </div>
    {:else if reader.feeds.length === 0}
      <div
        class="flex min-h-0 flex-col md:col-span-2"
        role="presentation"
        ontouchstart={onEdgeStart}
        ontouchend={onEdgeEnd}
      >
        <div class="grid min-h-0 flex-1 place-items-center overflow-y-auto">
          {#if emptyShows === "syncing"}
            <p
              class="text-muted flex items-center gap-2 p-6 text-sm"
              aria-live="polite"
            >
              <SyncStatus
                status={reader.sync.status}
                class="text-accent size-4"
              />
              {reader.sync.statusText}
            </p>
          {:else}
            <div class="flex w-full max-w-md flex-col items-center">
              <AddFeed {reader} first ondone={finishAdding}>
                {#snippet signIn()}
                  {#if !reader.sync.signedIn}
                    <div
                      class="bg-accent-soft flex flex-col gap-3 rounded-xl p-4"
                    >
                      <p class="font-semibold">{copy.firstRunSignInLine}</p>
                      <p class="text-sm">{copy.firstRunSignIn}</p>
                      <div class="flex flex-wrap gap-x-2 gap-y-3">
                        {#each ACCOUNT_PROVIDERS as provider (provider)}
                          <ProviderButton
                            {provider}
                            onpreload={preloadSignIn}
                            onpress={() =>
                              logFailure(signInFromEmpty(provider))}
                          />
                        {/each}
                      </div>
                    </div>
                  {/if}
                {/snippet}
              </AddFeed>
              <button
                type="button"
                class="text-muted hover:text-ink mb-6 text-sm underline"
                onclick={() => showInfo("contact")}
              >
                {copy.contactUs}
              </button>
            </div>
          {/if}
        </div>
        <!-- the menu button is the way to sync from here -->
        <PhoneBar title={copy.appName} label={copy.feeds} onpress={toggleMenu}>
          <Menu class="size-5" />
        </PhoneBar>
      </div>
    {:else}
      <div
        class="min-h-0 {screen === "list"
          ? "block"
          : "hidden"} max-md:motion-safe:animate-list-in md:block"
        role="presentation"
        ontouchstart={onEdgeStart}
        ontouchend={onEdgeEnd}
      >
        <EntryList
          {reader}
          settingsOpen={settingsShown}
          shown={screen === "list" || !narrow}
          onopen={showArticle}
          onmenu={toggleMenu}
          onsettings={toggleSettings}
        />
      </div>
      <!-- each pane plays its animation again whenever it is shown after being hidden -->
      <div
        class="min-h-0 {screen === "detail"
          ? "block"
          : "hidden"} max-md:motion-safe:animate-screen-in md:block"
      >
        {#if helpShown}
          <ShortcutsPane {reader} onback={back} onpage={showInfo} />
        {:else if infoShown}
          <InfoPane page={infoShown} onback={back} onpage={showInfo} />
        {:else if addShown}
          <AddPane {reader} onback={back} ondone={finishAdding} />
        {:else if settingsShown}
          {#key viewKey(reader.selection)}
            <SettingsPane {reader} onback={back} />
          {/key}
        {:else}
          <Article {reader} onback={back} onstep={step} />
        {/if}
      </div>
    {/if}
  </main>
  {#if menuOpen}
    <div class="fixed inset-0 z-30 md:hidden" inert={reader.gateBlocks}>
      <button
        type="button"
        class="absolute inset-0 bg-black/40"
        aria-label={copy.close}
        onclick={toggleMenu}
        transition:fade={{ duration: 150 }}
      ></button>
      <div
        class="bg-side absolute inset-y-0 left-0 w-[85%] max-w-xs pt-[env(safe-area-inset-top)] pb-[env(safe-area-inset-bottom)] pl-[env(safe-area-inset-left)] shadow-xl"
        transition:fly={{ x: -320, duration: 200 }}
      >
        <Sidebar
          {reader}
          drawer
          ondismiss={() => {
            menuOpen = false;
          }}
          onpick={showList}
          onadd={startAdding}
          onaccount={showAccount}
          oncontact={() => showInfo("contact")}
        />
      </div>
    </div>
  {/if}
{/if}

{#if platform === "desktop" && reader.gateBlocks}
  <!-- opaque, so nothing half loaded shows; the logo appears only once loading is slow -->
  <div
    class="bg-page fixed inset-0 z-35 grid place-items-center"
    aria-busy="true"
    out:fade={{ duration: 150 }}
  >
    {#if reader.gate.phase === "shown"}
      <span in:fade={{ duration: 150 }}><Logo class="size-12" loading /></span>
    {/if}
  </div>
{/if}

<!-- mounted even when empty, so screen readers hear each notice as it appears -->
<div
  class="pointer-events-none fixed inset-x-0 bottom-[calc(env(safe-area-inset-bottom)+5rem)] z-40 flex justify-center px-4 md:bottom-[calc(env(safe-area-inset-bottom)+1rem)]"
  role="status"
>
  {#if reader.notice}
    <p
      class="bg-ink text-page pointer-events-auto max-w-md rounded-lg px-4 py-3 text-sm shadow-lg"
      transition:fly={{ y: 16, duration: 150 }}
    >
      {reader.notice}
    </p>
  {/if}
</div>

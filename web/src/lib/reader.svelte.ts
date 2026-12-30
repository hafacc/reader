import { SvelteSet } from "svelte/reactivity";
import { upgradedAddress } from "$shared/address.ts";
import { statusProblem } from "$shared/check.ts";
import { type ParsedFeed, parseFeed } from "$shared/feed.ts";
import {
  articleTopicGroups,
  DEFAULT_SETTINGS,
  groupOrder,
  hasWord,
  keeper,
  topicCounts,
  topicGroups,
  topicRanks,
  type ViewSettings,
} from "$shared/filter.ts";
import {
  type HttpsMatch,
  isPlainHttp,
  type KnownFeed,
  mapConcurrently,
  PROBE_CONCURRENCY,
  plainAddress,
  probeAllowed,
  probeHttps,
  sameFeed,
  settledAnswer,
  UNSETTLED_TRIES,
  webAddress,
} from "$shared/https.ts";
import { entryId, feedId } from "$shared/id.ts";
import type {
  FeedStatus,
  FetchOutcome,
  PulledFeed,
  TrackedFeed,
} from "$shared/protocol.ts";
import { discoverIconLinks, feedCandidates } from "$shared/resolve.ts";
import { overdueAt } from "$shared/schedule.ts";
import {
  feedSections,
  type SectionChip,
  sectionCounts,
  sectionOff,
  toggledSection,
} from "$shared/sections.ts";
import { copy } from "./copy.ts";
import { Database } from "./db.ts";
import { ExtensionClient } from "./extension.svelte.ts";
import {
  gateWakeAt,
  type LoadGate,
  OPENING_WAIT_MS,
  startGate,
  stepGate,
} from "./load-gate.ts";
import { parseOpml } from "./opml.ts";
import { compareEntries } from "./order.ts";
import {
  type AheadPicture,
  aheadPictures,
  neighborsOf,
  PictureFetcher,
  savingData,
  withinReach,
} from "./prefetch.ts";
import {
  type ReadingFont,
  storedReadingFont,
  storeReadingFont,
} from "./reading-font.ts";
import { excerpt, plainBody, sanitize } from "./sanitize.ts";
import { bodyHash } from "./sync/bodies.ts";
import { CLEARING_LOCK, finishClearing } from "./sync/clearing.ts";
import { bodyMayBeGone } from "./sync/documents.ts";
import type { LocalData, RemoteChange } from "./sync/host.ts";
import { FEED_TOMBSTONE, SETTINGS_TOMBSTONE } from "./sync/merge.ts";
import { Sync } from "./sync.svelte.ts";
import { inTurn, type TabNews, Tabs } from "./tabs.ts";
import { trackMessages } from "./track.ts";
import type { Entry, Feed, SavedSettings, Selection } from "./types.ts";
import { isWebAddress, normalizeUrl } from "./urls.ts";

const UNREAD_KEY = "h-reader:unread-only";
/** How often the page picks up what the extension has found while it is shown. */
export const COLLECT_MS = 3000;
// shortest time the refreshing marks stay on, so a quick check is still seen
const MIN_REFRESH_MS = 700;
// most addresses tried while looking for a feed
const MAX_DISCOVERY_TRIES = 12;
// most drains in a row while the extension says more is waiting; the next tick takes the rest
const MAX_DRAINS = 20;
// how long a notice stays up
const NOTICE_MS = 4000;
// longest delay setTimeout takes; a later time is reached in steps
const MAX_TIMER_MS = 2 ** 31 - 1;
const VIEW_KEY = "h-reader:view";
// Feedly's public feed search, reached through the extension
const SEARCH_ADDRESS = "https://cloud.feedly.com/v3/search/feeds";
// Feedly writes a feed's id as "feed/" and its address
const FEED_PREFIX = /^feed\//u;

/** New entries with their bodies, waiting to be added. */
interface PreparedEntries {
  /** The new entries. */
  entries: Entry[];
  /** Article bodies by entry id. */
  bodies: Map<string, string>;
}

/**
 * A feed's entries not in `known`, with their bodies and body hashes,
 * ready for `commitEntries`; their ids are added to `known`.
 */
async function prepareEntries(
  feed: Feed,
  parsed: ParsedFeed,
  known: Set<string>,
): Promise<PreparedEntries> {
  const now = Date.now();
  const entries: Entry[] = [];
  const bodies = new Map<string, string>();
  const ids = await Promise.all(
    parsed.entries.map((item) => entryId(feed.id, item.guid)),
  );
  for (const [index, item] of parsed.entries.entries()) {
    const id = ids[index];
    if (id && !known.has(id)) {
      known.add(id);
      entries.push({
        id,
        feedId: feed.id,
        guid: item.guid,
        title: item.title,
        url: upgradedAddress(item.url),
        published: item.published || now,
        dated: item.published !== 0,
        author: item.author,
        imageUrl: upgradedAddress(item.imageUrl),
        excerpt: item.summary || excerpt(item.html),
        summary: item.summary,
        categories: item.categories,
        categorySchemes: item.categorySchemes ?? [],
        sourceUrl: upgradedAddress(item.sourceUrl ?? ""),
        read: false,
        starred: false,
        addedAt: now,
        position: index,
        bodyHash: "",
        // marks never set here, so any the account already has win
        updatedAt: 0,
      });
      bodies.set(id, item.html);
    }
  }
  const hashes = await Promise.all(
    entries.map((entry) => bodyHash(bodies.get(entry.id) ?? "")),
  );
  for (const [index, entry] of entries.entries()) {
    entry.bodyHash = hashes[index] ?? "";
  }
  return { entries, bodies };
}

/**
 * Ask the browser to keep this site's storage when space runs low, as PLAN
 * promises; unsupported or refused, the app works the same.
 */
function askToPersist(): void {
  if (typeof navigator !== "undefined" && navigator.storage?.persist) {
    navigator.storage.persist().catch(() => false);
  }
}

/** A feed in the sidebar, with what it is ordered by. */
export interface FeedRow {
  /** The feed. */
  feed: Feed;
  /** Its unread count. */
  unread: number;
  /** Whether its last checks failed. */
  failing: boolean;
}

/** A top-level sidebar item: a group with its feeds, or a feed on its own. */
export type TreeRow =
  | {
      kind: "folder";
      /** Group name. */
      name: string;
      /** Unread count of the group view. */
      unread: number;
      /** Whether every feed in it is failing. */
      failing: boolean;
      /** Its feeds, in sidebar order. */
      feeds: FeedRow[];
    }
  | {
      kind: "feed";
      /** The feed's row. */
      row: FeedRow;
      /** Its unread count. */
      unread: number;
      /** Whether it is failing. */
      failing: boolean;
      /** Its name. */
      name: string;
    };

function sortRows(rows: FeedRow[]): FeedRow[] {
  return rows.sort((first, second) =>
    byUnread(first, second, first.feed.title, second.feed.title),
  );
}

/** Most unread first, then working before failing, then by name. */
function byUnread(
  first: { unread: number; failing: boolean },
  second: { unread: number; failing: boolean },
  firstName: string,
  secondName: string,
): number {
  return (
    second.unread - first.unread ||
    Number(first.failing) - Number(second.failing) ||
    firstName.localeCompare(secondName)
  );
}

/** Whether a filter is on, off, or off in only some of the feeds it covers. */
export type FilterState = "on" | "off" | "mixed";

/** Which of a feed's word lists. */
export type WordList = "hideWords" | "onlyWords";

/** Whether a filter is on, off or mixed, given whether each feed has it off. */
function filterState(offs: readonly boolean[]): FilterState {
  const offCount = offs.filter(Boolean).length;
  let state: FilterState = "mixed";
  if (offCount === 0) {
    state = "on";
  } else if (offCount === offs.length) {
    state = "off";
  }
  return state;
}

/** A test of whether an entry stays; built from a view's settings once for many entries. */
type Keeper = (entry: Entry) => boolean;

/** Whether a view's keeper keeps an entry; a view with no settings keeps everything. */
function keptBy(keeps: Keeper | undefined, entry: Entry): boolean {
  return keeps === undefined || keeps(entry);
}

/** How an OPML import went. */
export interface ImportResult {
  /** Feeds the file lists with a web address. */
  found: number;
  /** How many of them were new and added. */
  added: number;
  /** Plain http feeds left out because no https version was found. */
  skipped: number;
}

/** What a list of feeds says of one plain http feed, to try it over https. */
function listedFeed(url: string, title: string, siteUrl: string): KnownFeed {
  return { url, title, siteUrl, guids: [], links: [] };
}

/** A feed found by searching, ready to subscribe to. */
export interface FeedHit {
  /** Feed address. */
  url: string;
  /** Feed name. */
  title: string;
  /** What the feed says it is about. */
  description: string;
  /** Picture address; empty for none. */
  icon: string;
  /** Feedly's subscriber count. */
  subscribers: number;
}

function siteAddress(address: string): string {
  let site = address;
  try {
    site = `${new URL(address).origin}/`;
  } catch {
    site = address;
  }
  return site;
}

/** Run a task without waiting for it, logging a failure rather than leaving it unhandled. */
export function logFailure(task: Promise<unknown>): void {
  task.catch((error: unknown) => {
    console.error("Reader:", error);
  });
}

/** The address a site usually serves its small picture at. */
export function faviconFor(address: string): string {
  let icon = "";
  try {
    icon = `${new URL(address).origin}/favicon.ico`;
  } catch {
    icon = "";
  }
  return icon;
}

function isHit(value: unknown): value is {
  feedId: string;
  title?: string;
  description?: string;
  iconUrl?: string;
  website?: string;
  subscribers?: number;
} {
  return (
    typeof value === "object" &&
    value !== null &&
    "feedId" in value &&
    typeof value.feedId === "string"
  );
}

function toSelection(value: unknown): Selection {
  let selection: Selection = { kind: "all" };
  if (typeof value === "object" && value !== null && "kind" in value) {
    if (value.kind === "starred") {
      selection = { kind: "starred" };
    } else if (
      value.kind === "folder" &&
      "name" in value &&
      typeof value.name === "string"
    ) {
      selection = { kind: "folder", name: value.name };
    } else if (
      value.kind === "feed" &&
      "id" in value &&
      typeof value.id === "string"
    ) {
      selection = { kind: "feed", id: value.id };
    }
  }
  return selection;
}

/** Key under which a view's settings are saved. */
export function viewKey(selection: Selection): string {
  let key: string;
  if (selection.kind === "folder") {
    key = `folder:${selection.name}`;
  } else if (selection.kind === "feed") {
    key = `feed:${selection.id}`;
  } else {
    key = selection.kind;
  }
  return key;
}

/** Order items by a saved position, keeping the given order for unsaved ones, which go last. */
function holdOrder<Item>(
  items: Item[],
  keyOf: (item: Item) => string,
  rank: Map<string, number> | undefined,
): Item[] {
  let result = items;
  if (rank !== undefined) {
    result = items
      .map((item, index) => ({ item, index }))
      .sort(
        (first, second) =>
          (rank.get(keyOf(first.item)) ?? Number.POSITIVE_INFINITY) -
            (rank.get(keyOf(second.item)) ?? Number.POSITIVE_INFINITY) ||
          first.index - second.index,
      )
      .map(({ item }) => item);
  }
  return result;
}

/** Whether two lists hold the same articles in the same order, whatever their marks. */
function sameArticles(
  first: readonly Entry[],
  second: readonly Entry[],
): boolean {
  return (
    first.length === second.length &&
    first.every((entry, index) => {
      const other = second[index];
      // a mark change copies an entry and keeps its categories; new content comes as a new list
      return (
        other !== undefined &&
        other.id === entry.id &&
        other.categories === entry.categories
      );
    })
  );
}

/** Each article's section chips, worked out per feed from all of that feed's articles given and its site. */
function sectionsByEntry(
  entries: readonly Entry[],
  feeds: readonly Feed[],
): Map<string, SectionChip[]> {
  const sites = new Map(feeds.map((feed) => [feed.id, feed.siteUrl]));
  const byFeed = Map.groupBy(entries, (entry) => entry.feedId);
  const chips = new Map<string, SectionChip[]>();
  for (const [id, articles] of byFeed) {
    const site = sites.get(id) ?? "";
    for (const [index, sections] of feedSections(articles, site).entries()) {
      const article = articles[index];
      if (article !== undefined && sections.length > 0) {
        chips.set(article.id, sections);
      }
    }
  }
  return chips;
}

/** An open article's filters: its section chips, then its topics in one row per group. */
export interface ArticleFilters {
  /** Id of its feed, whose settings the chips change. */
  feedId: string;
  /** Its sections, outermost first. */
  sections: SectionChip[];
  /** Its topics, one row per group of the view. */
  topics: string[][];
}

/** Whether two copies of a feed say the same. */
function sameFields(first: Feed, second: Feed): boolean {
  const other = new Map<string, unknown>(Object.entries(second));
  return Object.entries(first).every(
    ([key, value]) => other.get(key) === value,
  );
}

/** Everything the interface shows, and the actions that change it. */
export class Reader {
  /** Subscribed feeds. */
  feeds = $state<Feed[]>([]);
  /**
   * Every stored article, without bodies. Not deeply reactive, which costs
   * too much with tens of thousands of articles: a change replaces the
   * changed entries with copies and the array with a new one.
   */
  entries = $state.raw<Entry[]>([]);
  /** The view the list shows. */
  selection = $state<Selection>({ kind: "all" });
  /** Saved settings by view key; see `viewKey`. */
  settings = $state<Record<string, SavedSettings>>({});
  /** Entries read in this view; they stay listed until the view changes. */
  pinned = $state.raw<Record<string, true>>({});
  /**
   * Topics each view filtered on before a tag was toggled from an article, by
   * settings key; the list keeps using them until the next refresh or view change.
   */
  heldTopics = $state<Record<string, string[]>>({});
  /** Only list articles not yet read, and feeds that have any; one switch for every view. */
  unreadOnly = $state(true);
  /** List the articles the filters hide too, until the view changes. */
  showFiltered = $state(false);
  /** Font for article text and titles on this browser. */
  readingFont = $state<ReadingFont>(storedReadingFont());
  /** Id of the open entry; empty when none is open. */
  currentId = $state("");
  /** Sanitized HTML of the open entry. */
  body = $state("");
  /** Sanitized HTML of entries near the open one, by entry id: its neighbors, ready before either is opened, and ones already shown. */
  aheadBodies = $state<Record<string, string>>({});
  /** Whether stored data has been read. */
  loaded = $state(false);
  /** Whether the extension has been looked for at least once. */
  checked = $state(false);
  /** Whether feeds are being checked. */
  refreshing = $state(false);
  /** Whether a feed is being searched for, added or imported. */
  adding = $state(false);
  /** A short message shown above the bottom of the screen; empty when none is up. */
  notice = $state("");
  /** Whether a feed's scheduled check is overdue, as the extension last reported. */
  overdue = $state(false);
  /** Whether the extension was checking or saving feeds when it last reported. */
  extensionChecking = $state(false);
  /** The loading screen, which holds the person while what can still change the lists loads; see `updateGate`. */
  gate = $state.raw<LoadGate>(startGate(Date.now()));
  /**
   * Ids of the articles the list may show; ones that arrive later wait until
   * the list is next settled (see `settle`), so rows never move under the
   * person. Undefined lets every article in.
   */
  heldEntries = $state.raw<ReadonlySet<string> | undefined>();
  /** Ids of the feeds the sidebar may list, held like `heldEntries`; undefined lets every feed in. */
  heldFeeds = $state.raw<ReadonlySet<string> | undefined>();
  /**
   * The list as it stood when a refresh the person asked for began: its view
   * and its articles' ids in order. That view lists exactly these, whatever
   * arrives or changes, until the refresh ends; undefined when none is held.
   */
  frozenList = $state.raw<
    { key: string; ids: readonly string[] } | undefined
  >();
  /** Refreshes the person asked for that have ended; the list goes back to its top at each. */
  refreshesEnded = $state(0);
  /** Imports whose feeds are being checked for the first time. */
  importing = $state(0);
  /** Whether the first look for the extension, and the take of what it found while the app was closed, has ended. */
  connected = $state(false);
  /** The browser extension that fetches feeds. */
  readonly extension = new ExtensionClient();
  /** Longest wait at opening for the checks of feeds past due. */
  openingWaitMs = OPENING_WAIT_MS;
  /** Optional sign-in and sync. */
  readonly sync = new Sync({
    local: (): LocalData => ({
      feeds: this.feeds,
      entries: this.entries,
      settings: this.settings,
      tombstones: this.tombstones,
    }),
    apply: (change): Promise<void> => this.applyRemote(change),
    body: (id): Promise<string> => this.storedBody(id),
    clear: (): Promise<void> => this.clearLocal(),
    forgetRemovals: (): Promise<void> => this.forgetRemovals(),
    renewFeeds: (ids): Promise<void> => this.renewFeeds(ids),
    tellTabs: (kind): void => this.tabs?.tell({ kind }),
  });

  private db: Database | undefined;
  /** The other open tabs, which share the database. */
  private tabs: Tabs | undefined;
  private noticeTimer: ReturnType<typeof setTimeout> | undefined;
  private overdueTimer: ReturnType<typeof setTimeout> | undefined;
  /** Bodies kept in memory when there is no database. */
  private readonly memoryBodies = new Map<string, string>();
  /** First pictures of those entries, by entry id. */
  private readonly nearPictures = new Map<string, AheadPicture[]>();
  /** Fetches those pictures ahead, so stepping either way shows them at once. */
  private readonly pictureFetcher = new PictureFetcher();
  /** Bodies being read or downloaded, by entry id, so one is never downloaded twice at once. */
  private readonly loadingBodies = new Map<string, Promise<string>>();
  /** Refreshes under way; they can overlap. */
  private refreshCount = 0;
  /** When each removed feed or setting was removed, by tombstone key. */
  private tombstones = new Map<string, number>();
  private draining: Promise<void> | undefined;
  /** Whether the extension has yet to forget the feeds cleared from this device. */
  private untold: boolean | undefined;
  private gateTimer: ReturnType<typeof setTimeout> | undefined;
  /** The `connect` under way, shared by every call that starts while it runs. */
  private connecting: Promise<void> | undefined;
  /** Whether the extension has been asked to check every feed since the app opened. */
  private checkedAll = false;
  /** Open entries not to mark read on leaving, since the person took that mark back or marked them unread. */
  private readonly keptUnread = new SvelteSet<string>();
  private readonly iconsTried = new Set<string>();
  /** Plain http feeds not to try over https again while the app is open: tried with a definite answer, being tried, or out of tries, by id. */
  private readonly httpTried = new Set<string>();
  /** Tries of each plain http feed's https address that got no definite answer since the app opened, by id. */
  private readonly httpMisses = new Map<string, number>();
  /** The view's articles as last counted; see `countedArticles`. */
  private lastCounted: readonly Entry[] = [];

  /**
   * Whether a refresh would help: a feed's scheduled check is overdue and
   * nothing is checking feeds now, so it clears once a refresh has saved them.
   */
  refreshSuggested = $derived(
    this.overdue &&
      !this.refreshing &&
      !this.extensionChecking &&
      this.extension.version !== "",
  );

  /**
   * Whether something that can still change the lists is loading: the stored
   * data, the extension and what it found while the app was closed, the
   * first check of imported feeds, or, while the person waits for it (see
   * `Sync.awaited`), the account's data, with or without the extension.
   */
  loadingBusy = $derived(
    !(this.checked && this.loaded) ||
      (this.extension.version !== "" &&
        (!this.connected || this.importing > 0)) ||
      (this.sync.awaited && this.accountArriving()),
  );

  /** Whether the loading screen holds the person: nothing behind it takes taps or keys. */
  gateBlocks = $derived(this.gate.phase !== "open");

  /** Whether the current view's articles have filters; Starred shows every starred article. */
  filtersApply = $derived(this.selection.kind !== "starred");

  /** Settings of the current view. */
  viewSettings = $derived(
    this.settings[viewKey(this.selection)] ?? DEFAULT_SETTINGS,
  );

  /** Entries that belong to the current view, before any rules. */
  baseEntries = $derived.by(() => {
    const { selection } = this;
    const feedFolders = new Map(
      this.feeds.map((feed) => [feed.id, feed.folder]),
    );
    return this.entries.filter((entry) => {
      let inView: boolean;
      if (selection.kind === "all") {
        inView = true;
      } else if (selection.kind === "starred") {
        inView = entry.starred;
      } else if (selection.kind === "folder") {
        inView = feedFolders.get(entry.feedId) === selection.name;
      } else {
        inView = entry.feedId === selection.id;
      }
      return inView;
    });
  });

  /** The current view in the chosen order, before any filter. */
  ordered = $derived.by(() => {
    const { sort } = this.viewSettings;
    return [...this.baseEntries].sort((first, second) =>
      compareEntries(first, second, sort),
    );
  });

  /** Ids of the entries the current view's words and topics keep. */
  kept = $derived.by(() => {
    const ids = new Set<string>();
    const keeps = this.keepsTest();
    for (const entry of this.baseEntries) {
      if (keeps(entry)) {
        ids.add(entry.id);
      }
    }
    return ids;
  });

  /** Whether the filters hide any article the current list would otherwise show. */
  filtersHide = $derived.by(() => {
    const unreadOnly = this.unreadOnly && this.selection.kind !== "starred";
    const { kept, pinned } = this;
    return this.baseEntries.some(
      (entry) =>
        !(
          kept.has(entry.id) ||
          (unreadOnly && entry.read && !pinned[entry.id])
        ),
    );
  });

  /** Entries in the current view, in the chosen order. */
  visible = $derived.by(() => {
    const frozen = this.frozenList;
    let shown: Entry[];
    if (frozen !== undefined && frozen.key === viewKey(this.selection)) {
      const byId = new Map(this.entries.map((entry) => [entry.id, entry]));
      shown = frozen.ids.flatMap((id) => {
        const entry = byId.get(id);
        return entry === undefined ? [] : [entry];
      });
    } else {
      const unreadOnly = this.unreadOnly && this.selection.kind !== "starred";
      const { kept, pinned, currentId, heldEntries, showFiltered } = this;
      shown = this.ordered.filter(
        (entry) =>
          entry.id === currentId ||
          ((heldEntries === undefined || heldEntries.has(entry.id)) &&
            (showFiltered || kept.has(entry.id)) &&
            !(unreadOnly && entry.read && !pinned[entry.id])),
      );
    }
    return shown;
  });

  /**
   * The current view's articles for counting topics and words: the same list
   * while only marks change, so the counts are not worked out again on every
   * read or star. Its marks may be out of date.
   */
  private readonly countedArticles = $derived.by(() => {
    if (!sameArticles(this.lastCounted, this.baseEntries)) {
      this.lastCounted = this.baseEntries;
    }
    return this.lastCounted;
  });

  /** The topics in the current view with how many articles carry each, commonest first. */
  topics = $derived(topicCounts(this.countedArticles));

  /** Each topic's place in `topics`, for ordering an article's topics. */
  topicOrder = $derived(topicRanks(this.topics));

  /** Each article's section chips in the current view, from its own feed's articles; none in Starred. */
  articleSections = $derived(
    this.filtersApply
      ? sectionsByEntry(this.countedArticles, this.feeds)
      : new Map<string, SectionChip[]>(),
  );

  /** The current view's sections with how many articles each covers, each followed by those under it. */
  sections = $derived(sectionCounts([...this.articleSections.values()]));

  /** The current view's topics in groups by the feed's schemes, the group covering most articles first. */
  topicGroups = $derived(topicGroups(this.countedArticles));

  /** Where each topic sits in `topicGroups`, for ordering an article's topics. */
  private readonly groupOrder = $derived(groupOrder(this.topicGroups));

  /** Feeds whose words and filters the current view's settings show and change; none in Starred. */
  filterFeedIds = $derived.by(() => {
    let ids: string[] = [];
    if (this.selection.kind === "all") {
      ids = this.feeds.map((feed) => feed.id);
    } else if (this.selection.kind !== "starred") {
      ids = this.viewFeedIds;
    }
    return ids;
  });

  /** The words of the current view's feeds that hide articles, each once whatever its capitals. */
  hideWords = $derived(this.wordsOf("hideWords"));

  /** The words of the current view's feeds that keep only matching articles, each once whatever its capitals. */
  onlyWords = $derived(this.wordsOf("onlyWords"));

  /** Feeds by each topic, lower-cased, that the current view's articles carry. */
  private readonly topicFeeds = $derived.by(() => {
    const feeds = new Map<string, Set<string>>();
    for (const entry of this.countedArticles) {
      for (const topic of entry.categories) {
        const key = topic.toLowerCase();
        const known = feeds.get(key) ?? new Set<string>();
        known.add(entry.feedId);
        feeds.set(key, known);
      }
    }
    return feeds;
  });

  /** Feeds by each section place that the current view's articles fall in. */
  private readonly sectionFeeds = $derived.by(() => {
    const feeds = new Map<string, Set<string>>();
    for (const entry of this.countedArticles) {
      for (const { place } of this.articleSections.get(entry.id) ?? []) {
        const known = feeds.get(place) ?? new Set<string>();
        known.add(entry.feedId);
        feeds.set(place, known);
      }
    }
    return feeds;
  });

  /** How many of the current view's articles have each of its words in the title or summary. */
  wordCounts = $derived.by(() => {
    const counts = new Map<string, number>();
    for (const word of [...this.hideWords, ...this.onlyWords]) {
      counts.set(
        word,
        this.countedArticles.filter((entry) => hasWord([word], entry)).length,
      );
    }
    return counts;
  });

  /** Name of the current view. */
  viewTitle = $derived.by(() => {
    const { selection } = this;
    let title: string = copy.allItems;
    if (selection.kind === "starred") {
      title = copy.starred;
    } else if (selection.kind === "folder") {
      title = selection.name;
    } else if (selection.kind === "feed") {
      title =
        this.feeds.find((feed) => feed.id === selection.id)?.title ?? title;
    }
    return title;
  });

  /** Feeds in the current view; empty means every feed. */
  viewFeedIds = $derived.by(() => {
    const { selection } = this;
    let ids: string[] = [];
    if (selection.kind === "folder") {
      ids = this.feeds
        .filter((feed) => feed.folder === selection.name)
        .map((feed) => feed.id);
    } else if (selection.kind === "feed") {
      ids = [selection.id];
    }
    return ids;
  });

  /** The open entry, if any. */
  current = $derived(this.entries.find((entry) => entry.id === this.currentId));

  /** Each saved view's filter, built once per change to the settings. */
  savedKeepers = $derived(
    new Map(
      Object.entries(this.settings).map(([key, saved]): [string, Keeper] => [
        key,
        keeper(saved),
      ]),
    ),
  );

  /**
   * Each feed's filter as the list uses it: with any topics held since a tag
   * was toggled from an article, built once per change.
   */
  private readonly heldKeepers = $derived.by(() => {
    const keepers = new Map<string, Keeper>();
    for (const key of new Set([
      ...Object.keys(this.settings),
      ...Object.keys(this.heldTopics),
    ])) {
      keepers.set(
        key,
        keeper(this.holding(key, this.settings[key] ?? DEFAULT_SETTINGS)),
      );
    }
    return keepers;
  });

  /**
   * Unread entries the lists would show: those each feed's own words and
   * topics keep, in the feed, its group and All items alike. Worked out again
   * only when entries, feeds or settings change.
   */
  unreadCounts = $derived.by(() => {
    const byFeed = new Map<string, number>();
    const byFolder = new Map<string, number>();
    let total = 0;
    const folderOf = new Map(this.feeds.map((feed) => [feed.id, feed.folder]));
    const keepers = this.savedKeepers;
    for (const entry of this.entries) {
      if (!entry.read && keptBy(keepers.get(`feed:${entry.feedId}`), entry)) {
        byFeed.set(entry.feedId, (byFeed.get(entry.feedId) ?? 0) + 1);
        const folder = folderOf.get(entry.feedId) ?? "";
        if (folder !== "") {
          byFolder.set(folder, (byFolder.get(folder) ?? 0) + 1);
        }
        total += 1;
      }
    }
    return { byFeed, byFolder, total };
  });

  /** Unread entries per feed id that the feed's own words and topics keep. */
  unreadByFeed = $derived(this.unreadCounts.byFeed);

  /** Unread entries in the current view that its filters keep. */
  viewUnread = $derived.by(() => {
    const counted = this.countedTest();
    return this.baseEntries.filter((entry) => !entry.read && counted(entry))
      .length;
  });

  /** Sidebar positions fixed at load and at each refresh; rows added later follow them. */
  frozenRank = $state<Map<string, number> | undefined>();

  /** The sidebar's groups, then its loose feeds, each most unread first, then working before failing, then by name; the order holds until the feeds are next refreshed. */
  tree = $derived.by((): TreeRow[] => {
    const rank = this.frozenRank;
    const rowOf = (feed: Feed): FeedRow => ({
      feed,
      unread: this.unreadByFeed.get(feed.id) ?? 0,
      failing: feed.error !== "",
    });
    const groups: TreeRow[] = this.folders.map((name): TreeRow => {
      const feeds = holdOrder(
        sortRows(this.feeds.filter((feed) => feed.folder === name).map(rowOf)),
        (row) => `feed:${row.feed.id}`,
        rank,
      );
      return {
        kind: "folder",
        name,
        feeds,
        unread: this.unreadCounts.byFolder.get(name) ?? 0,
        failing: feeds.every((row) => row.failing),
      };
    });
    groups.sort((first, second) =>
      byUnread(
        first,
        second,
        first.kind === "folder" ? first.name : "",
        second.kind === "folder" ? second.name : "",
      ),
    );
    const loose: TreeRow[] = holdOrder(
      sortRows(this.feeds.filter((feed) => !feed.folder).map(rowOf)),
      (row) => `feed:${row.feed.id}`,
      rank,
    ).map(
      (row): TreeRow => ({
        kind: "feed",
        row,
        unread: row.unread,
        failing: row.failing,
        name: row.feed.title,
      }),
    );
    return [
      ...holdOrder(groups, (group) => `folder:${group.name}`, rank),
      ...loose,
    ];
  });

  /**
   * Let everything that has arrived into the lists, as when the loading
   * screen lets the person in and after a refresh: the article list and the
   * sidebar take in new articles and feeds, and the sidebar's order is worked
   * out again.
   */
  settle(): void {
    this.freezeOrder();
    this.settleList();
    this.heldFeeds = new Set(this.feeds.map((feed) => feed.id));
  }

  /** Let every article that has arrived into the list. */
  private settleList(): void {
    this.heldEntries = new Set(this.entries.map((entry) => entry.id));
  }

  /**
   * Before articles or feeds arrive in the background: the articles wait for
   * the list to be next settled, even while it shows nothing, and a feed the
   * sidebar does not list now stays out until then too. Returns what to do
   * once they have arrived: a sidebar that listed nothing takes them in.
   */
  private holdLists(): () => void {
    const listedNow = this.feeds.filter((feed) => this.listed(feed));
    if (this.heldFeeds !== undefined) {
      this.heldFeeds = new Set(listedNow.map((feed) => feed.id));
    }
    return (): void => {
      if (listedNow.length === 0 && this.heldFeeds !== undefined) {
        this.freezeOrder();
        this.heldFeeds = new Set(this.feeds.map((feed) => feed.id));
      }
    };
  }

  /**
   * Bring the loading screen up to date with whether something that can
   * still change the lists is loading (`busy`); it runs again on its own
   * timer while it waits. Letting the person in settles the lists, drops
   * read articles from them, and stops the account's data from holding them
   * again until they next sign in.
   */
  updateGate(busy: boolean = this.loadingBusy, now = Date.now()): void {
    const before = this.gate;
    const next = stepGate(before, busy, now);
    if (
      next.phase !== before.phase ||
      next.busySince !== before.busySince ||
      next.shownSince !== before.shownSince ||
      next.timedOut !== before.timedOut
    ) {
      this.gate = next;
    }
    clearTimeout(this.gateTimer);
    const wake = gateWakeAt(next);
    this.gateTimer =
      wake === undefined
        ? undefined
        : setTimeout(() => this.updateGate(), Math.max(0, wake - Date.now()));
    if (before.phase !== "open" && next.phase === "open") {
      this.sync.awaited = false;
      // marks read elsewhere while the screen was up were never seen, so they leave with the rest
      this.pinned = {};
      this.settle();
    }
  }

  /** Whether the signed-in account's data is still arriving: sync is starting, or it has not caught up and is neither offline nor failing. */
  private accountArriving(): boolean {
    const { status, caughtUp } = this.sync;
    return (
      status === "connecting" ||
      (!caughtUp && (status === "syncing" || status === "synced"))
    );
  }

  /** Fix the sidebar order as the counts stand now. */
  freezeOrder(): void {
    this.frozenRank = undefined;
    const rank = new Map<string, number>();
    for (const item of this.tree) {
      if (item.kind === "folder") {
        rank.set(`folder:${item.name}`, rank.size);
        for (const row of item.feeds) {
          rank.set(`feed:${row.feed.id}`, rank.size);
        }
      } else {
        rank.set(`feed:${item.row.feed.id}`, rank.size);
      }
    }
    this.frozenRank = rank;
  }

  /** Every view the sidebar lists, in its order. */
  viewOrder = $derived.by((): Selection[] => {
    const order: Selection[] = [{ kind: "all" }, { kind: "starred" }];
    for (const item of this.tree) {
      order.push(...this.listedViews(item));
    }
    return order;
  });

  /** The views a sidebar item lists: a group then its listed feeds, or a feed. */
  private listedViews(item: TreeRow): Selection[] {
    const views: Selection[] = [];
    if (item.kind === "folder") {
      if (this.folderListed(item.name, item.feeds)) {
        views.push({ kind: "folder", name: item.name });
        for (const row of item.feeds) {
          if (this.listed(row.feed)) {
            views.push({ kind: "feed", id: row.feed.id });
          }
        }
      }
    } else if (this.listed(item.row.feed)) {
      views.push({ kind: "feed", id: item.row.feed.id });
    }
    return views;
  }

  /**
   * Whether the sidebar lists a feed: it is the one open, or it was there
   * when the sidebar was last settled and has something unread or unread
   * only is off.
   */
  listed(feed: Feed): boolean {
    const { selection } = this;
    return (
      (selection.kind === "feed" && selection.id === feed.id) ||
      ((this.heldFeeds === undefined || this.heldFeeds.has(feed.id)) &&
        (!this.unreadOnly || (this.unreadByFeed.get(feed.id) ?? 0) > 0))
    );
  }

  /** Whether the sidebar lists a group: it has a listed feed, or it is the one open. */
  folderListed(name: string, feeds: readonly FeedRow[]): boolean {
    const { selection } = this;
    return (
      feeds.some((row) => this.listed(row.feed)) ||
      (selection.kind === "folder" && selection.name === name)
    );
  }

  /** Unread entries All items would show. */
  unreadTotal = $derived(this.unreadCounts.total);

  /** Folder names in use, sorted. */
  folders = $derived(
    [...new Set(this.feeds.map((feed) => feed.folder).filter(Boolean))].sort(
      // Code-unit order, as Android's `sorted()` gives.
      (first, second) => Number(first > second) - Number(first < second),
    ),
  );

  /** Open the database, show what is stored, then pull anything new. */
  async init(): Promise<void> {
    askToPersist();
    try {
      this.db = await Database.open();
      // another tab may be clearing it now, or a sign-out may have been cut short before it was
      await inTurn(
        () => finishClearing(() => this.clearLocal()),
        CLEARING_LOCK,
      );
      const stored = await this.db.loadAll();
      this.feeds = stored.feeds;
      this.entries = stored.entries;
      const saved = await this.db.loadSettings();
      this.settings = Object.fromEntries(
        Object.entries(saved).map(([key, value]) => [
          key,
          { ...DEFAULT_SETTINGS, ...value },
        ]),
      );
      this.tombstones = await this.db.loadTombstones();
      await this.clearViewFilters();
      await this.markHttpFeeds();
    } catch {
      this.db = undefined;
    }
    this.restoreView();
    this.restoreUnreadOnly();
    this.freezeOrder();
    this.loaded = true;
    if (this.db) {
      this.tabs = new Tabs((news) => logFailure(this.hearTab(news)));
      this.sync.resume();
    }
    await this.connect();
  }

  /** Take in what another tab stored. */
  private async hearTab(news: TabNews): Promise<void> {
    if (news.kind === "lists") {
      await this.takeLists();
    } else if (news.kind === "send") {
      this.sync.sendNow();
    } else if (news.kind === "reopen") {
      this.reopen();
    } else {
      await this.takeEntries((await this.db?.entriesWith(news.ids)) ?? []);
    }
  }

  /** Stop at once, so nothing more is stored or sent from here, and open again. */
  private reopen(): void {
    this.tabs?.close();
    this.db?.close();
    this.sync.dispose();
    location.reload();
  }

  /** Bring the feeds up to date with the ones stored, which another tab may have changed. */
  private async takeFeeds(): Promise<void> {
    if (this.db) {
      // one added or changed here while the others are read is not in what is read
      const before = new Set(this.feeds.map((feed) => feed.id));
      const stored = new Map(
        (await this.db.loadFeeds()).map((feed) => [feed.id, feed]),
      );
      const added = [...stored.values()].filter((feed) => !before.has(feed.id));
      const entries = await this.db.entriesOf(added.map((feed) => feed.id));
      const known = new Set(this.feeds.map((feed) => feed.id));
      const gone = new Set([...before].filter((id) => !stored.has(id)));
      const fresh = added.filter((feed) => !known.has(feed.id));
      const changed = new Set<string>();
      for (const feed of this.feeds) {
        const other = stored.get(feed.id);
        if (
          other !== undefined &&
          other.updatedAt >= feed.updatedAt &&
          !sameFields(other, feed)
        ) {
          changed.add(feed.id);
        }
      }
      // every list is worked out again when the feeds are replaced, so only when they differ
      if (fresh.length + gone.size + changed.size > 0) {
        const arrived = this.holdLists();
        this.feeds = [
          ...this.feeds
            .filter((feed) => !gone.has(feed.id))
            .map((feed) =>
              changed.has(feed.id) ? (stored.get(feed.id) ?? feed) : feed,
            ),
          ...fresh,
        ];
        if (gone.size > 0) {
          this.entries = this.entries.filter(
            (entry) => !gone.has(entry.feedId),
          );
          this.select(this.selection);
        }
        arrived();
      }
      await this.takeEntries(entries);
    }
  }

  /** Bring the feeds, view settings and removals up to date with what is stored. */
  private async takeLists(): Promise<void> {
    await this.takeFeeds();
    if (this.db) {
      await this.takeSettings(this.db);
      await this.takeRemovals(this.db);
    }
  }

  private async takeSettings(db: Database): Promise<void> {
    const before = Object.keys(this.settings);
    const stored = await db.loadSettings();
    for (const [key, saved] of Object.entries(stored)) {
      if (saved.updatedAt >= (this.settings[key]?.updatedAt ?? 0)) {
        this.settings[key] = { ...DEFAULT_SETTINGS, ...saved };
      }
    }
    for (const key of before) {
      if (!(key in stored)) {
        delete this.settings[key];
      }
    }
  }

  private async takeRemovals(db: Database): Promise<void> {
    const before = new Set(this.tombstones.keys());
    const stored = await db.loadTombstones();
    for (const [key, when] of this.tombstones) {
      if (!(before.has(key) || stored.has(key))) {
        stored.set(key, when);
      }
    }
    this.tombstones = stored;
  }

  /** Take in entries as stored, all but those changed here since; one read in another tab stays listed until the view changes. */
  private async takeEntries(stored: readonly Entry[]): Promise<void> {
    const feedIds = new Set(this.feeds.map((feed) => feed.id));
    if (stored.some((entry) => !feedIds.has(entry.feedId))) {
      await this.takeFeeds();
    }
    const followed = new Set(this.feeds.map((feed) => feed.id));
    const byId = new Map(
      stored
        .filter((entry) => followed.has(entry.feedId))
        .map((entry) => [entry.id, entry]),
    );
    if (byId.size > 0) {
      this.pinRead([...byId.values()]);
      const arrived = this.holdLists();
      const known = new Set(this.entries.map((entry) => entry.id));
      this.entries = [
        ...this.entries.map((entry) => {
          const other = byId.get(entry.id);
          return other !== undefined && other.updatedAt >= entry.updatedAt
            ? other
            : entry;
        }),
        ...[...byId.values()].filter((entry) => !known.has(entry.id)),
      ];
      arrived();
    }
  }

  /** Keep listed the shown entries that `arriving` marks read, until the view changes. */
  private pinRead(arriving: readonly Entry[]): void {
    const shown = new Set(this.visible.map((entry) => entry.id));
    const read = arriving.filter((entry) => entry.read && shown.has(entry.id));
    if (read.length > 0) {
      this.pinned = {
        ...this.pinned,
        ...Object.fromEntries(read.map((entry) => [entry.id, true])),
      };
    }
  }

  /** Show `text` as a notice for a few seconds. */
  notify(text: string): void {
    clearTimeout(this.noticeTimer);
    this.notice = text;
    this.noticeTimer = setTimeout(() => {
      this.notice = "";
    }, NOTICE_MS);
  }

  /**
   * Look for the extension and, once found, hand it the feeds, have it check
   * the ones past due, and every one the first time it is found, the ones
   * past due first, and take in what it has found once those are saved or
   * `OPENING_WAIT_MS` has passed, whichever is first. Calls while one runs
   * share it. Nothing shows as refreshing and the sidebar keeps its order;
   * the slower checks' results land unseen.
   */
  connect(): Promise<void> {
    this.connecting ??= this.connectOnce().finally(() => {
      this.connecting = undefined;
    });
    return this.connecting;
  }

  private async connectOnce(): Promise<void> {
    try {
      // the first look waits a moment for an extension Chrome has not loaded yet, holding the loading screen meanwhile
      const found = await (this.checked
        ? this.extension.detect()
        : this.extension.find());
      this.checked = true;
      if (found) {
        await this.trackFeeds();
        logFailure(this.upgradeHttpFeeds());
        const all = !this.checkedAll;
        this.checkedAll = true;
        // an extension too old to know this request answers with an error, and its own timer checks due feeds;
        // one too old to know `all` checks only the due feeds and answers at once
        const dueChecked = this.extension.send({ type: "checkDue", all });
        // offline, nothing would answer in time
        if (navigator.onLine !== false) {
          let timer: ReturnType<typeof setTimeout> | undefined;
          await Promise.race([
            dueChecked,
            new Promise((resolve) => {
              timer = setTimeout(resolve, this.openingWaitMs);
            }),
          ]);
          clearTimeout(timer);
        }
        await this.drainExtension();
        // what the slower checks bring lands unseen, as background arrivals do
        logFailure(dueChecked.then(() => this.drainExtension()));
      }
    } finally {
      this.checked = true;
      this.connected = true;
    }
  }

  /**
   * Subscribe to a feed by address. The address may also be a web page or a
   * profile on a service with feeds; its feed is found and used. Throws with a
   * reason on failure.
   */
  async addFeed(input: string, folder = ""): Promise<void> {
    const address = normalizeUrl(input);
    if (isPlainHttp(address)) {
      throw new Error(copy.httpRefused);
    } else if (!isWebAddress(address)) {
      throw new Error(copy.notWebAddress);
    }
    const found = await this.discover(address);
    const id = await feedId(found.url);
    const existing = this.followed(id, [found.url]);
    const plain = plainAddress(found.url);
    // a feed followed at the plain http form of this address moves here when it is the same feed; a different one stays as it is
    const atHttp = this.feeds.find(
      (feed) =>
        feed.url === plain && sameFeed(this.knownOf(feed), found.parsed),
    );
    if (existing) {
      this.select({ kind: "feed", id: existing.id });
    } else if (atHttp) {
      await this.moveToHttps([
        {
          id: atHttp.id,
          from: atHttp.url,
          match: {
            url: found.url,
            feed: found.parsed,
            outcome: found.outcome,
          },
        },
      ]);
      this.select({ kind: "feed", id: atHttp.id });
    } else {
      const feed: Feed = {
        id,
        url: found.url,
        title: found.parsed.title || new URL(found.url).hostname,
        siteUrl: upgradedAddress(found.parsed.siteUrl),
        icon:
          upgradedAddress(found.parsed.iconUrl) ||
          (await this.findIcon(
            upgradedAddress(found.parsed.siteUrl) || found.url,
          )),
        renamed: false,
        folder,
        lastFetched: Date.now(),
        error: "",
        updatedAt: Date.now(),
      };
      this.feeds = [...this.feeds, feed];
      await this.db?.putFeed($state.snapshot(feed));
      await this.forget([`${FEED_TOMBSTONE}${id}`]);
      this.tabs?.tell({ kind: "lists" });
      this.sync.queue({ feeds: [feed] });
      await this.ingest(feed, found.parsed);
      this.select({ kind: "feed", id });
      // the answer just fetched is the first check; the extension takes over from here
      await this.trackFeeds(new Map([[id, found.outcome]]));
    }
    this.reveal(this.selection);
  }

  /** Show what the person just added: the list takes in every article that has arrived, and the sidebar lists the feed. */
  private reveal(selection: Selection): void {
    this.settleList();
    if (this.heldFeeds !== undefined && selection.kind === "feed") {
      this.heldFeeds = new Set([...this.heldFeeds, selection.id]);
    }
  }

  /**
   * Subscribe to every feed in an OPML file, into `group` when given (empty
   * for no group), else into the file's own folders. A plain http feed is
   * tried over https and added there when it serves the same feed; otherwise
   * it is left out. Returns how many feeds the file lists, how many of them
   * were new, and how many http feeds were left out.
   */
  async importOpml(source: string, group?: string): Promise<ImportResult> {
    const listed = parseOpml(source).flatMap((item) => {
      const url = normalizeUrl(item.url);
      return url === "" ? [] : [{ ...item, url }];
    });
    const following = new Set(this.feeds.map((feed) => feed.url));
    const resolved = await mapConcurrently(
      listed,
      PROBE_CONCURRENCY,
      async (item) => {
        const secure = upgradedAddress(item.url);
        let url = secure;
        if (
          isPlainHttp(item.url) &&
          !following.has(item.url) &&
          !following.has(secure)
        ) {
          const { match } = await this.probe(
            listedFeed(item.url, item.title, item.siteUrl),
          );
          url = match?.url ?? "";
        }
        return { ...item, listedUrl: item.url, url };
      },
    );
    const usable = resolved.filter((item) => isWebAddress(item.url));
    const ids = await Promise.all(usable.map((item) => feedId(item.url)));
    const added: Feed[] = [];
    for (const [index, item] of usable.entries()) {
      const id = ids[index];
      if (
        id &&
        !this.followed(id, [item.url, item.listedUrl]) &&
        !added.some((feed) => feed.id === id)
      ) {
        added.push({
          id,
          url: item.url,
          title: item.title || new URL(item.url).hostname,
          siteUrl: upgradedAddress(item.siteUrl),
          icon: faviconFor(item.url),
          renamed: false,
          folder: (group ?? item.folder).trim(),
          lastFetched: 0,
          error: "",
          updatedAt: Date.now(),
        });
      }
    }
    this.feeds = [...this.feeds, ...added];
    await Promise.all(
      added.map((feed) => this.db?.putFeed($state.snapshot(feed))),
    );
    await this.forget(added.map((feed) => `${FEED_TOMBSTONE}${feed.id}`));
    this.tabs?.tell({ kind: "lists" });
    this.sync.queue({ feeds: added });
    await this.trackFeeds();
    if (added.length > 0) {
      // the loading screen holds the person until the new feeds' first check is in
      this.importing += 1;
      this.checkFeeds(added.map((feed) => feed.id))
        .catch(() => undefined)
        .finally(() => {
          this.importing -= 1;
        });
    }
    return {
      found: listed.length,
      added: added.length,
      skipped: resolved.length - usable.length,
    };
  }

  /** Search for feeds by what they are about; empty when nothing is found. */
  async searchFeeds(query: string): Promise<FeedHit[]> {
    const response = await this.extension.send({
      type: "fetch",
      url: `${SEARCH_ADDRESS}?count=8&query=${encodeURIComponent(query.trim())}`,
      etag: "",
      lastModified: "",
    });
    let results: unknown[] = [];
    if (response?.type === "fetched" && response.status === 200) {
      try {
        const parsed: unknown = JSON.parse(response.text);
        const listed =
          typeof parsed === "object" && parsed !== null && "results" in parsed
            ? parsed.results
            : [];
        results = Array.isArray(listed) ? listed : [];
      } catch {
        results = [];
      }
    }
    const found = results.filter(isHit).map((hit) => ({
      // a feed's id is "feed/" and its address; other ids are not feeds
      url: FEED_PREFIX.test(hit.feedId)
        ? webAddress(hit.feedId.replace(FEED_PREFIX, ""))
        : "",
      title: hit.title ?? hit.feedId,
      description: hit.description ?? "",
      icon: upgradedAddress(hit.iconUrl ?? ""),
      subscribers: hit.subscribers ?? 0,
      siteUrl: typeof hit.website === "string" ? hit.website : "",
    }));
    // a plain http result is shown at its https address only when that serves the same feed
    const checked = await mapConcurrently(
      found,
      PROBE_CONCURRENCY,
      async ({ siteUrl, ...hit }): Promise<FeedHit> => {
        let { url } = hit;
        if (isPlainHttp(url)) {
          const { match } = await this.probe(
            listedFeed(url, hit.title, siteUrl),
          );
          url = match?.url ?? "";
        }
        return { ...hit, url };
      },
    );
    return checked.filter(
      (hit, index, all) =>
        isWebAddress(hit.url) &&
        all.findIndex((other) => other.url === hit.url) === index,
    );
  }

  /**
   * Check feeds now whatever their schedule says. With no ids, every feed.
   * Requests are still conditional, so unchanged feeds cost little. The list
   * keeps the rows it shows, read ones included (see `frozenList`), until the
   * last refresh under way ends, when it takes in everything that arrived,
   * drops read articles and held topics and goes back to its top.
   * What the checks it did not wait for bring after that, even into an empty
   * list, waits for the list to be next settled.
   */
  async refresh(feedIds: string[] = []): Promise<void> {
    if (this.extension.version) {
      logFailure(this.upgradeHttpFeeds());
      this.refreshCount += 1;
      this.refreshing = true;
      // held before the article below closes, so its row stays too
      this.frozenList ??= {
        key: viewKey(this.selection),
        ids: this.visible.map((entry) => entry.id),
      };
      const started = Date.now();
      try {
        if (
          this.unreadOnly &&
          this.selection.kind !== "starred" &&
          this.current?.read
        ) {
          await this.close();
        }
        await this.checkFeeds(feedIds);
      } finally {
        const remaining = MIN_REFRESH_MS - (Date.now() - started);
        if (remaining > 0) {
          await new Promise((resolve) => setTimeout(resolve, remaining));
        }
        this.refreshCount -= 1;
        this.refreshing = this.refreshCount > 0;
        if (!this.refreshing) {
          this.frozenList = undefined;
          this.pinned = {};
          this.heldTopics = {};
          this.settle();
          this.refreshesEnded += 1;
        }
      }
    }
  }

  /** Have the extension check feeds now (every feed with no ids) and take in what it found, showing nothing while it does. */
  private async checkFeeds(feedIds: string[]): Promise<void> {
    if (this.extension.version) {
      const wanted =
        feedIds.length > 0 ? feedIds : this.feeds.map((feed) => feed.id);
      await this.extension.send({ type: "refresh", feedIds: wanted });
      // a drain already running may have asked before this refresh's results were saved
      await this.draining?.catch(() => undefined);
      await this.drainExtension();
    }
  }

  /** Check the feeds in the current view now. */
  async refreshView(): Promise<void> {
    await this.refresh(this.viewFeedIds);
  }

  /** Pick up what the extension has found; notices if the extension has gone. */
  async collect(): Promise<void> {
    if (await this.extension.detect()) {
      await this.drainExtension();
    }
  }

  /** Change the current view's settings and save them. */
  async changeSettings(change: Partial<ViewSettings>): Promise<void> {
    await this.changeSettingsOf(viewKey(this.selection), change);
  }

  /** Change one view's settings and save them. */
  private async changeSettingsOf(
    key: string,
    change: Partial<ViewSettings>,
  ): Promise<void> {
    const next: SavedSettings = {
      ...(this.settings[key] ?? DEFAULT_SETTINGS),
      ...change,
      updatedAt: Date.now(),
    };
    this.settings[key] = next;
    await this.db?.putSettings(key, $state.snapshot(next));
    await this.forget([`${SETTINGS_TOMBSTONE}${key}`]);
    this.tabs?.tell({ kind: "lists" });
    this.sync.queue({ settings: new Map([[key, next]]) });
  }

  /** Feeds in the current view whose articles carry a topic. */
  feedsWithTopic(topic: string): string[] {
    return [...(this.topicFeeds.get(topic.toLowerCase()) ?? [])];
  }

  /** Feeds in the current view whose articles fall in a section. */
  feedsWithSection(place: string): string[] {
    return [...(this.sectionFeeds.get(place) ?? [])];
  }

  /** Whether a topic is on, off or off in only some of the given feeds. */
  topicState(ids: readonly string[], topic: string): FilterState {
    return filterState(ids.map((id) => this.topicOff(id, topic)));
  }

  /** Whether a section is on, off or off in only some of the given feeds. */
  sectionState(ids: readonly string[], place: string): FilterState {
    return filterState(ids.map((id) => this.sectionOff(id, place)));
  }

  /** Whether a word is in every one of the current view's feeds' list, or only some. */
  wordMixed(list: WordList, word: string): boolean {
    const lower = word.toLowerCase();
    return !this.filterFeedIds.every((id) =>
      this.wordsOfFeed(id, list).some((known) => known.toLowerCase() === lower),
    );
  }

  /** Add a word to each of the current view's feeds that lacks it. */
  async addWord(list: WordList, word: string): Promise<void> {
    const lower = word.toLowerCase();
    for (const id of this.filterFeedIds) {
      const words = this.wordsOfFeed(id, list);
      if (!words.some((known) => known.toLowerCase() === lower)) {
        // biome-ignore lint/performance/noAwaitInLoops: feeds are few
        await this.changeSettingsOf(`feed:${id}`, { [list]: [...words, word] });
      }
    }
  }

  /** Remove a word from each of the current view's feeds that has it. */
  async removeWord(list: WordList, word: string): Promise<void> {
    const lower = word.toLowerCase();
    for (const id of this.filterFeedIds) {
      const words = this.wordsOfFeed(id, list);
      const kept = words.filter((known) => known.toLowerCase() !== lower);
      if (kept.length !== words.length) {
        // biome-ignore lint/performance/noAwaitInLoops: feeds are few
        await this.changeSettingsOf(`feed:${id}`, { [list]: kept });
      }
    }
  }

  private wordsOfFeed(id: string, list: WordList): string[] {
    return (this.settings[`feed:${id}`] ?? DEFAULT_SETTINGS)[list];
  }

  private wordsOf(list: WordList): string[] {
    const words = new Map<string, string>();
    for (const id of this.filterFeedIds) {
      for (const word of this.wordsOfFeed(id, list)) {
        if (!words.has(word.toLowerCase())) {
          words.set(word.toLowerCase(), word);
        }
      }
    }
    return [...words.values()];
  }

  /** Whether a feed has a topic turned off. */
  private topicOff(id: string, topic: string): boolean {
    const key = topic.toLowerCase();
    return this.offTopicsOf(id).some((known) => known.toLowerCase() === key);
  }

  /** Whether a feed has a section, or one above it, turned off. */
  private sectionOff(id: string, place: string): boolean {
    return sectionOff(this.offTopicsOf(id), place);
  }

  private offTopicsOf(id: string): string[] {
    return (this.settings[`feed:${id}`] ?? DEFAULT_SETTINGS).offTopics;
  }

  /** An article's sections and topics as the filter rows show them; empty in Starred. */
  articleFilters(entry: Entry): ArticleFilters {
    return this.filtersApply
      ? {
          feedId: entry.feedId,
          sections: this.articleSections.get(entry.id) ?? [],
          topics: articleTopicGroups(entry.categories, this.groupOrder),
        }
      : { feedId: entry.feedId, sections: [], topics: [] };
  }

  /** Whether any of an article's sections or topics is turned off in its feed. */
  filtersOff(filters: ArticleFilters): boolean {
    const { feedId: id } = filters;
    return (
      filters.sections.some(({ place }) => this.sectionOff(id, place)) ||
      filters.topics.some((row) =>
        row.some((topic) => this.topicOff(id, topic)),
      )
    );
  }

  /**
   * Turn a topic off in the given feeds, or back on when it is off in all of
   * them, in every view they appear in. From an article the list keeps its
   * rows until the next refresh or view change; from the settings panel
   * everything takes effect at once.
   */
  async toggleTopic(
    ids: readonly string[],
    topic: string,
    fromArticle: boolean,
  ): Promise<void> {
    const turnOff = this.topicState(ids, topic) !== "off";
    const lower = topic.toLowerCase();
    for (const id of ids) {
      if (this.topicOff(id, topic) !== turnOff) {
        const offTopics = this.offTopicsOf(id);
        // biome-ignore lint/performance/noAwaitInLoops: feeds are few
        await this.changeOffTopics(
          id,
          turnOff
            ? [...offTopics, topic]
            : offTopics.filter((known) => known.toLowerCase() !== lower),
          fromArticle,
        );
      }
    }
  }

  /**
   * Turn a section off in the given feeds, with every section under it, or
   * back on with every section above it when it is off in all of them; from
   * an article the list holds as it does for a topic.
   */
  async toggleSection(
    ids: readonly string[],
    place: string,
    fromArticle: boolean,
  ): Promise<void> {
    const turnOff = this.sectionState(ids, place) !== "off";
    for (const id of ids) {
      if (this.sectionOff(id, place) !== turnOff) {
        // biome-ignore lint/performance/noAwaitInLoops: feeds are few
        await this.changeOffTopics(
          id,
          toggledSection(this.offTopicsOf(id), place),
          fromArticle,
        );
      }
    }
  }

  private async changeOffTopics(
    id: string,
    offTopics: string[],
    fromArticle: boolean,
  ): Promise<void> {
    const key = `feed:${id}`;
    if (fromArticle) {
      this.heldTopics[key] ??= [...this.offTopicsOf(id)];
    } else {
      this.heldTopics = {};
    }
    await this.changeSettingsOf(key, { offTopics });
  }

  /** How many articles in the current view have one of its words in the title or summary. */
  wordCount(word: string): number {
    return this.wordCounts.get(word) ?? 0;
  }

  /** List the articles the filters hide too, or hide them again. */
  setShowFiltered(next: boolean): void {
    this.showFiltered = next;
    this.frozenList = undefined;
    if (this.heldEntries !== undefined) {
      this.settleList();
    }
  }

  /** Whether the filters hide an entry the list shows anyway because filtered articles are showing. */
  shownFiltered(entry: Entry): boolean {
    return this.showFiltered && !this.kept.has(entry.id);
  }

  /** Turn the unread-only switch on or off, and remember it. */
  setUnreadOnly(next: boolean): void {
    this.unreadOnly = next;
    this.pinned = {};
    this.heldTopics = {};
    this.frozenList = undefined;
    if (this.heldEntries !== undefined) {
      this.settleList();
      this.heldFeeds = new Set(this.feeds.map((feed) => feed.id));
    }
    if (next && this.current?.read) {
      this.close().catch(() => undefined);
    }
    try {
      localStorage.setItem(UNREAD_KEY, next ? "1" : "0");
    } catch {
      // storage can be blocked; the choice just does not persist
    }
  }

  /** Choose the reading font, and remember it. */
  setReadingFont(next: ReadingFont): void {
    this.readingFont = next;
    storeReadingFont(next);
  }

  /** Show a feed, a group or one of the main lists, and remember the choice. */
  select(selection: Selection): void {
    const before = viewKey(this.selection);
    this.selection = this.valid(selection) ? selection : { kind: "all" };
    if (viewKey(this.selection) !== before) {
      if (this.currentId !== "") {
        this.close().catch(() => undefined);
      }
      this.pinned = {};
      this.heldTopics = {};
      this.showFiltered = false;
      this.frozenList = undefined;
      if (this.heldEntries !== undefined) {
        this.settleList();
      }
    }
    try {
      localStorage.setItem(VIEW_KEY, JSON.stringify(this.selection));
    } catch {
      // storage can be blocked; the choice just does not persist
    }
  }

  /** Show the view before or after the current one in the sidebar's order. */
  moveView(delta: number): void {
    const keys = this.viewOrder.map(viewKey);
    const index = keys.indexOf(viewKey(this.selection));
    const next =
      this.viewOrder[Math.max(0, Math.min(keys.length - 1, index + delta))];
    if (next) {
      this.select(next);
    }
  }

  /** Give a feed its own name; a blank name is ignored. */
  async renameFeed(id: string, name: string): Promise<void> {
    const feed = this.feeds.find((candidate) => candidate.id === id);
    const title = name.trim();
    if (feed && title !== "") {
      feed.title = title;
      feed.renamed = true;
      await this.saveFeeds([feed], ["title", "renamed"]);
    }
  }

  /** Rename a group; if the name is taken, the two groups become one. */
  async renameFolder(from: string, name: string): Promise<void> {
    const to = name.trim();
    if (to !== "" && to !== from) {
      // the renamed group keeps its place in the sidebar until the next refresh
      const rank = this.frozenRank;
      const place = rank?.get(`folder:${from}`);
      if (rank && place !== undefined && !rank.has(`folder:${to}`)) {
        this.frozenRank = new Map(rank).set(`folder:${to}`, place);
      }
      const moved = this.feeds.filter((feed) => feed.folder === from);
      for (const feed of moved) {
        feed.folder = to;
      }
      await this.saveFeeds(moved, ["folder"]);
      const old = this.settings[`folder:${from}`];
      if (old && !this.settings[`folder:${to}`]) {
        const copied: SavedSettings = { ...old, updatedAt: Date.now() };
        this.settings[`folder:${to}`] = copied;
        await this.db?.putSettings(`folder:${to}`, $state.snapshot(copied));
        await this.forget([`${SETTINGS_TOMBSTONE}folder:${to}`]);
        this.tabs?.tell({ kind: "lists" });
        this.sync.queue({ settings: new Map([[`folder:${to}`, copied]]) });
      }
      await this.removeSettings(`folder:${from}`);
      this.select({ kind: "folder", name: to });
    }
  }

  /** Delete a group: its feeds stay, but belong to no group. */
  async deleteFolder(name: string): Promise<void> {
    const moved = this.feeds.filter((feed) => feed.folder === name);
    for (const feed of moved) {
      feed.folder = "";
    }
    await this.saveFeeds(moved, ["folder"]);
    await this.removeSettings(`folder:${name}`);
    this.select({ kind: "all" });
  }

  /** A feed's picture would not load: look for the site's own once, and use it. */
  async refreshIcon(id: string): Promise<void> {
    const feed = this.feeds.find((candidate) => candidate.id === id);
    if (feed && !this.iconsTried.has(id)) {
      this.iconsTried.add(id);
      const icon = await this.findIcon(feed.siteUrl || feed.url);
      if (icon !== "" && icon !== feed.icon) {
        feed.icon = icon;
        await this.db?.patchFeeds([{ id, fields: { icon } }]);
      }
    }
  }

  /** Move a feed into a group; an empty name takes it out of any group. */
  async setFolder(id: string, folder: string): Promise<void> {
    const feed = this.feeds.find((candidate) => candidate.id === id);
    if (feed) {
      feed.folder = folder.trim();
      await this.saveFeeds([feed], ["folder"]);
      this.select(this.selection);
    }
  }

  /**
   * Open an entry. The one that was open is marked read now, since it has been
   * left; the new one is marked only when it is left in turn, so an article
   * that fails to show is never counted as read. The one just left stays
   * ready, so going back shows it at once.
   */
  async open(id: string): Promise<void> {
    const previous = this.currentId === id ? undefined : this.current;
    if (this.currentId !== "" && this.body !== "") {
      this.aheadBodies[this.currentId] = this.body;
    }
    this.currentId = id;
    this.body = this.aheadBodies[id] ?? "";
    if (previous) {
      await this.leave(previous);
    }
    const entry = this.entries.find((candidate) => candidate.id === id);
    if (entry) {
      const html = await this.bodyOf(entry);
      if (html !== "" && bodyMayBeGone(entry.addedAt, Date.now())) {
        this.sync.restoreBody(entry.bodyHash, html);
      }
      if (this.currentId === id) {
        this.body = this.rendered(entry, html);
        logFailure(this.prepareNeighbors(id));
      }
    }
  }

  /** An entry's body as the article shows it: sanitized, or its summary when it has no body. */
  private rendered(entry: Entry, html: string): string {
    const feedUrl =
      this.feeds.find((feed) => feed.id === entry.feedId)?.url ?? "";
    return html === ""
      ? plainBody(entry.summary || entry.excerpt)
      : sanitize(html, entry.url || feedUrl);
  }

  /**
   * Drop what is ready but more than `KEEP_DISTANCE` from the open entry, and
   * ready the bodies and first pictures of the entries on either side of it.
   * A body this device lacks is downloaded and kept, signed in and not saving
   * data.
   */
  private async prepareNeighbors(id: string): Promise<void> {
    const rows = this.visible;
    const reach = withinReach(rows, id);
    if (reach) {
      this.aheadBodies = Object.fromEntries(
        Object.entries(this.aheadBodies).filter(([key]) => reach.has(key)),
      );
      for (const key of this.nearPictures.keys()) {
        if (!reach.has(key)) {
          this.nearPictures.delete(key);
        }
      }
    }
    this.fetchPictures();
    await Promise.all(
      neighborsOf(rows, id).map((neighbor) =>
        this.prepareNeighbor(id, neighbor),
      ),
    );
  }

  /** Ready one neighbor of the open entry `openId`. */
  private async prepareNeighbor(openId: string, entry: Entry): Promise<void> {
    if (!(entry.id in this.aheadBodies && this.nearPictures.has(entry.id))) {
      const download = this.sync.signedIn && !savingData();
      const html = await (download
        ? this.bodyOf(entry)
        : this.storedBody(entry.id));
      if (this.currentId === openId) {
        const shown = this.rendered(entry, html);
        // a summary shows ahead only when no body will replace it, so the page does not change under the reader
        if (html !== "" || entry.bodyHash === "" || download) {
          this.aheadBodies[entry.id] = shown;
        }
        this.nearPictures.set(entry.id, aheadPictures(entry.imageUrl, shown));
        this.fetchPictures();
      }
    }
  }

  private fetchPictures(): void {
    this.pictureFetcher.want([...this.nearPictures.values()].flat());
  }

  /** Forget everything ready near the open entry. */
  private clearNear(): void {
    this.aheadBodies = {};
    this.nearPictures.clear();
    this.pictureFetcher.clear();
  }

  /** An entry's body from this device, else downloaded and kept; empty when there is none. */
  private bodyOf(entry: Entry): Promise<string> {
    let loading = this.loadingBodies.get(entry.id);
    if (loading === undefined) {
      loading = this.loadBody(entry).finally(() => {
        this.loadingBodies.delete(entry.id);
      });
      this.loadingBodies.set(entry.id, loading);
    }
    return loading;
  }

  private async loadBody(entry: Entry): Promise<string> {
    let html = await this.storedBody(entry.id);
    if (html === "" && entry.bodyHash !== "") {
      html = await this.sync.fetchBody(entry.bodyHash);
      // the device may have been cleared while it came
      if (html !== "" && this.entries.some(({ id }) => id === entry.id)) {
        await this.keepBody(entry.id, html);
      }
    }
    return html;
  }

  /** Close the open entry, marking it read. */
  async close(): Promise<void> {
    const previous = this.current;
    this.currentId = "";
    this.body = "";
    this.clearNear();
    if (previous) {
      await this.leave(previous);
    }
  }

  /**
   * Move the open entry by a number of rows in the current view. Stepping off
   * either end closes it. Returns whether an entry is open afterwards.
   */
  async step(delta: number): Promise<boolean> {
    const rows = this.visible;
    const index = rows.findIndex((entry) => entry.id === this.currentId);
    const target = index + delta;
    let next: Entry | undefined;
    if (index === -1) {
      [next] = rows;
    } else if (target >= 0 && target < rows.length) {
      next = rows[target];
    }
    if (next) {
      await this.open(next.id);
    } else if (index !== -1) {
      await this.close();
    }
    return next !== undefined;
  }

  /** Flip the starred mark on the open entry. */
  async toggleStar(): Promise<void> {
    const entry = this.current;
    if (entry) {
      await this.saveMarks([entry], ({ starred }) => ({ starred: !starred }));
    }
  }

  /**
   * Whether an entry shows as read: it is, or it is open and will be marked
   * read when it is left.
   */
  shownRead(entry: Entry): boolean {
    return (
      entry.read ||
      (entry.id === this.currentId && !this.keptUnread.has(entry.id))
    );
  }

  /** Flip the read mark the open entry shows; see `toggleOpenRead`. */
  async toggleRead(): Promise<void> {
    const entry = this.current;
    if (entry) {
      await this.toggleOpenRead(entry);
    }
  }

  /** Flip the starred mark on one entry. */
  async toggleStarFor(id: string): Promise<void> {
    const entry = this.entries.find((candidate) => candidate.id === id);
    if (entry) {
      await this.saveMarks([entry], ({ starred }) => ({ starred: !starred }));
    }
  }

  /** Flip the read mark on one entry. */
  async toggleReadFor(id: string): Promise<void> {
    const entry = this.entries.find((candidate) => candidate.id === id);
    if (entry) {
      if (id === this.currentId) {
        await this.toggleOpenRead(entry);
      } else {
        await this.setRead([entry], !entry.read);
      }
    }
  }

  /** Whether mark all as read has anything to mark in the current view. */
  canMarkAllRead = $derived.by(() =>
    this.baseEntries.some(this.markedByMarkAllRead()),
  );

  /** Mark everything in the current view as read: what it lists and what its unread counts include. */
  async markAllRead(): Promise<void> {
    const marked = this.baseEntries.filter(this.markedByMarkAllRead());
    if (marked.length > 0) {
      await this.setRead(marked, true);
    }
  }

  /** A test of whether mark all as read marks an entry: unread, and listed or in the view's unread count. */
  private markedByMarkAllRead(): (entry: Entry) => boolean {
    const shown = new Set(this.visible.map((entry) => entry.id));
    const counted = this.countedTest();
    return (entry): boolean =>
      !entry.read && (shown.has(entry.id) || counted(entry));
  }

  /** A test of whether the current view's unread count includes an entry, read or not. */
  private countedTest(): Keeper {
    const { selection } = this;
    const keepers = this.savedKeepers;
    return selection.kind === "starred"
      ? (): boolean => true
      : (entry): boolean => keptBy(keepers.get(`feed:${entry.feedId}`), entry);
  }

  /** Remove a feed and everything stored for it. */
  async removeFeed(id: string): Promise<void> {
    const now = Date.now();
    const hadSettings = this.settings[`feed:${id}`] !== undefined;
    await this.dropFeed(id, now);
    const removedSettings = new Map<string, number>();
    if (hadSettings) {
      await this.remember(new Map([[`${SETTINGS_TOMBSTONE}feed:${id}`, now]]));
      removedSettings.set(`feed:${id}`, now);
    }
    this.sync.queue({ removedFeeds: new Map([[id, now]]), removedSettings });
  }

  /** Remove a feed, its entries and its settings here, leaving a tombstone. */
  private async dropFeed(id: string, when: number): Promise<void> {
    await this.db?.deleteFeed(id);
    delete this.settings[`feed:${id}`];
    this.feeds = this.feeds.filter((feed) => feed.id !== id);
    this.entries = this.entries.filter((entry) => entry.feedId !== id);
    await this.remember(new Map([[`${FEED_TOMBSTONE}${id}`, when]]));
    this.tabs?.tell({ kind: "lists" });
    this.select(this.selection);
    await this.trackFeeds();
  }

  /**
   * Store changes from the account; nothing here is sent back. New articles
   * and feeds wait for the lists to be settled, and an article read
   * elsewhere stays listed until the view changes, as one read here does.
   */
  private async applyRemote(change: RemoteChange): Promise<void> {
    const arrived = this.holdLists();
    for (const [id, when] of change.removedFeeds) {
      // biome-ignore lint/performance/noAwaitInLoops: removals are rare and each touches several stores
      await this.dropFeed(id, when);
    }
    const forgotten: string[] = [];
    if (change.feeds.length > 0) {
      const byId = new Map(change.feeds.map((feed) => [feed.id, feed]));
      const kept = this.feeds.map((feed) => byId.get(feed.id) ?? feed);
      const known = new Set(this.feeds.map((feed) => feed.id));
      const added = change.feeds.filter((feed) => !known.has(feed.id));
      this.feeds = [...kept, ...added];
      await Promise.all(change.feeds.map((feed) => this.db?.putFeed(feed)));
      forgotten.push(
        ...change.feeds.map((feed) => `${FEED_TOMBSTONE}${feed.id}`),
      );
    }
    if (change.entries.length > 0) {
      this.pinRead(change.entries);
      const byId = new Map(change.entries.map((entry) => [entry.id, entry]));
      const known = new Set(this.entries.map((entry) => entry.id));
      this.entries = [
        ...this.entries.map((entry) => byId.get(entry.id) ?? entry),
        ...change.entries.filter((entry) => !known.has(entry.id)),
      ];
      await this.db?.updateEntries(change.entries);
    }
    for (const [key, saved] of change.settings) {
      this.settings[key] = { ...DEFAULT_SETTINGS, ...saved };
      // biome-ignore lint/performance/noAwaitInLoops: settings are few
      await this.db?.putSettings(key, saved);
      forgotten.push(`${SETTINGS_TOMBSTONE}${key}`);
    }
    for (const [key, when] of change.removedSettings) {
      delete this.settings[key];
      // biome-ignore lint/performance/noAwaitInLoops: settings are few
      await this.db?.deleteSettings(key);
      await this.remember(new Map([[`${SETTINGS_TOMBSTONE}${key}`, when]]));
    }
    await this.forget(forgotten);
    await this.clearViewFilters();
    arrived();
    if (change.feeds.length + change.settings.size > 0) {
      this.tabs?.tell({ kind: "lists" });
    }
    if (change.feeds.length > 0) {
      await this.markHttpFeeds();
      this.select(this.selection);
      await this.trackFeeds();
    }
  }

  /** Remove every feed, entry, body, setting and tombstone on this device. */
  private async clearLocal(): Promise<void> {
    await this.db?.clear();
    this.memoryBodies.clear();
    this.keptUnread.clear();
    this.currentId = "";
    this.body = "";
    this.clearNear();
    this.feeds = [];
    this.entries = [];
    this.settings = {};
    this.tombstones = new Map();
    this.pinned = {};
    this.heldTopics = {};
    this.heldEntries = undefined;
    this.heldFeeds = undefined;
    this.frozenList = undefined;
    this.select({ kind: "all" });
    this.freezeOrder();
    this.untold = true;
    await this.trackFeeds();
  }

  /** Forget everything removed here, in the other tabs too. */
  private async forgetRemovals(): Promise<void> {
    await this.forget([...this.tombstones.keys()]);
    this.tabs?.tell({ kind: "lists" });
  }

  /** Mark feeds as changed now, in the other tabs too, without sending them. */
  private async renewFeeds(ids: readonly string[]): Promise<void> {
    const now = Date.now();
    const renewed = this.feeds.filter((feed) => ids.includes(feed.id));
    for (const feed of renewed) {
      feed.updatedAt = now;
    }
    await this.patchStored(renewed, ["updatedAt"]);
    this.tabs?.tell({ kind: "lists" });
  }

  /** Save the fields the person changed of these feeds, and send them. */
  private async saveFeeds(
    feeds: Feed[],
    fields: readonly (keyof Feed)[],
  ): Promise<void> {
    const now = Date.now();
    for (const feed of feeds) {
      feed.updatedAt = now;
    }
    await this.patchStored(feeds, [...fields, "updatedAt"]);
    this.tabs?.tell({ kind: "lists" });
    this.sync.queue({ feeds });
  }

  /** Save only these fields of feeds, so one another tab changed stays. */
  private async patchStored(
    feeds: readonly Feed[],
    fields: readonly (keyof Feed)[],
  ): Promise<void> {
    await this.db?.patchFeeds(
      feeds.map((feed) => ({
        id: feed.id,
        fields: Object.fromEntries(fields.map((field) => [field, feed[field]])),
      })),
    );
  }

  /**
   * Change the read or starred marks of entries: each is replaced by an
   * updated copy, so every list showing it redraws, then saved and sent. Only
   * the marks changed here are saved over the stored entry, so one set in
   * another tab stays.
   */
  private async saveMarks(
    entries: readonly Entry[],
    change: (entry: Entry) => Partial<Pick<Entry, "read" | "starred">>,
  ): Promise<void> {
    const now = Date.now();
    const marks = new Map(
      entries.map((entry) => [entry.id, { ...change(entry), updatedAt: now }]),
    );
    this.entries = this.entries.map((entry) => {
      const mark = marks.get(entry.id);
      return mark === undefined ? entry : { ...entry, ...mark };
    });
    // the marks are already shown, so the account gets them even if this device could not keep them
    let saved: Entry[] = entries.map((entry) => ({
      ...entry,
      ...marks.get(entry.id),
    }));
    try {
      if (this.db) {
        saved = await this.db.markEntries(marks);
        await this.takeEntries(saved);
        this.tabs?.tell({ kind: "entries", ids: saved.map(({ id }) => id) });
      }
    } finally {
      this.sync.queue({ entries: saved });
    }
  }

  /** Remove a view's settings, leaving a tombstone so the removal syncs. */
  private async removeSettings(key: string): Promise<void> {
    if (this.settings[key] !== undefined) {
      const now = Date.now();
      delete this.settings[key];
      await this.db?.deleteSettings(key);
      await this.remember(new Map([[`${SETTINGS_TOMBSTONE}${key}`, now]]));
      this.tabs?.tell({ kind: "lists" });
      this.sync.queue({ removedSettings: new Map([[key, now]]) });
    }
  }

  private async remember(tombstones: Map<string, number>): Promise<void> {
    for (const [key, when] of tombstones) {
      this.tombstones.set(key, when);
    }
    await this.db?.putTombstones(tombstones);
  }

  private async forget(keys: string[]): Promise<void> {
    const present = keys.filter((key) => this.tombstones.has(key));
    for (const key of present) {
      this.tombstones.delete(key);
    }
    if (present.length > 0) {
      await this.db?.putTombstones(
        new Map(present.map((key) => [key, undefined])),
      );
    }
  }

  /** Delete the words and filters older versions stored for a group or All items, which only feeds have now. */
  private async clearViewFilters(): Promise<void> {
    for (const [key, saved] of Object.entries(this.settings)) {
      if (
        !key.startsWith("feed:") &&
        saved.hideWords.length +
          saved.onlyWords.length +
          saved.offTopics.length >
          0
      ) {
        // biome-ignore lint/performance/noAwaitInLoops: settings are few
        await this.changeSettingsOf(key, {
          hideWords: [],
          onlyWords: [],
          offTopics: [],
        });
      }
    }
  }

  private holding(key: string, settings: ViewSettings): ViewSettings {
    const held = this.heldTopics[key];
    return held === undefined ? settings : { ...settings, offTopics: held };
  }

  /** A test of whether each feed's words and topics, as the list uses them, keep an entry; Starred keeps every one. */
  private keepsTest(): Keeper {
    const owns = this.heldKeepers;
    return this.selection.kind === "starred"
      ? (): boolean => true
      : (entry): boolean => keptBy(owns.get(`feed:${entry.feedId}`), entry);
  }

  private valid(selection: Selection): boolean {
    let ok = true;
    if (selection.kind === "feed") {
      ok = this.feeds.some((feed) => feed.id === selection.id);
    } else if (selection.kind === "folder") {
      ok = this.folders.includes(selection.name);
    }
    return ok;
  }

  private restoreUnreadOnly(): void {
    try {
      this.unreadOnly = localStorage.getItem(UNREAD_KEY) !== "0";
    } catch {
      this.unreadOnly = true;
    }
  }

  private restoreView(): void {
    let saved: Selection = { kind: "all" };
    try {
      const raw = localStorage.getItem(VIEW_KEY);
      if (raw) {
        saved = toSelection(JSON.parse(raw));
      }
    } catch {
      saved = { kind: "all" };
    }
    this.select(saved);
  }

  private async discover(
    start: string,
  ): Promise<{ url: string; parsed: ParsedFeed; outcome: FetchOutcome }> {
    const queue = [start];
    const tried = new Set<string>();
    // what went wrong with the address as given; the usual feed paths tried after it mostly answer 404, which says less
    let failure = copy.noAnswer;
    while (queue.length > 0 && tried.size < MAX_DISCOVERY_TRIES) {
      const url = queue.shift() ?? start;
      if (!tried.has(url)) {
        tried.add(url);
        // biome-ignore lint/performance/noAwaitInLoops: addresses are tried one at a time, best first
        const attempt = await this.tryAddress(url);
        if (attempt.parsed) {
          return { url, parsed: attempt.parsed, outcome: attempt.outcome };
        }
        if (tried.size === 1) {
          failure = attempt.failure || failure;
          queue.push(
            ...feedCandidates(attempt.base, attempt.html)
              .map((candidate) => upgradedAddress(candidate))
              .filter((candidate) => candidate !== ""),
          );
        }
      }
    }
    throw new Error(failure);
  }

  /** Fetch an address; `base` is where the answer came from after redirects, which relative links in it point from. */
  private async tryAddress(url: string): Promise<{
    parsed: ParsedFeed | undefined;
    failure: string;
    html: string;
    base: string;
    outcome: FetchOutcome;
  }> {
    const response = await this.extension.send({
      type: "fetch",
      url,
      etag: "",
      lastModified: "",
    });
    if (response?.type === "error") {
      throw new Error(response.message);
    } else if (response?.type !== "fetched") {
      throw new Error(copy.extensionMissing);
    }
    // extensions before redirects were reported send no address
    const base = upgradedAddress(response.url) || url;
    let parsed: ParsedFeed | undefined;
    let failure = "";
    if (response.status === 200) {
      try {
        parsed = parseFeed(response.text, base);
      } catch {
        failure = copy.notFeed;
      }
    } else if (response.insecure === true) {
      failure = copy.notHttps;
    } else if (response.status !== 0) {
      failure = statusProblem(response.status);
    }
    const { type: _type, ...outcome } = response;
    return {
      parsed,
      failure,
      html: response.status === 200 ? response.text : "",
      base,
      outcome,
    };
  }

  /** A followed feed with this id or one of these addresses. */
  private followed(id: string, urls: string[]): Feed | undefined {
    return this.feeds.find((feed) => feed.id === id || urls.includes(feed.url));
  }

  /**
   * Try a plain http feed at its https address through the extension; also
   * whether the answer settles the question, so a failure that is not is tried
   * again later.
   */
  private async probe(known: KnownFeed): Promise<{
    match: HttpsMatch<FetchOutcome> | undefined;
    settled: boolean;
  }> {
    let answer: FetchOutcome | undefined;
    const match = await probeHttps(known, async (url) => {
      const response = await this.extension.send({
        type: "fetch",
        url,
        etag: "",
        lastModified: "",
      });
      if (response?.type === "fetched") {
        const { type: _type, ...outcome } = response;
        answer = outcome;
      }
      return answer;
    });
    return {
      match,
      // an address that may not be tried never will be, so there is nothing to wait for
      settled:
        match !== undefined ||
        !probeAllowed(known.url) ||
        settledAnswer(answer),
    };
  }

  /** What is known of a followed feed to tell it from another; a name the person gave is not the feed's own. */
  private knownOf(feed: Feed): KnownFeed {
    const held = this.entries.filter((entry) => entry.feedId === feed.id);
    return {
      url: feed.url,
      title: feed.renamed ? "" : feed.title,
      siteUrl: feed.siteUrl,
      guids: held.map((entry) => entry.guid),
      links: held.map((entry) => entry.url),
    };
  }

  /**
   * Give every plain http feed the http problem, and clear it from any feed
   * no longer on http. The problem stays on this device, like the others.
   */
  private async markHttpFeeds(): Promise<void> {
    const changed: Feed[] = [];
    for (const feed of this.feeds) {
      let { error } = feed;
      if (isPlainHttp(feed.url)) {
        error = copy.httpFeed;
      } else if (feed.error === copy.httpFeed) {
        error = "";
      }
      if (error !== feed.error) {
        feed.error = error;
        changed.push(feed);
      }
    }
    await this.patchStored(changed, ["error"]);
  }

  /**
   * Try each plain http feed, once while the app is open, at its https
   * address; one whose try got no definite answer (offline, a timeout, a
   * failing server) is tried again on the next refresh, up to
   * `UNSETTLED_TRIES` tries. One that serves the same feed moves there (see
   * `moveToHttps`). One that does not, or whose https address is already
   * followed, keeps the http problem.
   */
  private async upgradeHttpFeeds(): Promise<void> {
    const waiting = this.feeds.filter(
      (feed) => isPlainHttp(feed.url) && !this.httpTried.has(feed.id),
    );
    for (const feed of waiting) {
      this.httpTried.add(feed.id);
    }
    const probes = await mapConcurrently(
      waiting,
      PROBE_CONCURRENCY,
      async (feed) => {
        const { match, settled } = await this.probe(this.knownOf(feed));
        const misses = (this.httpMisses.get(feed.id) ?? 0) + (settled ? 0 : 1);
        this.httpMisses.set(feed.id, misses);
        if (!settled && misses < UNSETTLED_TRIES) {
          this.httpTried.delete(feed.id);
        }
        return { id: feed.id, from: feed.url, match };
      },
    );
    await this.moveToHttps(probes);
  }

  /**
   * Move plain http feeds to the https addresses found to serve them: same
   * id, articles, marks and group, with the new address saved and sent like a
   * person's change, so other devices move too, and the answer taken as the
   * first check. A feed whose address changed meanwhile, or whose https
   * address is already followed, stays.
   */
  private async moveToHttps(
    candidates: {
      id: string;
      from: string;
      match: HttpsMatch<FetchOutcome> | undefined;
    }[],
  ): Promise<void> {
    const found = await Promise.all(
      candidates.map(async (candidate) => ({
        ...candidate,
        secureId: candidate.match ? await feedId(candidate.match.url) : "",
      })),
    );
    const moved: { feed: Feed; match: HttpsMatch<FetchOutcome> }[] = [];
    const now = Date.now();
    for (const { id, from, match, secureId } of found) {
      const feed = this.feeds.find((candidate) => candidate.id === id);
      const taken =
        match !== undefined &&
        this.feeds.some(
          (other) =>
            other.id !== id &&
            (other.id === secureId || other.url === match.url),
        );
      if (feed && match && feed.url === from && !taken) {
        feed.url = match.url;
        feed.error = "";
        feed.lastFetched = now;
        moved.push({ feed, match });
      }
    }
    if (moved.length > 0) {
      await this.saveFeeds(
        moved.map(({ feed }) => feed),
        ["url", "error", "lastFetched"],
      );
      for (const { feed, match } of moved) {
        // biome-ignore lint/performance/noAwaitInLoops: one feed at a time so no entry is added twice
        await this.ingest(feed, match.feed);
      }
      await this.trackFeeds(
        new Map(moved.map(({ feed, match }) => [feed.id, match.outcome])),
      );
    }
  }

  private async leave(entry: Entry): Promise<void> {
    if (!(entry.read || this.keptUnread.has(entry.id))) {
      await this.setRead([entry], true);
    }
    this.keptUnread.delete(entry.id);
  }

  /**
   * Flip the read mark the open entry shows. An unread one waiting to be
   * marked read on leaving stops waiting and saves nothing; one that has
   * stopped is marked read now; a read one is marked unread and stays so on
   * leaving.
   */
  private async toggleOpenRead(entry: Entry): Promise<void> {
    if (entry.read) {
      this.keptUnread.add(entry.id);
      await this.setRead([entry], false);
    } else if (this.keptUnread.has(entry.id)) {
      this.keptUnread.delete(entry.id);
      await this.setRead([entry], true);
    } else {
      this.keptUnread.add(entry.id);
    }
  }

  /** The picture a site's page links to; empty when the page could not be read or links none. */
  private async findIcon(address: string): Promise<string> {
    const response = await this.extension.send({
      type: "fetch",
      url: siteAddress(address),
      etag: "",
      lastModified: "",
    });
    let icon = "";
    if (response?.type === "fetched" && response.status === 200) {
      const [best = ""] = discoverIconLinks(response.text, address);
      icon = upgradedAddress(best);
    }
    return icon;
  }

  private async setRead(entries: Entry[], read: boolean): Promise<void> {
    if (read) {
      this.pinned = {
        ...this.pinned,
        ...Object.fromEntries(entries.map((entry) => [entry.id, true])),
      };
    }
    await this.saveMarks(entries, () => ({ read }));
  }

  /** Store a feed's new entries; how many were new. */
  private async ingest(feed: Feed, parsed: ParsedFeed): Promise<number> {
    const found = await prepareEntries(
      feed,
      parsed,
      new Set(this.entries.map((entry) => entry.id)),
    );
    return await this.commitEntries(found);
  }

  /**
   * Add prepared entries in one step, so the lists are worked out once, and
   * save them; how many were added.
   */
  private async commitEntries(found: PreparedEntries): Promise<number> {
    // sync or an unsubscribe may have changed things while preparing
    const present = new Set(this.entries.map((entry) => entry.id));
    const subscribed = new Set(this.feeds.map((feed) => feed.id));
    const added = found.entries.filter(
      (entry) => subscribed.has(entry.feedId) && !present.has(entry.id),
    );
    if (added.length > 0) {
      const arrived = this.holdLists();
      this.entries = [...this.entries, ...added];
      arrived();
      let fresh = added;
      try {
        fresh = await this.saveNew(added, found.bodies);
      } catch (error) {
        // unsaved entries must not look known, or the next drain skips them for good
        const unsaved = new Set(added.map((entry) => entry.id));
        this.entries = this.entries.filter((entry) => !unsaved.has(entry.id));
        throw error;
      }
      if (fresh.length > 0) {
        this.tabs?.tell({ kind: "entries", ids: fresh.map(({ id }) => id) });
        this.sync.queue({ added: fresh });
      }
    }
    return added.length;
  }

  /**
   * Save new entries and their bodies, in memory when there is no database;
   * the ones that were new. One another tab stored first is taken as it
   * stands there, and one whose feed it removed goes.
   */
  private async saveNew(
    entries: Entry[],
    bodies: ReadonlyMap<string, string>,
  ): Promise<Entry[]> {
    let fresh = entries;
    if (this.db) {
      const { stored, dropped } = await this.db.putEntries(entries, bodies);
      const known = new Set(stored.map((entry) => entry.id));
      fresh = entries.filter(({ id }) => !(known.has(id) || dropped.has(id)));
      if (dropped.size > 0) {
        this.entries = this.entries.filter((entry) => !dropped.has(entry.id));
      }
      await this.takeEntries(stored);
    } else {
      for (const entry of entries) {
        this.memoryBodies.set(entry.id, bodies.get(entry.id) ?? "");
      }
    }
    return fresh;
  }

  /** An entry's stored body; empty when there is none. */
  private storedBody(id: string): Promise<string> {
    return (
      this.db?.getBody(id) ?? Promise.resolve(this.memoryBodies.get(id) ?? "")
    );
  }

  /** Keep a downloaded body. */
  private async keepBody(id: string, body: string): Promise<void> {
    if (this.db) {
      await this.db.putBody(id, body);
    } else {
      this.memoryBodies.set(id, body);
    }
  }

  private drainExtension(): Promise<void> {
    // one tab at a time, so what one takes and acknowledges is stored before another asks
    this.draining ??= inTurn(() => this.drainOnce()).finally(() => {
      this.draining = undefined;
    });
    return this.draining;
  }

  /** Take what the extension has waiting, draining again while it says more is left. */
  private async drainOnce(): Promise<void> {
    let more = true;
    for (let round = 0; more && round < MAX_DRAINS; round += 1) {
      // biome-ignore lint/performance/noAwaitInLoops: each drain follows the acknowledgment of the last
      more = await this.drainRound();
    }
  }

  /** One drain and its acknowledgment; whether the extension has more waiting. */
  private async drainRound(): Promise<boolean> {
    let more = false;
    const response = this.extension.version
      ? await this.extension.send({ type: "drain" })
      : undefined;
    if (response?.type === "drained") {
      // a feed added in another tab must be known here before its articles are acknowledged
      await this.takeFeeds();
      const known = new Set(this.entries.map((entry) => entry.id));
      const found: PreparedEntries = { entries: [], bodies: new Map() };
      for (const pulled of response.pulled) {
        // biome-ignore lint/performance/noAwaitInLoops: one feed at a time so no entry is added twice
        const prepared = await this.takePulled(pulled, known);
        found.entries.push(...prepared.entries);
        for (const [id, body] of prepared.bodies) {
          found.bodies.set(id, body);
        }
      }
      await this.commitEntries(found);
      await this.applyStatus(response.status);
      this.extensionChecking = response.checking === true;
      await this.extension.send({ type: "ack", upTo: response.seq });
      // extensions before paged drains send no flag
      more = response.more === true && response.seq > 0;
    } else if (!this.extension.version) {
      // a single failed pickup says nothing of what the extension is checking; only a gone one checks nothing
      this.extensionChecking = false;
    }
    return more;
  }

  /**
   * A pulled feed's new entries, prepared; the feed's own name, site and
   * picture are updated now. Those updates stay on this device: they keep
   * `updatedAt` and are not sent, so they never outweigh a person's change on
   * another device, and every device reads them from the feed itself.
   */
  private async takePulled(
    pulled: PulledFeed,
    known: Set<string>,
  ): Promise<PreparedEntries> {
    const feed = this.feeds.find((candidate) => candidate.id === pulled.feedId);
    let prepared: PreparedEntries = { entries: [], bodies: new Map() };
    if (feed) {
      prepared = await prepareEntries(feed, pulled.feed, known);
      const before = [feed.title, feed.siteUrl, feed.icon].join("\n");
      if (!feed.renamed) {
        feed.title = pulled.feed.title || feed.title;
      }
      feed.siteUrl = upgradedAddress(pulled.feed.siteUrl) || feed.siteUrl;
      feed.icon = upgradedAddress(pulled.feed.iconUrl) || feed.icon;
      if ([feed.title, feed.siteUrl, feed.icon].join("\n") !== before) {
        await this.patchStored([feed], ["title", "siteUrl", "icon"]);
        this.tabs?.tell({ kind: "lists" });
      }
    }
    return prepared;
  }

  private async applyStatus(statuses: FeedStatus[]): Promise<void> {
    const changed: Feed[] = [];
    const byId = new Map(this.feeds.map((feed) => [feed.id, feed]));
    const nextChecks: number[] = [];
    for (const status of statuses) {
      const feed = byId.get(status.feedId);
      if (feed !== undefined && status.nextCheck !== undefined) {
        nextChecks.push(status.nextCheck);
      }
      if (
        feed !== undefined &&
        (feed.lastFetched !== status.lastChecked || feed.error !== status.error)
      ) {
        feed.lastFetched = status.lastChecked;
        feed.error = status.error;
        changed.push(feed);
      }
    }
    this.watchOverdue(overdueAt(nextChecks));
    await this.patchStored(changed, ["lastFetched", "error"]);
  }

  /** Set `overdue` from whether `when` has passed, and again once it does; one timer however many feeds. */
  private watchOverdue(when: number): void {
    clearTimeout(this.overdueTimer);
    this.overdueTimer = undefined;
    const wait = when - Date.now();
    this.overdue = wait <= 0;
    if (wait > 0 && Number.isFinite(wait)) {
      this.overdueTimer = setTimeout(
        () => this.watchOverdue(when),
        Math.min(wait, MAX_TIMER_MS),
      );
    }
  }

  /**
   * Hand the extension the feeds to check, with any answers already taken in
   * (`firstChecks`, by id) as their first checks, split over as many messages
   * as those answers need (see `trackMessages`).
   */
  private async trackFeeds(
    firstChecks = new Map<string, FetchOutcome>(),
  ): Promise<void> {
    if (this.extension.version) {
      await inTurn(() => this.trackInTurn(firstChecks));
    }
  }

  private async trackInTurn(
    firstChecks: Map<string, FetchOutcome>,
  ): Promise<void> {
    // the list replaces the last one sent, so it holds the feeds added in other tabs too
    await this.takeFeeds();
    const withEntries = new Set(this.entries.map((entry) => entry.feedId));
    // a plain http feed is never fetched; its https address is tried apart from the schedule
    const feeds: TrackedFeed[] = this.feeds
      .filter((feed) => !isPlainHttp(feed.url))
      .map((feed) => ({
        id: feed.id,
        url: feed.url,
        empty: !withEntries.has(feed.id),
      }));
    for (const message of trackMessages(feeds, firstChecks)) {
      // biome-ignore lint/performance/noAwaitInLoops: each message replaces the list the last one sent, so they go in order
      await this.extension.send(
        this.untold === true
          ? { type: "track", feeds: message, forget: true }
          : { type: "track", feeds: message },
      );
    }
    this.untold = false;
  }
}

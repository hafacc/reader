import { afterEach, beforeEach, describe, expect, spyOn, test } from "bun:test";
import { IDBFactory } from "fake-indexeddb";
import type { ParsedFeed } from "$shared/feed.ts";
import type {
  ExtensionRequest,
  ExtensionResponse,
  PulledFeed,
  TrackedFeed,
} from "$shared/protocol.ts";
import { Database } from "./db.ts";
import { Reader } from "./reader.svelte.ts";
import { clearingStep, setClearingStep } from "./sync/clearing.ts";
import { sampleEntry, sampleFeed } from "./sync/fixtures.ts";
import type { LocalChange } from "./sync/host.ts";
import type { Entry, Feed } from "./types.ts";

/** An extension both tabs talk to, which hands over each pull until it is acknowledged. */
class SharedExtension {
  tracked: TrackedFeed[] = [];
  /** Whether it was last told to forget every feed not tracked. */
  forgot = false;
  waiting: PulledFeed[] = [];
  /** Drains answered and not yet acknowledged; two at once would each take the same articles. */
  open = 0;
  mostOpen = 0;

  async send(request: ExtensionRequest): Promise<ExtensionResponse> {
    // as messages take a moment
    await new Promise((resolve) => {
      setTimeout(resolve, 1);
    });
    let response: ExtensionResponse;
    if (request.type === "ping") {
      response = { type: "pong", version: "1.0.0" };
    } else if (request.type === "track") {
      this.tracked = request.feeds;
      this.forgot ||= request.forget === true;
      response = { type: "tracked" };
    } else if (request.type === "drain") {
      this.open += 1;
      this.mostOpen = Math.max(this.mostOpen, this.open);
      response = {
        type: "drained",
        seq: this.waiting.length,
        more: false,
        status: [],
        pulled: [...this.waiting],
      };
    } else if (request.type === "ack") {
      this.open -= 1;
      this.waiting.splice(0, request.upTo);
      response = { type: "acked" };
    } else {
      response = { type: "queued" };
    }
    return response;
  }
}

function pull(feedId: string, guid: string): PulledFeed {
  const feed: ParsedFeed = {
    title: "",
    siteUrl: "",
    iconUrl: "",
    entries: [
      {
        guid,
        title: guid,
        url: "",
        published: 0,
        author: "",
        imageUrl: "",
        summary: "",
        html: `<p>${guid}</p>`,
        categories: [],
      },
    ],
  };
  return { feedId, feed, etag: "", lastModified: "" };
}

const readers: Reader[] = [];
let extension: SharedExtension;

/** A tab on the shared database; a `deaf` one neither hears nor tells the others, as while it is frozen. */
async function openTab(deaf = false): Promise<Reader> {
  const reader = new Reader();
  reader.extension.send = (request): Promise<ExtensionResponse> =>
    extension.send(request);
  await reader.init();
  // the drain that follows the opening checks
  await heard();
  if (deaf) {
    reader["tabs"]?.close();
    reader["tabs"] = undefined;
  }
  readers.push(reader);
  return reader;
}

function heard(): Promise<void> {
  return new Promise((resolve) => {
    setTimeout(resolve, 60);
  });
}

/** Web Locks in one process: each request for a name waits for the one before. */
function fakeLocks(): {
  request: (name: string, task: () => unknown) => Promise<unknown>;
} {
  const last = new Map<string, Promise<unknown>>();
  return {
    request: async (name, task): Promise<unknown> => {
      const turn = (last.get(name) ?? Promise.resolve()).then(task, task);
      last.set(name, turn);
      return await turn;
    },
  };
}

function byName(first: string, second: string): number {
  return first.localeCompare(second);
}

/** What the database holds, as a tab opened now would read it. */
async function stored(): Promise<{ feeds: Feed[]; entries: Entry[] }> {
  const db = await Database.open();
  const found = await db.loadAll();
  db.close();
  return found;
}

beforeEach(async () => {
  globalThis.indexedDB = new IDBFactory();
  localStorage.clear();
  extension = new SharedExtension();
  Object.defineProperty(navigator, "locks", {
    configurable: true,
    value: fakeLocks(),
  });
  const db = await Database.open();
  await db.putFeed(sampleFeed({ id: "old", url: "https://old.example/feed" }));
  await db.putEntries(
    [sampleEntry({ id: "one", feedId: "old", guid: "one" })],
    new Map([["one", "body"]]),
  );
  db.close();
});

afterEach(() => {
  for (const reader of readers.splice(0)) {
    reader["tabs"]?.close();
    reader["db"]?.close();
  }
  Reflect.deleteProperty(navigator, "locks");
  // every test file shares these globals
  globalThis.indexedDB = new IDBFactory();
  localStorage.clear();
});

/** Follow a feed in one tab, up to its being stored, as adding or importing one does. */
async function follow(reader: Reader, id: string): Promise<void> {
  await reader["applyRemote"]({
    feeds: [sampleFeed({ id, url: `https://${id}.example/feed` })],
    removedFeeds: new Map(),
    entries: [],
    settings: new Map(),
    removedSettings: new Map(),
  });
}

describe("two open tabs", () => {
  test.each([false, true])(
    "neither loses the articles of a feed added in one, the other deaf: %p",
    async (deaf) => {
      const first = await openTab();
      const second = await openTab(deaf);
      await follow(first, "new");
      extension.waiting = [pull("new", "fresh")];
      await second.collect();
      expect(extension.waiting).toEqual([]);
      expect(second.entries.map((entry) => entry.guid)).toContain("fresh");
      const { entries } = await stored();
      expect(entries.map((entry) => entry.guid).toSorted(byName)).toEqual([
        "fresh",
        "one",
      ]);
      await heard();
      expect(first.entries).toHaveLength(deaf ? 1 : 2);
    },
  );

  test.each([false, true])(
    "the extension checks the feeds of both, the other deaf: %p",
    async (deaf) => {
      const first = await openTab();
      const second = await openTab(deaf);
      await follow(first, "new");
      await second.connect();
      expect(extension.tracked.map(({ id }) => id).toSorted(byName)).toEqual([
        "new",
        "old",
      ]);
      await first.removeFeed("new");
      await second.connect();
      expect(extension.tracked.map(({ id }) => id)).toEqual(["old"]);
      expect(second.feeds.map(({ id }) => id)).toEqual(["old"]);
    },
  );

  test.each([false, true])(
    "marking read in one keeps the star set in the other, deaf: %p",
    async (deaf) => {
      const first = await openTab();
      const second = await openTab(deaf);
      const sent: LocalChange[] = [];
      second.sync.queue = (change): void => {
        sent.push(change);
      };
      await first.toggleStarFor("one");
      await second.toggleReadFor("one");
      const both = [{ id: "one", read: true, starred: true }];
      expect(sent.at(-1)?.entries).toMatchObject(both);
      expect(second.entries).toMatchObject(both);
      expect((await stored()).entries).toMatchObject(both);
      await heard();
      expect(first.entries[0]?.read).toBe(!deaf);
    },
  );

  test("a feed renamed in one keeps its name when the other moves it", async () => {
    const first = await openTab();
    const second = await openTab(true);
    await first.renameFeed("old", "Mine");
    await second.setFolder("old", "News");
    expect((await stored()).feeds).toMatchObject([
      { title: "Mine", folder: "News", renamed: true },
    ]);
  });

  test("an article read in one is not made unread by the other storing it again", async () => {
    const first = await openTab();
    const second = await openTab(true);
    extension.waiting = [pull("old", "fresh")];
    await first.collect();
    const id = first.entries.find((entry) => entry.guid === "fresh")?.id ?? "";
    await first.toggleReadFor(id);
    // the first tab closed before it could acknowledge
    extension.waiting = [pull("old", "fresh")];
    await second.collect();
    expect(second.entries.find((entry) => entry.id === id)?.read).toBe(true);
  });

  test("the tabs take turns with the extension", async () => {
    const [first, second] = [await openTab(), await openTab()];
    extension.waiting = [pull("old", "fresh")];
    await Promise.all([first.collect(), second.collect()]);
    await heard();
    expect(extension.mostOpen).toBe(1);
    for (const reader of [first, second]) {
      expect(reader.entries).toHaveLength(2);
    }
  });
});

describe("clearing the device", () => {
  test("a tab told to open again stores nothing more", async () => {
    const reload = spyOn(location, "reload").mockImplementation(
      () => undefined,
    );
    const first = await openTab();
    const second = await openTab();
    first["tabs"]?.tell({ kind: "reopen" });
    await heard();
    expect(reload).toHaveBeenCalled();
    reload.mockRestore();
    await first["clearLocal"]();
    await expect(follow(second, "late")).rejects.toThrow();
    expect(await stored()).toEqual({ feeds: [], entries: [] });
  });

  test("a sign-out cut short is finished before anything shows, and the extension forgets the feeds", async () => {
    localStorage.setItem("h-reader:sync-account", "alice");
    localStorage.setItem("h-reader:signed-in", "1");
    localStorage.setItem("h-reader:sync:alice", "{}");
    setClearingStep("device");
    const shown: number[] = [];
    const reader = new Reader();
    reader.sync.resume = (): void => {
      shown.push(reader.feeds.length, reader.entries.length);
    };
    reader.extension.send = (request): Promise<ExtensionResponse> =>
      extension.send(request);
    readers.push(reader);
    await reader.init();
    expect(shown).toEqual([0, 0]);
    expect(await stored()).toEqual({ feeds: [], entries: [] });
    expect(extension.tracked).toEqual([]);
    expect(extension.forgot).toBe(true);
    // the sign-in itself is Firebase's to end
    expect(clearingStep()).toBe("account");
    expect(localStorage.getItem("h-reader:sync-account")).toBeNull();
    expect(localStorage.getItem("h-reader:signed-in")).toBeNull();
    expect(localStorage.getItem("h-reader:sync:alice")).toBeNull();
  });

  test("a tab opening while another clears waits for it", async () => {
    let finish: () => void = () => undefined;
    const clearing = navigator.locks.request(
      "h-reader:clearing",
      () =>
        new Promise<void>((resolve) => {
          finish = resolve;
        }),
    );
    const opening = openTab();
    await heard();
    const db = await Database.open();
    await db.clear();
    db.close();
    finish();
    await clearing;
    expect((await opening).feeds).toEqual([]);
  });

  test("feeds the person adds to the account count as changed now, and another account's removals are forgotten", async () => {
    const reader = await openTab();
    const host = reader.sync["host"];
    await reader["remember"](new Map([["feed:gone", 5]]));
    const other = await openTab();
    expect(other["tombstones"].size).toBe(1);
    const before = Date.now();
    await host.renewFeeds(["old"]);
    await host.forgetRemovals();
    const [feed] = (await stored()).feeds;
    expect(feed?.updatedAt).toBeGreaterThanOrEqual(before);
    const db = await Database.open();
    expect((await db.loadTombstones()).size).toBe(0);
    db.close();
    await heard();
    expect(other["tombstones"].size).toBe(0);
    expect(other.feeds[0]?.updatedAt).toBeGreaterThanOrEqual(before);
  });
});

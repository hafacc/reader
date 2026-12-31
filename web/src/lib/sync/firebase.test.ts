import {
  afterAll,
  afterEach,
  beforeEach,
  describe,
  expect,
  mock,
  spyOn,
  test,
} from "bun:test";
import { FirebaseError } from "firebase/app";
// biome-ignore lint/performance/noNamespaceImport: the stand-in keeps every other export
import * as authModule from "firebase/auth";
// biome-ignore lint/performance/noNamespaceImport: the stand-in keeps every other export
import * as firestoreModule from "firebase/firestore";
import { firebaseConfig } from "../config.ts";
import type { AccountProvider } from "./accounts.ts";
import { bodyHash } from "./bodies.ts";
import { clearingStep, setClearingStep } from "./clearing.ts";
import { subscriptionDocument, subscriptionTombstone } from "./documents.ts";
import { sampleEntry, sampleFeed } from "./fixtures.ts";
import type { LocalData, SyncHost, SyncReport } from "./host.ts";

// copies, since a stand-in changes the namespaces themselves
const realAuth = { ...authModule };
const realFirestore = { ...firestoreModule };
const realInitializeFirestore = firestoreModule.initializeFirestore;
const realTerminate = firestoreModule.terminate;
let firestoreSetups = 0;
let authListenersStopped = 0;

/** What happened to the stand-in account, in order. */
let steps: string[] = [];
/** The code each sign-in call fails with; none when it works. */
let failures: Partial<Record<string, string>> = {};
/** Whether removing the user wants a more recent sign-in the first time. */
let tooOld = false;
/** The Apple token each sign-in window gives, in turn. */
let tokens = 0;

/** What the stand-in account holds, by path; undefined for tests that only count looks at it. */
let account: Map<string, Record<string, unknown>> | undefined;
/** Whether reads and writes reach the stand-in account. */
let reachable = true;
/** Writes that wait for it to be reachable, as Firestore keeps them. */
let unsentWrites: (() => void)[] = [];
/** Told who is signed in, as Firebase tells each listener. */
let authListeners: ((user: authModule.User | null) => void)[] = [];
/** Firebase's current user, as it is remembered between starts. */
let signedInUser: authModule.User | null = null;

/** Sign the stand-in user in or out, by this app or from elsewhere. */
function signedIn(user: authModule.User | null): void {
  signedInUser = user;
  for (const listener of authListeners) {
    listener(user);
  }
}

/** Have reads and writes reach the account or not, and the browser say so. */
function setReachable(now: boolean): void {
  reachable = now;
  Object.defineProperty(navigator, "onLine", {
    configurable: true,
    value: now,
  });
  if (now) {
    for (const write of unsentWrites.splice(0)) {
      write();
    }
    globalThis.dispatchEvent(new Event("online"));
  }
}

/** The stand-in account's documents in one collection, as a snapshot. */
function snapshotOf(path: string): object {
  const docs = [...(account ?? [])]
    .filter(
      ([key]) =>
        key.startsWith(`${path}/`) && !key.slice(path.length + 1).includes("/"),
    )
    .map(([key, fields]) => ({
      id: key.slice(path.length + 1),
      data: (): object => fields,
      get: (field: string): unknown => fields[field],
      metadata: { hasPendingWrites: false },
    }));
  return {
    empty: docs.length === 0,
    docs,
    docChanges: () => docs.map((found) => ({ type: "added", doc: found })),
    metadata: { fromCache: false },
  };
}

/** Write once the account can be reached. */
function whenReachable(write: () => void): Promise<void> {
  return new Promise((resolve) => {
    function land(): void {
      write();
      resolve();
    }
    if (reachable) {
      land();
    } else {
      unsentWrites.push(land);
    }
  });
}

function step(name: string, detail = ""): Promise<void> {
  steps.push(`${name} ${detail}`.trim());
  const code = failures[name];
  return code === undefined
    ? Promise.resolve()
    : Promise.reject(new FirebaseError(code, name));
}

/** A signed-in account with these sign-ins connected. */
function userWith(...providers: AccountProvider[]): authModule.User {
  return userOf("alice", ...providers);
}

function userOf(uid: string, ...providers: AccountProvider[]): authModule.User {
  const user = {
    uid,
    providerData: providers.map((providerId) => ({ providerId })),
  };
  // biome-ignore lint/nursery/noUnsafeTypeAssertion: only what the code reads of a user
  return user as authModule.User;
}

/** What a sign-in window gives: Apple's with its access token. */
function answerOf(provider: authModule.AuthProvider): object {
  const { providerId } = provider;
  tokens += 1;
  return {
    providerId,
    // biome-ignore lint/style/useNamingConvention: firebase's own name
    _tokenResponse: { providerId, oauthAccessToken: `token-${tokens}` },
  };
}

// the Node build of Firebase Auth cannot hold browser sign-in, so a stand-in
mock.module("firebase/auth", () => ({
  ...authModule,
  initializeAuth: (): object => ({
    authStateReady: (): Promise<void> => Promise.resolve(),
    get currentUser(): authModule.User | null {
      return signedInUser;
    },
  }),
  signInWithPopup: async (
    _auth: object,
    provider: authModule.AuthProvider,
  ): Promise<object> => {
    await step("signIn", provider.providerId);
    return answerOf(provider);
  },
  linkWithPopup: async (
    _user: object,
    provider: authModule.AuthProvider,
  ): Promise<object> => {
    await step("link", provider.providerId);
    return answerOf(provider);
  },
  reauthenticateWithPopup: async (
    _user: object,
    provider: authModule.AuthProvider,
  ): Promise<object> => {
    await step("confirm", provider.providerId);
    return answerOf(provider);
  },
  reload: (): Promise<void> => Promise.resolve(),
  revokeAccessToken: (_auth: object, token: string): Promise<void> =>
    step("revoke", token),
  deleteUser: async (): Promise<void> => {
    await step("delete");
    if (tooOld) {
      tooOld = false;
      throw new FirebaseError("auth/requires-recent-login", "delete");
    }
  },
  signOut: async (): Promise<void> => {
    await step("signOut");
    signedIn(null);
  },
  onAuthStateChanged: (
    _auth: object,
    listener: (user: authModule.User | null) => void,
  ): (() => void) => {
    authListeners.push(listener);
    return () => {
      authListenersStopped += 1;
      authListeners = authListeners.filter((other) => other !== listener);
    };
  },
}));
mock.module("firebase/firestore", () => ({
  ...firestoreModule,
  waitForPendingWrites: (): Promise<void> =>
    unsentWrites.length === 0
      ? Promise.resolve()
      : whenReachable(() => undefined),
  // a query stands for its whole collection, which is all the tests need
  query: (ref: object): object => ref,
  getDocsFromServer: async (ref: { path: string }): Promise<object> => {
    if (account === undefined) {
      await step("empty");
      return { empty: true, docs: [] };
    } else if (reachable) {
      return await Promise.resolve(snapshotOf(ref.path));
    } else {
      throw new FirebaseError("unavailable", "offline");
    }
  },
  getDocFromServer: (ref: { path: string }): Promise<object> =>
    reachable
      ? Promise.resolve({ exists: () => account?.has(ref.path) === true })
      : Promise.reject(new FirebaseError("unavailable", "offline")),
  onSnapshot: (
    ref: { path: string },
    _options: object,
    next: (snapshot: object) => void,
  ): (() => void) => {
    let open = true;
    whenReachable(() => {
      if (open) {
        next(snapshotOf(ref.path));
      }
    }).catch(() => undefined);
    return () => {
      open = false;
    };
  },
  writeBatch: (): object => {
    const batch: [string, Record<string, unknown>][] = [];
    return {
      set(ref: { path: string }, fields: Record<string, unknown>): void {
        batch.push([ref.path, fields]);
      },
      delete: (): void => undefined,
      commit: (): Promise<void> =>
        whenReachable(() => {
          for (const [path, fields] of batch) {
            steps.push(`write ${path}`);
            account?.set(path, fields);
          }
        }),
    };
  },
  setDoc: (
    ref: { path: string },
    fields: Record<string, unknown>,
  ): Promise<void> => whenReachable(() => account?.set(ref.path, fields)),
  terminate: async (db: firestoreModule.Firestore): Promise<void> => {
    unsentWrites = [];
    // only a stopped one can be set up again
    await realTerminate(db);
    await step("terminate");
  },
  clearIndexedDbPersistence: (): Promise<void> => step("clearCache"),
  initializeFirestore: (
    ...args: Parameters<typeof realInitializeFirestore>
  ): ReturnType<typeof realInitializeFirestore> => {
    firestoreSetups += 1;
    return realInitializeFirestore(...args);
  },
}));

const {
  connectTo,
  deleteAccountOf,
  finishSignOut,
  firebaseServices,
  signInWith,
  startFirebase,
} = await import("./firebase.ts");

const engines: ReturnType<typeof startFirebase>[] = [];
/** What the engine last reported. */
let last: SyncReport | undefined;

beforeEach(() => {
  steps = [];
  failures = {};
  tooOld = false;
  tokens = 0;
  account = undefined;
  setReachable(true);
  authListeners = [];
  signedInUser = null;
  localStorage.clear();
});

afterEach(() => {
  for (const engine of engines.splice(0)) {
    engine.dispose();
  }
  // every test file shares these globals
  Reflect.deleteProperty(navigator, "onLine");
  localStorage.clear();
});

// stand-ins otherwise stay for the test files after this one
afterAll(() => {
  mock.module("firebase/auth", () => realAuth);
  mock.module("firebase/firestore", () => realFirestore);
});

const host: SyncHost = {
  local: (): LocalData => ({
    feeds: [],
    entries: [],
    settings: {},
    tombstones: new Map<string, number>(),
  }),
  apply: (): Promise<void> => Promise.resolve(),
  body: (): Promise<string> => Promise.resolve(""),
  clear: (): Promise<void> => Promise.resolve(),
  forgetRemovals: (): Promise<void> => Promise.resolve(),
  renewFeeds: (): Promise<void> => Promise.resolve(),
  tellTabs: (): void => undefined,
};

test("starting sync again reuses Firebase instead of setting it up twice", () => {
  const first = firebaseServices(firebaseConfig);
  expect(() => {
    startFirebase(firebaseConfig, host, () => undefined);
    startFirebase(firebaseConfig, host, () => undefined);
  }).not.toThrow();
  expect(firebaseServices(firebaseConfig)).toBe(first);
  expect(firestoreSetups).toBe(1);
});

test("Firestore refuses a second setup with its options, which a restart once hit", () => {
  const { db } = firebaseServices(firebaseConfig);
  expect(() =>
    realInitializeFirestore(db.app, {
      localCache: firestoreModule.persistentLocalCache({
        tabManager: firestoreModule.persistentMultipleTabManager(),
      }),
    }),
  ).toThrow("initializeFirestore() has already been called");
});

test("disposing the engine stops its sign-in listener and browser handlers", () => {
  const windowRemoved = spyOn(globalThis, "removeEventListener");
  const documentRemoved = spyOn(document, "removeEventListener");
  const before = authListenersStopped;
  startFirebase(firebaseConfig, host, () => undefined).dispose();
  const removed = new Set(
    [...windowRemoved.mock.calls, ...documentRemoved.mock.calls].map(
      ([type]) => type,
    ),
  );
  windowRemoved.mockRestore();
  documentRemoved.mockRestore();
  expect(authListenersStopped).toBe(before + 1);
  expect(removed).toEqual(
    new Set(["offline", "online", "pagehide", "visibilitychange"]),
  );
});

/** One look at each of the account's collections, which are empty here. */
const EMPTIED = ["empty", "empty", "empty"];

test("closing a sign-in window, or Cancel on Apple's page, is not an error", async () => {
  const { auth } = firebaseServices(firebaseConfig);
  expect(await signInWith(auth, "apple.com")).toBe("signed-in");
  failures = { signIn: "auth/popup-closed-by-user" };
  expect(await signInWith(auth, "google.com")).toBe("closed");
  failures = { signIn: "auth/user-cancelled" };
  expect(await signInWith(auth, "apple.com")).toBe("closed");
  failures = { signIn: "auth/popup-blocked" };
  expect(await signInWith(auth, "apple.com")).toBe("blocked");
  failures = { signIn: "auth/network-request-failed" };
  await expect(signInWith(auth, "apple.com")).rejects.toThrow();
  expect(steps[0]).toBe("signIn apple.com");
});

test("a sign-in whose email belongs to another way of signing in says so", async () => {
  const { auth } = firebaseServices(firebaseConfig);
  failures = { signIn: "auth/account-exists-with-different-credential" };
  expect(await signInWith(auth, "google.com")).toBe("email-in-use");
});

test("connecting a sign-in that belongs to another account changes nothing", async () => {
  const user = userWith("google.com");
  failures = { link: "auth/credential-already-in-use" };
  expect(await connectTo(user, "apple.com")).toBe("in-use");
  // only the window: no sign-in to the other account, and nothing deleted
  expect(steps).toEqual(["link apple.com"]);
});

test("connecting a sign-in whose email belongs to another account is told apart", async () => {
  failures = { link: "auth/email-already-in-use" };
  expect(await connectTo(userWith("apple.com"), "google.com")).toBe(
    "email-in-use",
  );
  expect(steps).toEqual(["link google.com"]);
});

test("connecting works, also when another device did it first, and closing is not an error", async () => {
  const user = userWith("google.com");
  expect(await connectTo(user, "apple.com")).toBe("connected");
  failures = { link: "auth/provider-already-linked" };
  expect(await connectTo(user, "apple.com")).toBe("connected");
  failures = { link: "auth/popup-closed-by-user" };
  expect(await connectTo(user, "apple.com")).toBe("closed");
});

test("deleting with Apple connected confirms with Apple and revokes it before anything is deleted", async () => {
  const services = firebaseServices(firebaseConfig);
  const user = userWith("google.com", "apple.com");
  expect(await deleteAccountOf(services, user)).toBe("deleted");
  expect(steps).toEqual([
    "confirm apple.com",
    "revoke token-1",
    ...EMPTIED,
    "delete",
    "signOut",
  ]);
});

test("deleting a Google account asks Apple for nothing", async () => {
  const services = firebaseServices(firebaseConfig);
  expect(await deleteAccountOf(services, userWith("google.com"))).toBe(
    "deleted",
  );
  expect(steps).toEqual([
    "confirm google.com",
    ...EMPTIED,
    "delete",
    "signOut",
  ]);
});

test("an account is deleted even when Apple cannot be revoked, and that is told", async () => {
  const services = firebaseServices(firebaseConfig);
  const quiet = spyOn(console, "warn").mockImplementation(() => undefined);
  failures = { revoke: "auth/network-request-failed" };
  expect(await deleteAccountOf(services, userWith("apple.com"))).toBe(
    "apple-listed",
  );
  quiet.mockRestore();
  expect(steps).toEqual([
    "confirm apple.com",
    "revoke token-1",
    ...EMPTIED,
    "delete",
    "signOut",
  ]);
});

test("closing the window that confirms deleting deletes nothing", async () => {
  const services = firebaseServices(firebaseConfig);
  failures = { confirm: "auth/user-cancelled" };
  expect(await deleteAccountOf(services, userWith("apple.com"))).toBe("closed");
  expect(steps).toEqual(["confirm apple.com"]);
});

test("a deletion too long after confirming signs in again and revokes that Apple sign-in too", async () => {
  const services = firebaseServices(firebaseConfig);
  tooOld = true;
  expect(await deleteAccountOf(services, userWith("apple.com"))).toBe(
    "deleted",
  );
  expect(steps).toEqual([
    "confirm apple.com",
    "revoke token-1",
    ...EMPTIED,
    "delete",
    "confirm apple.com",
    "revoke token-2",
    "delete",
    "signOut",
  ]);
});

test("a deletion whose second sign-in does not open fails, signed out", async () => {
  const services = firebaseServices(firebaseConfig);
  tooOld = true;
  const deletion = deleteAccountOf(services, userWith("google.com"), {
    emptied: () => {
      failures = { confirm: "auth/popup-blocked" };
    },
  });
  await expect(deletion).rejects.toThrow("delete");
  expect(steps).toEqual([
    "confirm google.com",
    ...EMPTIED,
    "delete",
    "confirm google.com",
    "signOut",
  ]);
});

test("deleting carries on syncing when the documents could not be removed", async () => {
  const services = firebaseServices(firebaseConfig);
  failures = { empty: "unavailable" };
  let kept = 0;
  const deletion = deleteAccountOf(services, userWith("google.com"), {
    kept: () => {
      kept += 1;
    },
  });
  await expect(deletion).rejects.toThrow();
  expect(kept).toBe(1);
  expect(steps).toEqual(["confirm google.com", "empty"]);
});

test("deleting another account than this device's leaves its marker, as on the delete page", async () => {
  localStorage.setItem("h-reader:sync-account", "bob");
  await deleteAccountOf(
    firebaseServices(firebaseConfig),
    userWith("google.com"),
  );
  expect(localStorage.getItem("h-reader:sync-account")).toBe("bob");
  localStorage.setItem("h-reader:sync-account", "alice");
  await deleteAccountOf(
    firebaseServices(firebaseConfig),
    userWith("google.com"),
  );
  expect(localStorage.getItem("h-reader:sync-account")).toBe("deleted");
});

/** Note what the other tabs are told. */
function noteTold(news: string): void {
  steps.push(`tell ${news}`);
}

/** A device whose data the engine syncs, with what it was told to do. */
class Device implements SyncHost {
  /** Article text by entry id. */
  readonly bodies = new Map<string, string>();
  data: { -readonly [Key in keyof LocalData]: LocalData[Key] };

  constructor(feedIds: readonly string[]) {
    this.data = {
      feeds: feedIds.map((id) => sampleFeed({ id })),
      entries: feedIds.map((id) =>
        sampleEntry({ id: `entry-${id}`, feedId: id }),
      ),
      settings: {},
      tombstones: new Map(),
    };
  }

  local = (): LocalData => this.data;
  body = (id: string): Promise<string> =>
    Promise.resolve(this.bodies.get(id) ?? "");

  apply: SyncHost["apply"] = (change) => {
    const gone = new Set(change.removedFeeds.keys());
    const known = new Set(change.feeds.map(({ id }) => id));
    this.data.feeds = [
      ...this.data.feeds.filter(({ id }) => !(gone.has(id) || known.has(id))),
      ...change.feeds,
    ];
    return Promise.resolve();
  };

  clear = async (): Promise<void> => {
    await step("clear", clearingStep());
    this.data = new Device([]).data;
  };

  forgetRemovals = (): Promise<void> => {
    this.data.tombstones = new Map();
    return Promise.resolve();
  };

  renewFeeds: SyncHost["renewFeeds"] = (ids) => {
    this.data.feeds = this.data.feeds.map((feed) =>
      ids.includes(feed.id) ? { ...feed, updatedAt: Date.now() } : feed,
    );
    return Promise.resolve();
  };

  readonly tellTabs = noteTold;

  get feedIds(): string[] {
    return this.data.feeds.map(({ id }) => id).toSorted(byText);
  }
}

function byText(first: string, second: string): number {
  return first.localeCompare(second);
}

/** Start the engine on a device, as opening the app does; `last` follows its reports. */
function start(device: Device): ReturnType<typeof startFirebase> {
  const engine = startFirebase(firebaseConfig, device, (report) => {
    last = report;
  });
  engines.push(engine);
  signedIn(signedInUser);
  return engine;
}

/** Wait until something is so, failing when it takes too long. */
async function until(check: () => boolean): Promise<void> {
  const end = Date.now() + 3000;
  while (!check() && Date.now() < end) {
    // biome-ignore lint/performance/noAwaitInLoops: looks again until it is so
    await new Promise((resolve) => {
      setTimeout(resolve, 5);
    });
  }
  if (!check()) {
    throw new Error("it never came to be so");
  }
}

/** An account following these feeds, and with these removed. */
function accountWith(
  uid: string,
  feedIds: readonly string[],
  removed: readonly string[] = [],
): void {
  account ??= new Map();
  for (const id of feedIds) {
    account.set(`users/${uid}/subscriptions/${id}`, {
      ...subscriptionDocument(sampleFeed({ id, updatedAt: 50 })),
    });
  }
  for (const id of removed) {
    account.set(`users/${uid}/subscriptions/${id}`, {
      ...subscriptionTombstone(5000),
    });
  }
}

function writes(): string[] {
  return steps.filter((name) => name.startsWith("write "));
}

/** A device synced with an account that has all of it. */
async function synced(): Promise<{
  device: Device;
  engine: ReturnType<typeof startFirebase>;
}> {
  account = new Map();
  signedInUser = userOf("alice", "google.com");
  const device = new Device(["x", "y"]);
  const engine = start(device);
  await until(() => last?.status === "synced");
  steps = [];
  return { device, engine };
}

describe("signing out", () => {
  test("clears the device and Firestore's copy once everything has landed", async () => {
    const { device, engine } = await synced();
    engine.queue({ feeds: [sampleFeed({ id: "x", updatedAt: 900 })] });
    expect(await engine.signOut(false)).toBe("signed-out");
    expect(steps).toEqual([
      "tell send",
      "write users/alice/subscriptions/x",
      "tell reopen",
      "signOut",
      "clear device",
      "terminate",
      "clearCache",
    ]);
    expect(device.feedIds).toEqual([]);
    expect(last?.signedIn).toBe(false);
    // nothing is left of the account, its progress included
    expect(localStorage).toHaveLength(0);
  });

  test("with a change that cannot be sent asks, and staying loses nothing, later changes included", async () => {
    const { device, engine } = await synced();
    setReachable(false);
    engine.queue({ feeds: [sampleFeed({ id: "x", title: "One" })] });
    expect(await engine.signOut(false)).toBe("unsent");
    expect(steps).toEqual(["tell send"]);
    expect(device.feedIds).toEqual(["x", "y"]);
    expect(last?.signedIn).toBe(true);
    expect(clearingStep()).toBe("");
    engine.queue({ feeds: [sampleFeed({ id: "y", title: "Two" })] });
    engine.sendNow();
    setReachable(true);
    await until(() => writes().length === 2);
    expect(account?.get("users/alice/subscriptions/x")?.["title"]).toBe("One");
    expect(account?.get("users/alice/subscriptions/y")?.["title"]).toBe("Two");
  });

  test("anyway drops what was not sent, which never reaches the next account", async () => {
    const { device, engine } = await synced();
    setReachable(false);
    engine.queue({ feeds: [sampleFeed({ id: "x", title: "Lost" })] });
    expect(await engine.signOut(true)).toBe("signed-out");
    expect(device.feedIds).toEqual([]);
    accountWith("bob", ["z"]);
    setReachable(true);
    signedIn(userOf("bob", "google.com"));
    await until(() => device.feedIds.includes("z"));
    await until(() => last?.status === "synced");
    expect(writes()).toEqual([]);
  });

  test("with no network passes when nothing waits", async () => {
    const { device, engine } = await synced();
    setReachable(false);
    expect(await engine.signOut(false)).toBe("signed-out");
    expect(device.feedIds).toEqual([]);
  });

  test("during the first upload asks", async () => {
    account = new Map();
    setReachable(false);
    signedInUser = userOf("alice", "google.com");
    localStorage.setItem("h-reader:sync-account", "alice");
    const device = new Device(["x"]);
    const engine = start(device);
    expect(await engine.signOut(false)).toBe("unsent");
    expect(device.feedIds).toEqual(["x"]);
  });

  test("waits for an article's text to be in the account too, and picks it up again after a restart", async () => {
    const { device, engine } = await synced();
    const text = "The whole article.";
    const hash = await bodyHash(text);
    device.bodies.set("found", text);
    device.data.entries = [
      ...device.data.entries,
      sampleEntry({ id: "found", feedId: "x", bodyHash: hash }),
    ];
    engine.dispose();
    const key = "h-reader:sync:alice";
    const saved: object = JSON.parse(localStorage.getItem(key) ?? "{}");
    localStorage.setItem(key, JSON.stringify({ ...saved, bodies: ["found"] }));
    setReachable(false);
    const reopened = start(device);
    expect(await reopened.signOut(false)).toBe("unsent");
    setReachable(true);
    expect(await reopened.signOut(false)).toBe("signed-out");
    expect(account?.get(`bodies/${hash}`)?.["text"]).toBe(text);
  });

  test("an upload another tab left behind is sent first", async () => {
    const { device, engine } = await synced();
    const found = sampleEntry({ id: "found", feedId: "x" });
    device.data.entries = [...device.data.entries, found];
    const key = "h-reader:sync:alice";
    const saved: object = JSON.parse(localStorage.getItem(key) ?? "{}");
    localStorage.setItem(key, JSON.stringify({ ...saved, pending: ["found"] }));
    expect(await engine.signOut(false)).toBe("signed-out");
    expect(writes()).toEqual(["write users/alice/entries/found"]);
  });

  test("a sign-in that ends by itself keeps everything, and the same account carries on unasked", async () => {
    const { device } = await synced();
    signedIn(null);
    expect(device.feedIds).toEqual(["x", "y"]);
    expect(steps).toEqual([]);
    expect(localStorage.getItem("h-reader:sync-account")).toBe("alice");
    account?.delete("users/alice/subscriptions/x");
    signedIn(userOf("alice", "google.com"));
    expect(last?.joining).toBe(false);
    await until(() => writes().length > 0);
    expect(writes()).toContain("write users/alice/subscriptions/x");
  });

  test("cut short is finished at the next start: the sign-in ends, then Firestore's copy goes", async () => {
    signedInUser = userOf("alice", "google.com");
    setClearingStep("account");
    await finishSignOut(firebaseConfig);
    expect(steps).toEqual(["signOut", "terminate", "clearCache"]);
    expect(clearingStep()).toBe("");
  });

  test("Firestore's copy that could not go is tried again, unless someone has signed in since", async () => {
    failures = { clearCache: "failed-precondition" };
    setClearingStep("cache");
    await finishSignOut(firebaseConfig);
    expect(clearingStep()).toBe("cache");
    failures = {};
    steps = [];
    signedInUser = userOf("bob", "google.com");
    await finishSignOut(firebaseConfig);
    expect(steps).toEqual([]);
    expect(clearingStep()).toBe("");
  });
});

describe("signing in on a device with feeds", () => {
  /** Sign in to an account lacking one of the device's two feeds, up to the question. */
  async function asked(
    prepare: (device: Device) => void = () => undefined,
  ): Promise<{ device: Device; engine: ReturnType<typeof startFirebase> }> {
    accountWith("bob", ["y", "z"]);
    signedInUser = userOf("bob", "google.com");
    const device = new Device(["x", "y"]);
    prepare(device);
    const engine = start(device);
    await until(() => last?.status === "waiting");
    return { device, engine };
  }

  test("asks about those the account lacks, sending and removing nothing, and again at the next start", async () => {
    const { device, engine } = await asked();
    engine.queue({ feeds: [sampleFeed({ id: "x", updatedAt: 900 })] });
    engine.sendNow();
    engine.dispose();
    start(device);
    expect(last).toMatchObject({ status: "connecting", missingFeeds: 0 });
    await until(() => last?.status === "waiting");
    expect(last).toMatchObject({ joining: true, missingFeeds: 1 });
    expect(steps).toEqual([]);
    expect(device.feedIds).toEqual(["x", "y"]);
  });

  test("canceling signs out and leaves the device as it was", async () => {
    const { device, engine } = await asked();
    await engine.cancelSignIn();
    expect(steps).toEqual(["signOut"]);
    expect(device.feedIds).toEqual(["x", "y"]);
    expect(last).toMatchObject({ signedIn: false, joining: false });
    expect(localStorage.getItem("h-reader:sync-account")).toBeNull();
  });

  test("adding them merges, over the account's older removal and without another account's removals", async () => {
    localStorage.setItem("h-reader:sync-account", "alice");
    const { device, engine } = await asked((before) => {
      accountWith("bob", [], ["x"]);
      before.data.tombstones = new Map([["feed:z", 9000]]);
    });
    await engine.addLocal();
    await until(() => device.feedIds.length === 3);
    await until(() => writes().length > 0);
    expect(device.feedIds).toEqual(["x", "y", "z"]);
    await until(
      () => account?.get("users/bob/subscriptions/x")?.["deleted"] === false,
    );
    expect(account?.get("users/bob/subscriptions/z")?.["deleted"]).toBe(false);
    expect(localStorage.getItem("h-reader:sync-account")).toBe("bob");
  });

  test("removing them replaces the device's data with the account's", async () => {
    const { device, engine } = await asked();
    await engine.replaceLocal();
    await until(() => device.feedIds.length === 2);
    await until(() => last?.status === "synced");
    expect(device.feedIds).toEqual(["y", "z"]);
    expect(writes()).toEqual([]);
    expect(steps).toEqual(["tell reopen", "clear"]);
  });

  test("asks nothing when none is missing or the account has no feeds", async () => {
    accountWith("bob", ["x", "y", "z"]);
    signedInUser = userOf("bob", "google.com");
    const device = new Device(["x", "y"]);
    start(device);
    await until(() => last?.status === "synced");
    expect(device.feedIds).toEqual(["x", "y", "z"]);
    signedIn(userOf("carol", "google.com"));
    await until(() => account?.has("users/carol/subscriptions/x") === true);
    expect(last?.joining).toBe(false);
  });

  test("an account with no feeds takes the device's over its own older removals, unasked", async () => {
    accountWith("bob", [], ["x", "y"]);
    signedInUser = userOf("bob", "google.com");
    const device = new Device(["x", "y"]);
    start(device);
    await until(
      () =>
        account?.get("users/bob/subscriptions/x")?.["deleted"] === false &&
        account.get("users/bob/subscriptions/y")?.["deleted"] === false,
    );
    expect(device.feedIds).toEqual(["x", "y"]);
  });

  test.each([
    ["with feeds here", ["x"]],
    ["with none", []],
  ])(
    "removals made under a deleted account never reach the next one, %s",
    async (_case, feedIds) => {
      localStorage.setItem("h-reader:sync-account", "alice");
      signedInUser = userOf("alice", "google.com");
      await deleteAccountOf(firebaseServices(firebaseConfig), signedInUser);
      accountWith("bob", ["x", "z"]);
      signedInUser = userOf("bob", "google.com");
      const device = new Device(feedIds);
      device.data.tombstones = new Map([["feed:z", 9000]]);
      start(device);
      await until(() => last?.status === "synced");
      expect(device.data.tombstones.size).toBe(0);
      expect(device.feedIds).toEqual(["x", "z"]);
      expect(account?.get("users/bob/subscriptions/z")?.["deleted"]).toBe(
        false,
      );
    },
  );

  test("waits while the account's feeds cannot be read, asks once they can, and can be canceled", async () => {
    accountWith("bob", ["z"]);
    setReachable(false);
    signedInUser = userOf("bob", "google.com");
    const device = new Device(["x", "y"]);
    const engine = start(device);
    await until(() => last?.status === "offline");
    expect(last).toMatchObject({ joining: true, missingFeeds: 0 });
    // the failed read has begun to wait
    await new Promise((resolve) => {
      setTimeout(resolve, 20);
    });
    setReachable(true);
    await until(() => last?.status === "waiting");
    expect(last?.missingFeeds).toBe(2);
    setReachable(false);
    await engine.cancelSignIn();
    expect(steps).toEqual(["signOut"]);
    expect(device.feedIds).toEqual(["x", "y"]);
  });
});

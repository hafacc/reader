import { beforeEach, expect, mock, spyOn, test } from "bun:test";
import { FirebaseError } from "firebase/app";
// biome-ignore lint/performance/noNamespaceImport: the stand-in keeps every other export
import * as authModule from "firebase/auth";
// biome-ignore lint/performance/noNamespaceImport: the stand-in keeps every other export
import * as firestoreModule from "firebase/firestore";
import { firebaseConfig } from "../config.ts";
import type { AccountProvider } from "./accounts.ts";
import type { LocalData } from "./host.ts";

const realInitializeFirestore = firestoreModule.initializeFirestore;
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

function step(name: string, detail = ""): Promise<void> {
  steps.push(`${name} ${detail}`.trim());
  const code = failures[name];
  return code === undefined
    ? Promise.resolve()
    : Promise.reject(new FirebaseError(code, name));
}

/** A signed-in account with these sign-ins connected. */
function userWith(...providers: AccountProvider[]): authModule.User {
  const user = {
    uid: "alice",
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
  initializeAuth: (): object => ({}),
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
  signOut: (): Promise<void> => step("signOut"),
  onAuthStateChanged: (): (() => void) => () => {
    authListenersStopped += 1;
  },
}));
mock.module("firebase/firestore", () => ({
  ...firestoreModule,
  waitForPendingWrites: (): Promise<void> => Promise.resolve(),
  getDocsFromServer: async (): Promise<object> => {
    await step("empty");
    return { empty: true, docs: [] };
  },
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
  firebaseServices,
  signInWith,
  startFirebase,
} = await import("./firebase.ts");

beforeEach(() => {
  steps = [];
  failures = {};
  tooOld = false;
  tokens = 0;
});

const host = {
  local: (): LocalData => ({
    feeds: [],
    entries: [],
    settings: {},
    tombstones: new Map<string, number>(),
  }),
  apply: (): Promise<void> => Promise.resolve(),
  body: (): Promise<string> => Promise.resolve(""),
  clear: (): Promise<void> => Promise.resolve(),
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
  expect(localStorage.getItem("h-reader:sync-account")).toBeNull();
});

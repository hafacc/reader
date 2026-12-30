import { expect, test } from "bun:test";
import type { Retention } from "./sync/documents.ts";
import type { DeleteResult, Engine } from "./sync/firebase.ts";
import type { SyncHost } from "./sync/host.ts";
import { Sync, startRetryMs } from "./sync.svelte.ts";

const HOST: SyncHost = {
  local: () => ({
    feeds: [],
    entries: [],
    settings: {},
    tombstones: new Map<string, number>(),
  }),
  apply: () => Promise.resolve(),
  body: () => Promise.resolve(""),
  clear: () => Promise.resolve(),
};

function engineWith(deleteAccount: () => Promise<DeleteResult>): Engine {
  return {
    signIn: () => Promise.resolve("signed-in"),
    connect: () => Promise.resolve("connected"),
    refresh: () => Promise.resolve(),
    replaceLocal: () => Promise.resolve(),
    signOut: () => Promise.resolve(),
    deleteAccount,
    queue: () => undefined,
    fetchBody: () => Promise.resolve(""),
    setRetention: () => undefined,
    restoreBody: () => undefined,
    dispose: () => undefined,
  };
}

test("deleting the account forgets the sign-in on this device", async () => {
  localStorage.setItem("h-reader:signed-in", "1");
  const sync = new Sync(HOST);
  let deleted = 0;
  sync["engine"] = Promise.resolve(
    engineWith(() => {
      deleted += 1;
      return Promise.resolve("deleted");
    }),
  );
  await sync.deleteAccount();
  expect(deleted).toBe(1);
  expect(sync.deleteProblem).toBe("");
  expect(sync.deleting).toBe(false);
  expect(localStorage.getItem("h-reader:signed-in")).toBeNull();
});

test("a failed deletion is reported and keeps the sign-in", async () => {
  localStorage.setItem("h-reader:signed-in", "1");
  const sync = new Sync(HOST);
  sync["engine"] = Promise.resolve(
    engineWith(() => Promise.reject(new Error("offline"))),
  );
  const quiet = console.error;
  console.error = (): void => undefined;
  await sync.deleteAccount();
  console.error = quiet;
  expect(sync.deleteProblem).toBe("failed");
  expect(localStorage.getItem("h-reader:signed-in")).toBe("1");
});

test("a sign-in that fails says so, so the account pane can open", async () => {
  const sync = new Sync(HOST);
  const quiet = console.error;
  console.error = (): void => undefined;
  const needsAttention = await sync.signIn("google.com");
  console.error = quiet;
  expect(needsAttention).toBe(true);
  expect(sync.signInProblem).toBe("failed");
});

test("a blocked sign-in window says so, so the account pane can open", async () => {
  const sync = new Sync(HOST);
  sync["engine"] = Promise.resolve({
    ...engineWith(() => Promise.resolve("deleted")),
    signIn: () => Promise.resolve("blocked"),
  });
  expect(await sync.signIn("google.com")).toBe(true);
  expect(sync.signInProblem).toBe("blocked");
});

test("what the engine reports sets the account's state and is remembered", () => {
  const sync = new Sync(HOST);
  expect(sync.signedIn).toBe(false);
  sync["report"]({
    status: "syncing",
    signedIn: true,
    email: "reader@example.com",
    name: "",
    providers: ["google.com"],
    photoUrl: "",
    loadingOlder: false,
    retention: "forever",
    feedsKnown: false,
    caughtUp: false,
  });
  expect(sync.signedIn).toBe(true);
  expect(sync.status).toBe("syncing");
  expect(localStorage.getItem("h-reader:signed-in")).toBe("1");
  sync["report"]({
    status: "waiting",
    signedIn: true,
    email: "reader@example.com",
    name: "",
    providers: ["google.com"],
    photoUrl: "",
    loadingOlder: false,
    retention: "forever",
    feedsKnown: false,
    caughtUp: false,
  });
  expect(sync.status).toBe("waiting");
  sync["report"]({
    status: "off",
    signedIn: false,
    email: "",
    name: "",
    providers: [],
    photoUrl: "",
    loadingOlder: false,
    retention: "forever",
    feedsKnown: false,
    caughtUp: false,
  });
  expect(sync.signedIn).toBe(false);
  expect(localStorage.getItem("h-reader:signed-in")).toBeNull();
});

test("a retention chosen here goes to the account, and the account's comes back", async () => {
  const sync = new Sync(HOST);
  const chosen: Retention[] = [];
  sync["engine"] = Promise.resolve({
    ...engineWith(() => Promise.resolve("deleted")),
    setRetention: (retention: Retention) => {
      chosen.push(retention);
    },
  });
  await sync.setRetention(90);
  expect(chosen).toEqual([90]);
  sync["report"]({
    status: "synced",
    signedIn: true,
    email: "me@example.com",
    name: "",
    providers: ["google.com"],
    photoUrl: "",
    loadingOlder: false,
    retention: 30,
    feedsKnown: false,
    caughtUp: false,
  });
  expect(sync.retention).toBe(30);
});

test("signed out, the retention is forever and choosing one does nothing", async () => {
  const sync = new Sync(HOST);
  expect(sync.retention).toBe("forever");
  await sync.setRetention(30);
  expect(sync.retention).toBe("forever");
});

test("the account's picture is kept only over https, sized for the avatar", () => {
  const sync = new Sync(HOST);
  sync["report"]({
    status: "synced",
    signedIn: true,
    email: "reader@example.com",
    name: "",
    providers: ["google.com"],
    photoUrl: "https://lh3.googleusercontent.com/a/abc=s400-c",
    loadingOlder: false,
    retention: "forever",
    feedsKnown: false,
    caughtUp: false,
  });
  expect(sync.photo).toBe("https://lh3.googleusercontent.com/a/abc=s96-c");
  sync["report"]({
    status: "synced",
    signedIn: true,
    email: "reader@example.com",
    name: "",
    providers: ["google.com"],
    photoUrl: "http://lh3.googleusercontent.com/a/abc",
    loadingOlder: false,
    retention: "forever",
    feedsKnown: false,
    caughtUp: false,
  });
  expect(sync.photo).toBe("");
});

test("a failed start is tried again after a wait that doubles, up to five minutes", () => {
  expect(startRetryMs(0)).toBe(5000);
  expect(startRetryMs(1)).toBe(10_000);
  expect(startRetryMs(3)).toBe(40_000);
  expect(startRetryMs(20)).toBe(300_000);
});

test("an Apple account with no email or name counts as signed in", () => {
  const sync = new Sync(HOST);
  sync["report"]({
    status: "synced",
    signedIn: true,
    email: "",
    name: "",
    providers: ["apple.com"],
    photoUrl: "",
    loadingOlder: false,
    retention: "forever",
    feedsKnown: true,
    caughtUp: true,
  });
  expect(sync.signedIn).toBe(true);
  expect(sync.accountLabel).toBe("");
  expect(sync.providers).toEqual(["apple.com"]);
  expect(localStorage.getItem("h-reader:signed-in")).toBe("1");
  localStorage.clear();
});

test("a closed sign-in is no problem, and one whose email is taken says so", async () => {
  const sync = new Sync(HOST);
  const engine = engineWith(() => Promise.resolve("deleted"));
  sync["engine"] = Promise.resolve({
    ...engine,
    signIn: () => Promise.resolve("closed"),
  });
  expect(await sync.signIn("apple.com")).toBe(false);
  sync["engine"] = Promise.resolve({
    ...engine,
    signIn: () => Promise.resolve("email-in-use"),
  });
  expect(await sync.signIn("google.com")).toBe(true);
  expect(sync.signInProblem).toBe("email-in-use");
});

test("a sign-in of another account is not connected, which is said until the account opens again", async () => {
  const sync = new Sync(HOST);
  sync["engine"] = Promise.resolve({
    ...engineWith(() => Promise.resolve("deleted")),
    connect: () => Promise.resolve("in-use"),
  });
  await sync.connect("apple.com");
  expect(sync.connectProblem).toBe("in-use");
  expect(sync.connecting).toBe(false);
  await sync.refreshAccount();
  expect(sync.connectProblem).toBe("");
});

test("closing the window that confirms deleting keeps the account, with nothing to report", async () => {
  localStorage.setItem("h-reader:signed-in", "1");
  const sync = new Sync(HOST);
  sync["engine"] = Promise.resolve(engineWith(() => Promise.resolve("closed")));
  await sync.deleteAccount();
  expect(sync.deleteProblem).toBe("");
  expect(sync.deleting).toBe(false);
  expect(localStorage.getItem("h-reader:signed-in")).toBe("1");
});

test("a deletion Apple was not told of still ends the sign-in, and is said", async () => {
  localStorage.setItem("h-reader:signed-in", "1");
  const sync = new Sync(HOST);
  sync["engine"] = Promise.resolve(
    engineWith(() => Promise.resolve("apple-listed")),
  );
  await sync.deleteAccount();
  expect(sync.appleListed).toBe(true);
  expect(sync.deleteProblem).toBe("");
  expect(localStorage.getItem("h-reader:signed-in")).toBeNull();
});

test("connecting a sign-in whose email is another account's is told apart from one in use", async () => {
  const sync = new Sync(HOST);
  sync["engine"] = Promise.resolve({
    ...engineWith(() => Promise.resolve("deleted")),
    connect: () => Promise.resolve("email-in-use"),
  });
  await sync.connect("google.com");
  expect(sync.connectProblem).toBe("email-in-use");
});

test("a failed deletion stays said once signed out, without Apple's notice, until the next sign-in", async () => {
  const sync = new Sync(HOST);
  sync["engine"] = Promise.resolve(
    engineWith(() => Promise.reject(new Error("network"))),
  );
  const quiet = console.error;
  console.error = (): void => undefined;
  await sync.deleteAccount();
  console.error = quiet;
  sync["report"]({
    status: "off",
    signedIn: false,
    email: "",
    name: "",
    providers: [],
    photoUrl: "",
    loadingOlder: false,
    retention: "forever",
    feedsKnown: false,
    caughtUp: false,
  });
  expect(sync.deleteProblem).toBe("failed");
  expect(sync.appleListed).toBe(false);
  await sync.signIn("google.com");
  expect(sync.deleteProblem).toBe("");
});

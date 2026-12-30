import { type FirebaseSettings, firebaseConfig } from "./config.ts";
import { copy } from "./copy.ts";
import { accountPhoto } from "./photo.ts";
import { rememberSignedIn, wasSignedIn } from "./signed-in.ts";
import type { AccountProvider } from "./sync/accounts.ts";
import { clearingStep } from "./sync/clearing.ts";
import type { Retention } from "./sync/documents.ts";
import { errorSummary } from "./sync/errors.ts";
import type { Engine } from "./sync/firebase.ts";
import type {
  LocalChange,
  SyncHost,
  SyncReport,
  SyncStatus,
} from "./sync/host.ts";

/** First wait before a failed start is tried again; it doubles with each failure. */
const START_RETRY_MS = 5000;
/** Longest wait between tries of a failed start. */
const START_RETRY_LIMIT_MS = 5 * 60 * 1000;

/** How long to wait before trying a failed start again, after `failures` in a row. */
export function startRetryMs(failures: number): number {
  return Math.min(START_RETRY_MS * 2 ** failures, START_RETRY_LIMIT_MS);
}

/** Why a sign-in did not happen; "email-in-use" when its email belongs to an account that signs in another way. */
export type SignInProblem = "" | "failed" | "blocked" | "email-in-use";

/** Why a sign-in was not connected; "in-use" when it belongs to another account, "email-in-use" when its email does. */
export type ConnectProblem =
  | ""
  | "failed"
  | "blocked"
  | "in-use"
  | "email-in-use";

/** Engines this module started, stopped when it is replaced by a hot reload in development. */
const liveEngines = new Set<Engine>();
import.meta.hot?.dispose(() => {
  for (const engine of liveEngines) {
    engine.dispose();
  }
  liveEngines.clear();
});

/**
 * Optional sign-in with Google or Apple, and Firestore sync.
 *
 * Firebase is loaded only when someone heads for sign-in (`preload`), signs
 * in, or comes back on a later visit after they did, so signed-out use never
 * downloads it.
 */
export class Sync {
  /** How sync is doing. */
  status = $state<SyncStatus>("off");
  /** Whether an account is signed in; its email can be empty even so. */
  hasAccount = $state(false);
  /** Whether the account is not synced yet, until its feeds are known and the person has said what becomes of the device's (`missingFeeds`). */
  joining = $state(false);
  /** How many of the device's feeds the account lacks, while the person is asked about them; else 0. */
  missingFeeds = $state(0);
  /** Whether a press on Sign out is waiting for changes to reach the account. */
  signingOut = $state(false);
  /** Whether signing out would lose changes, which the person is asked about. */
  unsent = $state(false);
  /** The signed-in account's email; empty when signed out, or when the sign-in gave none. */
  email = $state("");
  /** The signed-in account's name; empty when it gave none. */
  name = $state("");
  /** The sign-ins connected to the account; empty when signed out. */
  providers = $state<readonly AccountProvider[]>([]);
  /** The signed-in account's picture, https only and sized for the avatar; empty when none. */
  photo = $state("");
  /** Whether entries older than the last 90 days are still loading. */
  loadingOlder = $state(false);
  /** Why the last sign-in did not happen; empty when it did, or was closed. */
  signInProblem = $state<SignInProblem>("");
  /** Whether another sign-in is being connected. */
  connecting = $state(false);
  /** Why the last sign-in was not connected; empty when it was, or was closed. */
  connectProblem = $state<ConnectProblem>("");
  /** Whether the account is being deleted. */
  deleting = $state(false);
  /**
   * Why the last attempt to delete the account changed nothing or stopped;
   * empty when it worked, or was closed. "failed" while signed out means the
   * account's data is gone but the account itself is not.
   */
  deleteProblem = $state<"" | "failed" | "blocked">("");
  /** Whether the account was deleted while Apple kept listing the app, which the person can remove. */
  appleListed = $state(false);
  /** How long the signed-in account keeps entries. */
  retention = $state<Retention>("forever");
  /** Whether the signed-in account's feeds have arrived from the server since signing in. */
  feedsKnown = $state(false);
  /** Whether what the signed-in account had when sync began is stored here, all but entries older than the recent window. */
  caughtUp = $state(false);
  /**
   * Whether the person waits for the account's data, which holds the loading
   * screen until it has arrived: from opening and from signing in or
   * answering about this device's feeds, until the reader lets them in.
   */
  awaited = $state(true);

  private readonly host: SyncHost;
  private readonly settings: FirebaseSettings;
  private engine: Promise<Engine> | undefined;
  private firebase: Promise<typeof import("./sync/firebase.ts")> | undefined;
  private buffered: LocalChange[] = [];
  private signingIn = false;
  /** Failed starts in a row, for the wait before the next try. */
  private failedStarts = 0;
  private startTimer: ReturnType<typeof setTimeout> | undefined;

  constructor(host: SyncHost) {
    this.host = host;
    this.settings = firebaseConfig;
  }

  /** Whether an account is signed in. */
  get signedIn(): boolean {
    return this.hasAccount || this.status === "connecting";
  }

  /** What names the account: its email, else its name; empty when Apple gave neither. */
  get accountLabel(): string {
    return this.email || this.name;
  }

  /** Words for the current status. */
  get statusText(): string {
    const words: Record<SyncStatus, string> = {
      off: copy.syncSignIn,
      connecting: copy.syncConnecting,
      syncing: copy.syncSyncing,
      synced: copy.syncSynced,
      offline: copy.syncOffline,
      error: copy.syncError,
      waiting: copy.syncWaiting,
    };
    return words[this.status];
  }

  /** Reconnect an account signed in on an earlier visit, or finish a sign-out cut short then; does nothing otherwise. */
  resume(): void {
    if (wasSignedIn()) {
      // a failed start is logged where it sets the error status
      this.load().catch(() => undefined);
    } else if (clearingStep() !== "") {
      this.loadFirebase()
        .then(({ finishSignOut }) => finishSignOut(this.settings))
        .catch((error: unknown) => {
          console.debug("Reader sync: sign-out not finished", error);
        });
    }
  }

  /**
   * Download Firebase ahead of a sign-in, as when the account opens, so the
   * sign-in window opens straight from the click instead of after the
   * download, which browsers may then block.
   */
  preload(): void {
    this.loadFirebase().catch((error: unknown) => {
      console.debug("Reader sync: preload failed", error);
    });
  }

  /** Sign in with a provider and start syncing; whether there is a problem to show. */
  async signIn(provider: AccountProvider): Promise<boolean> {
    this.signInProblem = "";
    this.connectProblem = "";
    this.deleteProblem = "";
    this.appleListed = false;
    this.signingIn = true;
    try {
      const engine = await this.load();
      const result = await engine.signIn(provider);
      if (result === "blocked" || result === "email-in-use") {
        this.signInProblem = result;
      } else {
        this.awaited = true;
      }
    } catch (error) {
      console.error("Reader sign-in failed:", error);
      this.signInProblem = "failed";
    } finally {
      this.signingIn = false;
      rememberSignedIn(this.hasAccount);
    }
    return this.signInProblem !== "";
  }

  /** Connect another sign-in to the signed-in account, so either one opens it. */
  async connect(provider: AccountProvider): Promise<void> {
    this.connectProblem = "";
    this.connecting = true;
    try {
      const engine = await this.engine;
      const result = await engine?.connect(provider);
      if (
        result === "blocked" ||
        result === "in-use" ||
        result === "email-in-use"
      ) {
        this.connectProblem = result;
      }
    } catch (error) {
      console.error("Reader could not connect a sign-in:", error);
      this.connectProblem = "failed";
    } finally {
      this.connecting = false;
    }
  }

  /** Read which sign-ins the account has, as when it opens: another device may have connected one. */
  async refreshAccount(): Promise<void> {
    this.connectProblem = "";
    try {
      const engine = await this.engine;
      await engine?.refresh();
    } catch (error) {
      console.debug(
        "Reader sync: could not read the account again",
        errorSummary(error),
      );
    }
  }

  /** Asked about feeds the account lacks: add them, and everything else on this device, to it. */
  async addLocal(): Promise<void> {
    const engine = await this.engine;
    this.awaited = true;
    await engine?.addLocal();
  }

  /** Asked about feeds the account lacks: replace this device's data with the account's. */
  async replaceLocal(): Promise<void> {
    const engine = await this.engine;
    this.awaited = true;
    await engine?.replaceLocal();
  }

  /** Before this device's feeds have joined the account: sign out, with everything on the device as it was. */
  async cancelSignIn(): Promise<void> {
    const engine = await this.engine;
    await engine?.cancelSignIn();
  }

  /**
   * Delete the signed-in account and everything stored under it, then sign
   * out; everything on this device stays. Closing the sign-in that confirms it
   * changes nothing.
   */
  async deleteAccount(): Promise<void> {
    this.deleting = true;
    this.deleteProblem = "";
    this.appleListed = false;
    try {
      const engine = await this.engine;
      const result = await engine?.deleteAccount();
      if (result === "blocked") {
        this.deleteProblem = "blocked";
      } else if (result !== "closed") {
        this.appleListed = result === "apple-listed";
        rememberSignedIn(false);
      }
    } catch (error) {
      console.error("Reader could not delete the account:", error);
      this.deleteProblem = "failed";
    } finally {
      this.deleting = false;
    }
  }

  /**
   * Sign out and clear this device, once everything on it has reached the
   * account. When it has not in time, nothing changes and `unsent` asks, unless
   * the person has said to sign out `anyway`.
   */
  async signOut(anyway = false): Promise<void> {
    if (!this.signingOut) {
      this.signingOut = true;
      try {
        const engine = await this.engine;
        this.unsent = (await engine?.signOut(anyway)) === "unsent";
      } finally {
        this.signingOut = false;
      }
    }
  }

  /** Asked about changes signing out would lose: stay signed in, which never stopped. */
  staySignedIn(): void {
    this.unsent = false;
  }

  /** Send what waits for the account now, as when another tab is about to sign out. */
  sendNow(): void {
    this.engine?.then((engine) => engine.sendNow()).catch(() => undefined);
  }

  /** Stop syncing in this tab, which is about to open again. */
  dispose(): void {
    clearTimeout(this.startTimer);
    this.engine?.then((engine) => engine.dispose()).catch(() => undefined);
  }

  /** Choose how long the signed-in account keeps entries; ignored when signed out. */
  async setRetention(retention: Retention): Promise<void> {
    const engine = await this.engine;
    engine?.setRetention(retention);
  }

  /** Upload a body this device holds if the account no longer has it, as after it expired there; ignored when signed out. */
  restoreBody(hash: string, text: string): void {
    this.engine
      ?.then((engine) => engine.restoreBody(hash, text))
      .catch(() => undefined);
  }

  /** Send local changes when signed in; ignored otherwise. */
  queue(change: LocalChange): void {
    if (this.engine === undefined) {
      if (wasSignedIn()) {
        this.buffered.push(change);
      }
    } else {
      this.engine.then((engine) => engine.queue(change)).catch(() => undefined);
    }
  }

  /** Download an article body shared under a hash; empty when not signed in, not found or sync failed to start. */
  async fetchBody(hash: string): Promise<string> {
    let body = "";
    if (this.engine !== undefined && hash !== "") {
      try {
        const engine = await this.engine;
        body = await engine.fetchBody(hash);
      } catch {
        body = "";
      }
    }
    return body;
  }

  private load(): Promise<Engine> {
    if (this.engine === undefined) {
      this.status = "connecting";
      this.engine = this.start(this.settings);
    }
    return this.engine;
  }

  /** Download Firebase once; a failed download can be tried again. */
  private loadFirebase(): Promise<typeof import("./sync/firebase.ts")> {
    if (this.firebase === undefined) {
      const loading = import("./sync/firebase.ts");
      this.firebase = loading;
      loading.catch(() => {
        if (this.firebase === loading) {
          this.firebase = undefined;
        }
      });
    }
    return this.firebase;
  }

  /** Load Firebase and start the engine; a failed load, as offline or after a deploy, can be tried again. */
  private start(settings: FirebaseSettings): Promise<Engine> {
    const loading = this.loadFirebase().then(async (firebase) => {
      await firebase.finishSignOut(settings);
      const engine = firebase.startFirebase(settings, this.host, (update) =>
        this.report(update),
      );
      liveEngines.add(engine);
      this.failedStarts = 0;
      for (const change of this.buffered) {
        engine.queue(change);
      }
      this.buffered = [];
      return engine;
    });
    loading.catch((error: unknown) => {
      if (this.engine === loading) {
        console.error("Reader sync could not start:", errorSummary(error));
        this.engine = undefined;
        this.status = "error";
        // try again after a wait that grows, or as soon as the browser is back online
        clearTimeout(this.startTimer);
        this.startTimer = setTimeout(
          () => this.resume(),
          startRetryMs(this.failedStarts),
        );
        this.failedStarts += 1;
        globalThis.addEventListener(
          "online",
          () => {
            clearTimeout(this.startTimer);
            this.resume();
          },
          { once: true },
        );
      }
    });
    return loading;
  }

  private report(update: SyncReport): void {
    this.status = update.status;
    this.hasAccount = update.signedIn;
    this.joining = update.joining;
    this.missingFeeds = update.missingFeeds;
    this.email = update.email;
    this.name = update.name;
    this.providers = update.providers;
    this.photo = accountPhoto(update.photoUrl);
    this.loadingOlder = update.loadingOlder;
    this.retention = update.retention;
    this.feedsKnown = update.feedsKnown;
    this.caughtUp = update.caughtUp;
    if (update.signedIn) {
      rememberSignedIn(true);
    } else {
      this.unsent = false;
      if (update.status === "off" && !this.signingIn) {
        rememberSignedIn(false);
      }
    }
  }
}

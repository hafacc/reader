import type { Entry, Feed, SavedSettings } from "../types.ts";
import type { AccountProvider } from "./accounts.ts";
import type { Retention } from "./documents.ts";

/** How sync is doing, for the status shown in the app. */
export type SyncStatus =
  | "off"
  | "connecting"
  | "syncing"
  | "synced"
  | "offline"
  | "error"
  // the device has feeds the account just signed in to lacks; waits for the person to choose
  | "waiting";

/** What the sync engine tells the app about itself. */
export interface SyncReport {
  status: SyncStatus;
  /** Whether an account is signed in; its email can be empty even so. */
  signedIn: boolean;
  /**
   * Whether an account is signed in but not syncing yet, because the device
   * has feeds it may lack: its feeds are being read, or the person is asked.
   */
  joining: boolean;
  /** How many of the device's feeds the account lacks, while the person is asked about them; else 0. */
  missingFeeds: number;
  /** The signed-in account's email; empty when signed out, or when the sign-in gave none. */
  email: string;
  /** The signed-in account's name; empty when it gave none. */
  name: string;
  /** The sign-ins connected to the account; empty when signed out. */
  providers: readonly AccountProvider[];
  /** The signed-in account's picture as the sign-in gives it; empty when none. */
  photoUrl: string;
  /** Whether entries older than the recent window are still being loaded. */
  loadingOlder: boolean;
  /** How long the account keeps entries. */
  retention: Retention;
  /** Whether the account's feeds have come from the server since signing in; false when signed out. */
  feedsKnown: boolean;
  /** Whether what the account had when this session began is stored here, all but entries older than the recent window; false when signed out. */
  caughtUp: boolean;
}

/** Everything stored on this device, as sync reads it. */
export interface LocalData {
  /** Subscribed feeds. */
  feeds: readonly Feed[];
  /** Stored articles. */
  entries: readonly Entry[];
  /** View settings by view key. */
  settings: Readonly<Record<string, SavedSettings>>;
  /** Removal times, by tombstone key (`feed:{id}` or `settings:{viewKey}`). */
  tombstones: ReadonlyMap<string, number>;
}

/** Changes from the account for the app to store; none of them are sent back. */
export interface RemoteChange {
  /** Feeds to add or update, with this device's own fields kept. */
  feeds: Feed[];
  /** Feeds unsubscribed elsewhere, with when; their entries are dropped. */
  removedFeeds: Map<string, number>;
  /** Entries to add, or to update in place. */
  entries: Entry[];
  /** View settings to save, by view key. */
  settings: Map<string, SavedSettings>;
  /** View settings removed elsewhere, with when. */
  removedSettings: Map<string, number>;
}

/** Changes made on this device for sync to send. */
export interface LocalChange {
  /** Feeds added or edited. */
  feeds?: readonly Feed[];
  /** Feeds unsubscribed, with when. */
  removedFeeds?: ReadonlyMap<string, number>;
  /** Entries whose read or starred mark changed. */
  entries?: readonly Entry[];
  /** Entries this device just found; uploaded unless the account has them. */
  added?: readonly Entry[];
  /** View settings saved, by view key. */
  settings?: ReadonlyMap<string, SavedSettings>;
  /** View settings removed, with when. */
  removedSettings?: ReadonlyMap<string, number>;
}

/** What the sync engine needs from the app. */
export interface SyncHost {
  /** What is stored on this device now. */
  local: () => LocalData;
  /** Store changes from the account, here and in the local database. */
  apply: (change: RemoteChange) => Promise<void>;
  /** An entry's stored body; empty when there is none. */
  body: (entryId: string) => Promise<string>;
  /** Remove everything stored on this device, at sign-out or before the account's data comes in instead. */
  clear: () => Promise<void>;
  /** Forget what was removed here, so removals made under one account are not sent to another. */
  forgetRemovals: () => Promise<void>;
  /** Mark these feeds as changed now, so an older removal in the account does not win over them. */
  renewFeeds: (ids: readonly string[]) => Promise<void>;
  /**
   * Tell the reader's other open tabs to send their changes now, or to stop
   * at once and open again, as when what is stored is about to be cleared.
   */
  tellTabs: (news: "send" | "reopen") => void;
}

/** A change with nothing in it. */
export function emptyChange(): RemoteChange {
  return {
    feeds: [],
    removedFeeds: new Map(),
    entries: [],
    settings: new Map(),
    removedSettings: new Map(),
  };
}

/** Whether a change has anything to store. */
export function hasChanges(change: RemoteChange): boolean {
  return (
    change.feeds.length > 0 ||
    change.removedFeeds.size > 0 ||
    change.entries.length > 0 ||
    change.settings.size > 0 ||
    change.removedSettings.size > 0
  );
}

import type { AccountDocument } from "./documents.ts";
import type { PageCursor } from "./paging.ts";

/** A pass setting the expiry of the account's entries to a retention, in document id order. */
export interface Restamp {
  /** The retention being applied, in days; 0 for forever. */
  retentionDays: number;
  /** When that retention was chosen, which tells it from the same one chosen again later; 0 in a pass saved before this was kept. */
  chosenAt: number;
  /** Id of the last entry done; empty before the first page. */
  after: string;
}

/** What sync remembers on this device for one account. */
export interface SyncState {
  /** Newest server write time the entry listener has seen, in milliseconds. */
  cursor: number;
  /** Whether the first pass over the account's entries has finished. */
  merged: boolean;
  /** Where that pass stopped; undefined before its first page. */
  page: PageCursor | undefined;
  /** Ids of entries found here that still have to be uploaded. */
  pending: string[];
  /** Ids of entries whose body still has to be uploaded, unless the account has it. */
  bodies: string[];
  /** The account's retention as last known here. */
  account: AccountDocument;
  /** An unfinished pass applying a retention this device chose; undefined when none. */
  restamp: Restamp | undefined;
}

/** The state before an account's first sync on this device. */
export function freshState(): SyncState {
  return {
    cursor: 0,
    merged: false,
    page: undefined,
    pending: [],
    bodies: [],
    account: { retentionDays: 0, updatedAt: 0, stampedDays: 0 },
    restamp: undefined,
  };
}

/**
 * What stays saved when an account's sign-in ends by itself, with the data
 * still on the device: an unfinished retention pass, which must still finish
 * or entries keep an expiry the account no longer wants, and the bodies still
 * to upload, which the next first pass would not find missing.
 */
export function stateAfterStop(state: SyncState): SyncState | undefined {
  return state.restamp === undefined && state.bodies.length === 0
    ? undefined
    : {
        ...freshState(),
        account: state.account,
        restamp: state.restamp,
        bodies: state.bodies,
      };
}

/**
 * The entries still to upload to save, whole or their bodies: those saved now,
 * which another tab may have changed, with what this tab added and removed
 * since it last saved.
 */
export function pendingToSave(
  saved: readonly string[],
  before: readonly string[],
  now: readonly string[],
): string[] {
  const kept = new Set(now);
  const removed = new Set(before.filter((id) => !kept.has(id)));
  return [
    ...new Set([
      ...saved.filter((id) => !removed.has(id)),
      ...new Set(now).difference(new Set(before)),
    ]),
  ];
}

/** Browser storage key of an account's sync state. */
export function stateKey(uid: string): string {
  return `h-reader:sync:${uid}`;
}

/** Forget every account's sync state on this device, as when its data is gone, so each account syncs again from the start. */
export function forgetAllStates(): void {
  try {
    const keys = Array.from({ length: localStorage.length }, (_slot, index) =>
      localStorage.key(index),
    );
    for (const key of keys) {
      if (key?.startsWith(stateKey("")) === true) {
        localStorage.removeItem(key);
      }
    }
  } catch {
    // storage can be blocked; nothing was saved then
  }
}

function readPage(value: unknown): PageCursor | undefined {
  let page: PageCursor | undefined;
  if (
    typeof value === "object" &&
    value !== null &&
    "published" in value &&
    "id" in value &&
    typeof value.published === "number" &&
    typeof value.id === "string"
  ) {
    page = { published: value.published, id: value.id };
  }
  return page;
}

function readAccount(value: unknown): AccountDocument | undefined {
  let account: AccountDocument | undefined;
  if (
    typeof value === "object" &&
    value !== null &&
    "retentionDays" in value &&
    "updatedAt" in value &&
    typeof value.retentionDays === "number" &&
    typeof value.updatedAt === "number"
  ) {
    account = {
      retentionDays: value.retentionDays,
      updatedAt: value.updatedAt,
      stampedDays:
        "stampedDays" in value && typeof value.stampedDays === "number"
          ? value.stampedDays
          : 0,
    };
  }
  return account;
}

function readRestamp(value: unknown): Restamp | undefined {
  let restamp: Restamp | undefined;
  if (
    typeof value === "object" &&
    value !== null &&
    "retentionDays" in value &&
    "after" in value &&
    typeof value.retentionDays === "number" &&
    typeof value.after === "string"
  ) {
    restamp = {
      retentionDays: value.retentionDays,
      chosenAt:
        "chosenAt" in value && typeof value.chosenAt === "number"
          ? value.chosenAt
          : 0,
      after: value.after,
    };
  }
  return restamp;
}

/** Read the saved retention and any unfinished pass applying one into `state`. */
function readRetention(value: object, state: SyncState): void {
  if ("account" in value) {
    state.account = readAccount(value.account) ?? state.account;
  }
  if ("restamp" in value) {
    state.restamp = readRestamp(value.restamp);
  }
}

function readIds(value: unknown): string[] {
  return Array.isArray(value)
    ? value.filter((item): item is string => typeof item === "string")
    : [];
}

/** Read the saved lists of what is still to upload into `state`. */
function readUploads(value: object, state: SyncState): void {
  if ("pending" in value) {
    state.pending = readIds(value.pending);
  }
  if ("bodies" in value) {
    state.bodies = readIds(value.bodies);
  }
}

/** Read saved state; anything unreadable starts over. */
export function parseState(raw: string | null): SyncState {
  const state = freshState();
  try {
    const value: unknown = raw === null ? undefined : JSON.parse(raw);
    if (typeof value === "object" && value !== null) {
      if ("cursor" in value && typeof value.cursor === "number") {
        state.cursor = value.cursor;
      }
      if ("merged" in value && typeof value.merged === "boolean") {
        state.merged = value.merged;
      }
      if ("page" in value) {
        state.page = readPage(value.page);
      }
      readRetention(value, state);
      readUploads(value, state);
    }
  } catch {
    return freshState();
  }
  return state;
}

/** When the entry listener starts: the cursor less an overlap for clock skew; 0 for no cursor. */
export function listenFrom(cursor: number, overlap: number): number {
  return cursor > 0 ? Math.max(0, cursor - overlap) : 0;
}

/** Browser storage key of the account this device last synced with. */
export const ACCOUNT_KEY = "h-reader:sync-account";

/**
 * Whether the account's feeds must be read before syncing with it, to ask
 * about any the device has and it lacks: the device has feeds and did not
 * sync with this account last.
 */
export function mustCompare(
  lastUid: string,
  uid: string,
  hasFeeds: boolean,
): boolean {
  return lastUid !== uid && hasFeeds;
}

/**
 * The feeds the person is asked about: those on the device that the account
 * lacks. None when the account follows no feeds, which takes the device's
 * without asking.
 */
export function missingFeeds(
  local: readonly { id: string }[],
  inAccount: ReadonlySet<string>,
): string[] {
  return inAccount.size === 0
    ? []
    : local.map(({ id }) => id).filter((id) => !inAccount.has(id));
}

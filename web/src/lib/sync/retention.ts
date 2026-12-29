import {
  type AccountDocument,
  accountWinner,
  type EntryDocument,
  needsRestamp,
  restampedExpiry,
  retentionFromDays,
} from "./documents.ts";
import { BATCH_LIMIT } from "./paging.ts";
import type { Restamp, SyncState } from "./state.ts";

/** An account entry as a pass applying the retention reads it. */
export interface ExpiryRow {
  /** Entry id. */
  id: string;
  /** What its expiry follows from; undefined when it cannot be read. */
  document: Pick<EntryDocument, "addedAt" | "starred"> | undefined;
  /** Its stored expiry, in milliseconds; undefined for none. */
  expireAt: number | undefined;
}

/** What a pass does to the account; tests use a stand-in. */
export interface RetentionAccount {
  /** The page of entries after an id, in id order, read from the server. */
  page: (after: string) => Promise<ExpiryRow[]>;
  /**
   * Set or clear (`null`) the expiry of these entries and, once `finished`,
   * record that all carry this choice's retention; nothing is written, and it
   * says false, when the account's choice on the server is another by then.
   */
  stamp: (
    choice: AccountDocument,
    changes: readonly [id: string, expireAt: number | null][],
    finished: boolean,
  ) => Promise<boolean>;
  /** Send this device's choice. */
  write: (account: AccountDocument) => void;
}

/** What the session does for a pass. */
export interface RetentionHooks {
  /** Keep the changed state on this device. */
  save: () => void;
  /** Tell the app something changed. */
  status: () => void;
  /** Run a task until it succeeds, or sync stops. */
  retrying: (task: () => Promise<void>) => Promise<unknown>;
  /** Whether sync has stopped. */
  stopped: () => boolean;
}

/**
 * The pass due under an account's choice: the one under way if that choice is
 * its own, one from the start in place of another choice's, whose pages may
 * carry the wrong expiry, or when the entries were last stamped with another
 * retention, as when the device that chose it stopped before finishing.
 */
export function dueRestamp(
  pass: Restamp | undefined,
  account: AccountDocument,
): Restamp | undefined {
  const own =
    pass?.retentionDays === account.retentionDays &&
    pass.chosenAt === account.updatedAt;
  let due: Restamp | undefined;
  if (own) {
    due = pass;
  } else if (pass !== undefined || needsRestamp(account)) {
    due = {
      retentionDays: account.retentionDays,
      chosenAt: account.updatedAt,
      after: "",
    };
  }
  return due;
}

/**
 * Keeps the account's retention and applies it to the entries already there.
 * A pass runs only for the choice the server has: it waits for the server's
 * answer when sync starts and after each choice made here, and each page is
 * written only while that is still the choice.
 */
export class RetentionPass {
  /** Whether a pass is running. */
  running: boolean;
  /** Whether the choice here is the one the server has. */
  private confirmed: boolean;
  private readonly state: SyncState;
  private readonly account: RetentionAccount;
  private readonly hooks: RetentionHooks;

  constructor(
    state: SyncState,
    account: RetentionAccount,
    hooks: RetentionHooks,
  ) {
    this.state = state;
    this.account = account;
    this.hooks = hooks;
    this.running = false;
    this.confirmed = false;
  }

  /** Choose how many days the account keeps entries, 0 for forever; the pass starts once the server has the choice. */
  choose(days: number, now: number): void {
    const before = this.state.account.retentionDays;
    if (days !== before && !this.hooks.stopped()) {
      // stamped with the choice before, so should this device stop, another sees the pass is still due
      const account = {
        retentionDays: days,
        updatedAt: now,
        stampedDays: before,
      };
      this.state.account = account;
      this.state.restamp = dueRestamp(undefined, account);
      this.confirmed = false;
      this.hooks.save();
      this.account.write(account);
      this.hooks.status();
    }
  }

  /** Take up the account's choice when it is newer, or send this device's; `fromServer` when it is not only this device's saved copy. */
  heard(remote: AccountDocument | undefined, fromServer: boolean): void {
    const mine = accountWinner(this.state.account, remote) === "local";
    if (mine) {
      this.account.write(this.state.account);
    } else if (remote !== undefined) {
      // the same choice may carry a newer record of what was stamped
      this.state.account = remote;
    }
    this.confirmed = fromServer && !mine;
    this.state.restamp = dueRestamp(this.state.restamp, this.state.account);
    this.hooks.save();
    this.hooks.status();
    this.resume();
  }

  private get ready(): boolean {
    return (
      this.confirmed &&
      this.state.restamp !== undefined &&
      !this.hooks.stopped()
    );
  }

  private resume(): void {
    if (this.ready && !this.running) {
      this.running = true;
      this.hooks.status();
      this.hooks
        .retrying(() => this.run())
        .catch(() => undefined)
        .finally(() => {
          this.running = false;
          this.hooks.status();
          this.resume();
        });
    }
  }

  /** Stamp a page at a time in id order, from where the pass stopped. Each entry is read once; only those that change are written. */
  private async run(): Promise<void> {
    while (this.ready && this.state.restamp !== undefined) {
      const { account, restamp } = this.state;
      // biome-ignore lint/performance/noAwaitInLoops: one page at a time, each picking up where the last stopped
      const rows = await this.account.page(restamp.after);
      const retention = retentionFromDays(restamp.retentionDays);
      const changes = rows.flatMap(({ id, document, expireAt }) => {
        const change =
          document && restampedExpiry(document, expireAt, retention);
        return change === undefined
          ? []
          : [[id, change] satisfies [string, number | null]];
      });
      const last = rows.at(-1);
      const finished = last === undefined || rows.length < BATCH_LIMIT;
      const stamped = await this.account.stamp(account, changes, finished);
      // another choice heard meanwhile has started its own pass
      if (this.state.restamp === restamp) {
        if (!stamped) {
          // the server's choice is on its way here, and starts the pass again
          this.confirmed = false;
        } else if (finished) {
          this.state.restamp = undefined;
          this.state.account = {
            ...this.state.account,
            stampedDays: restamp.retentionDays,
          };
        } else {
          this.state.restamp = { ...restamp, after: last.id };
        }
        this.hooks.save();
      }
    }
  }
}

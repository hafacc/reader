import { expect, test } from "bun:test";
import type { AccountDocument } from "./documents.ts";
import { BATCH_LIMIT } from "./paging.ts";
import { dueRestamp, type ExpiryRow, RetentionPass } from "./retention.ts";
import { freshState, type SyncState } from "./state.ts";

const DAY = 24 * 60 * 60 * 1000;
/** More than one page, so a pass can stop partway. */
const ENTRIES = BATCH_LIMIT + 10;

/** An account on the server, whose changes reach a device only when told. */
class FakeAccount {
  document: AccountDocument | undefined;
  readonly expiries = new Map<string, number | undefined>(
    Array.from({ length: ENTRIES }, (_slot, index) => [
      `e${String(index).padStart(4, "0")}`,
      undefined,
    ]),
  );
  /** Runs between a page being read and written. */
  onPageRead: (() => void) | undefined;
  pages = 0;

  page(after: string): Promise<ExpiryRow[]> {
    this.pages += 1;
    const rows = [...this.expiries]
      .filter(([id]) => id > after)
      .slice(0, BATCH_LIMIT)
      .map(([id, expireAt]) => ({
        id,
        document: { addedAt: DAY, starred: false },
        expireAt,
      }));
    this.onPageRead?.();
    return Promise.resolve(rows);
  }

  stamp(
    choice: AccountDocument,
    changes: readonly [string, number | null][],
    finished: boolean,
  ): Promise<boolean> {
    const same =
      this.document?.retentionDays === choice.retentionDays &&
      this.document.updatedAt === choice.updatedAt;
    if (same && this.document) {
      for (const [id, expireAt] of changes) {
        this.expiries.set(id, expireAt ?? undefined);
      }
      if (finished) {
        this.document = { ...this.document, stampedDays: choice.retentionDays };
      }
    }
    return Promise.resolve(same);
  }

  /** The distinct expiries of the entries. */
  get stamps(): Set<number | undefined> {
    return new Set(this.expiries.values());
  }
}

function device(
  account: FakeAccount,
  state: SyncState = freshState(),
): { state: SyncState; pass: RetentionPass; stop: () => void } {
  let stopped = false;
  const pass = new RetentionPass(
    state,
    {
      page: (after): Promise<ExpiryRow[]> => account.page(after),
      stamp: (...args): Promise<boolean> => account.stamp(...args),
      write: (document): void => {
        account.document = document;
      },
    },
    {
      save: (): void => undefined,
      status: (): void => undefined,
      retrying: (task): Promise<void> => task(),
      stopped: (): boolean => stopped,
    },
  );
  return {
    state,
    pass,
    stop: (): void => {
      stopped = true;
    },
  };
}

function settled(): Promise<void> {
  return new Promise((resolve) => {
    setTimeout(resolve, 5);
  });
}

test("a pass saved for a choice the account no longer has starts over with the one it has", async () => {
  const account = new FakeAccount();
  const first = device(account);
  first.pass.choose(30, 1);
  // closes after its first page
  account.onPageRead = (): void => {
    if (account.pages === 1) {
      first.stop();
    }
  };
  first.pass.heard(account.document, true);
  await settled();
  expect(first.state.restamp?.after).toBe("e0499");
  account.onPageRead = undefined;

  const second = device(account);
  second.pass.heard(account.document, true);
  await settled();
  expect(account.stamps).toEqual(new Set([31 * DAY]));
  second.pass.choose(0, 2);
  second.pass.heard(account.document, true);
  await settled();
  expect(account.stamps).toEqual(new Set([undefined]));
  expect(account.document).toEqual({
    retentionDays: 0,
    updatedAt: 2,
    stampedDays: 0,
  });

  const again = device(account, first.state);
  // the page the closed device had read may still have gone through
  account.expiries.set("e0500", 31 * DAY);
  again.pass.heard(account.document, true);
  await settled();
  expect(account.stamps).toEqual(new Set([undefined]));
  expect(again.state.restamp).toBeUndefined();
});

test("nothing is stamped before the server says what the account's choice is", async () => {
  const account = new FakeAccount();
  account.document = { retentionDays: 0, updatedAt: 9, stampedDays: 0 };
  const saved: SyncState = {
    ...freshState(),
    account: { retentionDays: 30, updatedAt: 1, stampedDays: 0 },
    restamp: { retentionDays: 30, chosenAt: 1, after: "" },
  };
  const { pass } = device(account, saved);
  pass.heard(saved.account, false);
  await settled();
  expect(account.pages).toBe(0);
  pass.heard(account.document, true);
  await settled();
  expect(account.stamps).toEqual(new Set([undefined]));
});

test("a page read before the choice changed elsewhere is not written", async () => {
  const account = new FakeAccount();
  const { state, pass } = device(account);
  pass.choose(30, 1);
  account.onPageRead = (): void => {
    account.document = { retentionDays: 0, updatedAt: 2, stampedDays: 0 };
  };
  pass.heard({ retentionDays: 30, updatedAt: 1, stampedDays: 0 }, true);
  await settled();
  expect(account.pages).toBe(1);
  expect(account.stamps).toEqual(new Set([undefined]));
  expect(pass.running).toBe(false);
  // the choice arrives, and the pass starts over with it
  account.onPageRead = undefined;
  pass.heard(account.document, true);
  await settled();
  expect(state.restamp).toBeUndefined();
  expect(account.pages).toBe(3);
});

test("a choice taken back before its pass ended is still due for every device", () => {
  const account = new FakeAccount();
  const { pass } = device(account);
  pass.choose(30, 1);
  pass.choose(0, 2);
  expect(account.document).toEqual({
    retentionDays: 0,
    updatedAt: 2,
    stampedDays: 30,
  });
});

test("the same retention chosen again later starts the pass over", () => {
  const account = { retentionDays: 0, updatedAt: 5, stampedDays: 30 };
  const own = { retentionDays: 0, chosenAt: 5, after: "e9" };
  expect(dueRestamp(own, account)).toBe(own);
  expect(dueRestamp({ ...own, chosenAt: 1 }, account)).toEqual({
    ...own,
    after: "",
  });
  expect(dueRestamp(undefined, { ...account, stampedDays: 0 })).toBeUndefined();
});

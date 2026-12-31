import { describe, expect, test } from "bun:test";
import {
  freshState,
  listenFrom,
  missingFeeds,
  mustCompare,
  parseState,
  pendingToSave,
  stateAfterStop,
  stateKey,
} from "./state.ts";

describe("state", () => {
  test("round trip", () => {
    const state = {
      cursor: 5,
      merged: true,
      page: { published: 3, id: "x" },
      pending: ["a"],
      bodies: ["b"],
      account: { retentionDays: 30, updatedAt: 9, stampedDays: 0 },
      restamp: { retentionDays: 30, chosenAt: 9, after: "entry-1" },
    };
    expect(parseState(JSON.stringify(state))).toEqual(state);
  });

  test("anything unreadable starts over", () => {
    expect(parseState(null)).toEqual(freshState());
    expect(parseState("{")).toEqual(freshState());
    expect(parseState('{"cursor":"x","pending":[1,"b"]}')).toEqual({
      ...freshState(),
      pending: ["b"],
    });
  });

  test("each account has its own key", () => {
    expect(stateKey("one")).not.toBe(stateKey("two"));
  });
});

test("the entry listener starts an overlap before the cursor", () => {
  expect(listenFrom(7000, 1000)).toBe(6000);
  expect(listenFrom(500, 1000)).toBe(0);
  expect(listenFrom(0, 1000)).toBe(0);
});

test("an account is compared with the device unless it synced here last, or there are no feeds", () => {
  expect(mustCompare("a", "b", true)).toBe(true);
  expect(mustCompare("", "b", true)).toBe(true);
  expect(mustCompare("a", "b", false)).toBe(false);
  expect(mustCompare("a", "a", true)).toBe(false);
});

test("the feeds asked about are the device's the account lacks, none for an account with no feeds", () => {
  const local = [{ id: "x" }, { id: "y" }, { id: "z" }];
  expect(missingFeeds(local, new Set(["y"]))).toEqual(["x", "z"]);
  expect(missingFeeds(local, new Set(["x", "y", "z", "w"]))).toEqual([]);
  expect(missingFeeds(local, new Set())).toEqual([]);
});

describe("stopping", () => {
  test("only an unfinished retention pass and bodies still to upload outlive a stop", () => {
    const state = {
      ...freshState(),
      cursor: 5,
      merged: true,
      pending: ["a"],
      account: { retentionDays: 30, updatedAt: 9, stampedDays: 0 },
      restamp: { retentionDays: 30, chosenAt: 9, after: "entry-9" },
    };
    expect(stateAfterStop(state)).toEqual({
      ...freshState(),
      account: state.account,
      restamp: state.restamp,
    });
    const plain = { ...state, restamp: undefined };
    expect(stateAfterStop(plain)).toBeUndefined();
    // the next first pass finds these entries in the account, and not that their text is missing
    expect(stateAfterStop({ ...plain, bodies: ["b"] })?.bodies).toEqual(["b"]);
  });

  test("an older saved account without a stamp reads as never stamped", () => {
    const saved = JSON.stringify({
      account: { retentionDays: 90, updatedAt: 2 },
    });
    expect(parseState(saved).account).toEqual({
      retentionDays: 90,
      updatedAt: 2,
      stampedDays: 0,
    });
  });
});

test("what another tab still has to upload stays saved", () => {
  expect(pendingToSave(["a", "b"], ["a"], ["c"])).toEqual(["b", "c"]);
  // uploaded by the other tab meanwhile
  expect(pendingToSave([], ["a"], ["a", "c"])).toEqual(["c"]);
});

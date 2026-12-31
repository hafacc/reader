import { rememberSignedIn } from "../signed-in.ts";
import { ACCOUNT_KEY, forgetAllStates } from "./state.ts";

/** Kept in place of a deleted account's id; never an id of Firebase's. */
const DELETED_ACCOUNT = "deleted";

/**
 * What is left of a sign-out the person asked for, saved so that one cut short
 * is finished at the next start: everything from the device's data on, then
 * the sign-in itself, then Firestore's own copy; empty when none is under way.
 */
export type ClearingStep = "" | "device" | "account" | "cache";

const CLEARING_KEY = "h-reader:clearing";

/** The Web Lock held while the device's data is replaced or cleared, and by a tab opening until it may read it. */
export const CLEARING_LOCK = "h-reader:clearing";

/** What is left of the last sign-out. */
export function clearingStep(): ClearingStep {
  let step: ClearingStep = "";
  try {
    const saved = localStorage.getItem(CLEARING_KEY);
    if (saved === "device" || saved === "account" || saved === "cache") {
      step = saved;
    }
  } catch {
    // storage can be blocked; nothing was saved then
  }
  return step;
}

/** Record what is left of the sign-out under way. */
export function setClearingStep(step: ClearingStep): void {
  try {
    if (step === "") {
      localStorage.removeItem(CLEARING_KEY);
    } else {
      localStorage.setItem(CLEARING_KEY, step);
    }
  } catch {
    // storage can be blocked; one cut short is then not finished later
  }
}

/** Remove everything on the device with `clear`, and what sync remembers of any account. */
export async function clearDevice(clear: () => Promise<void>): Promise<void> {
  await clear();
  forgetAllStates();
  forgetAccount();
  rememberSignedIn(false);
}

/** At start, before anything is shown: finish clearing the device when a sign-out was cut short. */
export async function finishClearing(
  clear: () => Promise<void>,
): Promise<void> {
  if (clearingStep() === "device") {
    await clearDevice(clear);
    setClearingStep("account");
  }
}

/** The account this device last synced with; empty when none, and no account's id once that one is deleted. */
export function lastAccount(): string {
  try {
    return localStorage.getItem(ACCOUNT_KEY) ?? "";
  } catch {
    return "";
  }
}

/** Remember the account this device syncs with. */
export function rememberAccount(uid: string): void {
  try {
    localStorage.setItem(ACCOUNT_KEY, uid);
  } catch {
    // storage can be blocked; the same account is then asked about again
  }
}

/**
 * Remember that the account this device last synced with was deleted, without
 * its id, so the next one to sign in is not sent the removals made under it.
 */
export function rememberDeleted(): void {
  rememberAccount(DELETED_ACCOUNT);
}

/** Forget which account this device last synced with. */
function forgetAccount(): void {
  try {
    localStorage.removeItem(ACCOUNT_KEY);
  } catch {
    // storage can be blocked; nothing was saved then
  }
}

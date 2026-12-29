import type { UserInfo } from "firebase/auth";

/** A way to sign in to an account, by the id Firebase knows it by. */
export type AccountProvider = "google.com" | "apple.com";

/** Every way to sign in, in the order the buttons are shown. */
export const ACCOUNT_PROVIDERS: readonly AccountProvider[] = [
  "google.com",
  "apple.com",
];

/** What Firebase holds about one sign-in, or about the account itself; Apple can leave any of it out. */
type Profile = Pick<UserInfo, "email" | "displayName" | "photoURL">;

/** The parts of Firebase's user that say who is signed in. */
export type AccountUser = Profile & {
  /** What each connected sign-in gave. */
  providerData: readonly (Profile & Pick<UserInfo, "providerId">)[];
};

/** Who is signed in, as the app shows it. */
export interface AccountDetails {
  /** The email address; empty when no sign-in gave one. */
  email: string;
  /** The name; empty when no sign-in gave one. */
  name: string;
  /** The picture's address; empty when no sign-in gave one. */
  photoUrl: string;
  /** The sign-ins connected to the account. */
  providers: readonly AccountProvider[];
}

/** Who a user is, taking what the account itself lacks from its sign-ins. */
export function accountDetails(user: AccountUser): AccountDetails {
  const profiles: readonly Profile[] = [user, ...user.providerData];
  function first(field: keyof Profile): string {
    return profiles.map((profile) => profile[field]).find(Boolean) ?? "";
  }
  const ids = new Set(user.providerData.map(({ providerId }) => providerId));
  return {
    email: first("email"),
    name: first("displayName"),
    photoUrl: first("photoURL"),
    providers: ACCOUNT_PROVIDERS.filter((provider) => ids.has(provider)),
  };
}

/**
 * The sign-in that confirms deleting an account: Apple whenever it is
 * connected, since only a fresh Apple sign-in gives the token to revoke, else
 * Google.
 */
export function confirmingProvider(
  connected: readonly AccountProvider[],
): AccountProvider {
  return connected.includes("apple.com") ? "apple.com" : "google.com";
}

/** Domains of the random addresses Apple makes for people who hide theirs. */
const HIDDEN_EMAIL = /@(?:privaterelay\.appleid|private\.icloud)\.com$/iu;

/**
 * The letter on an account's badge: its email's first, or its name's when
 * Apple hides the email or gives none; empty when there is neither.
 */
export function accountInitial(email: string, name: string): string {
  const address = HIDDEN_EMAIL.test(email) ? "" : email.trim();
  return (address || name.trim()).charAt(0).toUpperCase();
}

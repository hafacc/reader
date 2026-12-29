import { expect, test } from "bun:test";
import {
  type AccountUser,
  accountDetails,
  accountInitial,
  confirmingProvider,
} from "./accounts.ts";

/** One of Firebase's profiles, for a sign-in or the account itself. */
function profile(
  providerId: string,
  email: string | null = null,
  displayName: string | null = null,
  photo: string | null = null,
): AccountUser["providerData"][number] {
  // biome-ignore lint/style/useNamingConvention: firebase's own name
  return { providerId, email, displayName, photoURL: photo };
}

test("an account takes what it lacks from its connected sign-ins", () => {
  expect(
    accountDetails({
      ...profile("firebase"),
      providerData: [profile("apple.com")],
    }),
  ).toEqual({ email: "", name: "", photoUrl: "", providers: ["apple.com"] });
  const photo = "https://lh3.googleusercontent.com/a/sam";
  expect(
    accountDetails({
      ...profile("firebase"),
      providerData: [
        profile("apple.com"),
        profile("google.com", "reader@example.com", "Sam", photo),
        profile("phone"),
      ],
    }),
  ).toEqual({
    email: "reader@example.com",
    name: "Sam",
    photoUrl: photo,
    providers: ["google.com", "apple.com"],
  });
});

test("Apple confirms a deletion whenever it is connected", () => {
  expect(confirmingProvider(["google.com", "apple.com"])).toBe("apple.com");
  expect(confirmingProvider(["apple.com"])).toBe("apple.com");
  expect(confirmingProvider(["google.com"])).toBe("google.com");
});

test("the badge's letter comes from the email, or the name when it is hidden or missing", () => {
  expect(accountInitial("reader@example.com", "Sam")).toBe("R");
  expect(accountInitial("x7k2@privaterelay.appleid.com", "sam")).toBe("S");
  expect(accountInitial("", " Sam")).toBe("S");
  expect(accountInitial("x7k2@privaterelay.appleid.com", "")).toBe("");
  expect(accountInitial("", "")).toBe("");
});

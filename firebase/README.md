# Firebase setup

The web app syncs through Firebase Auth (sign-in with Google or Apple) and Firestore. The
project `hafa-reader` exists, with its settings committed in
`web/src/lib/config.ts`, the Android app's `SyncConfig.kt` and the iPhone app's
`SyncConfig.swift`, `reader.hafa.cc` among its authorized domains, and the rules
and indexes deployed. Still to do:

- Sign in with Apple (its section below).
- App Check (step 9).
- Budget alerts (step 10).
- The Play app signing key's SHA-1 on the Android app (step 6), once the app is
  in the Play Console.
- Deploying from GitHub (its section below).

The steps below are also how to set the project up again.

1. **Create a project** at <https://console.firebase.google.com>. Analytics is
   not needed.
2. **Enable Google sign-in:** Authentication, Sign-in method, Google, Enable.
   Set the support email. Apple is set up in its own section below.
3. **Authorized domains:** Authentication, Settings, Authorized domains. Add
   `reader.hafa.cc`. `localhost` is there by default; keep it for `bun run dev`.
4. **Create the Firestore database:** Firestore Database, Create database,
   production mode, location `us-central1` (the prices in `PLAN.md` assume it;
   the location cannot be changed later).
5. **Register a web app:** Project settings, General, Your apps, Add app, Web.
   No Hosting is needed (the site is on GitHub Pages).
6. **Give the settings to the web app:** copy `apiKey`, `authDomain`,
   `projectId` and `appId` from the web app's config into `firebaseConfig` in
   `web/src/lib/config.ts` and commit them. They are public by design; the
   rules below are what protect the data. The site's content policy allows
   any `*.firebaseapp.com` auth domain and the Google hosts Firebase calls.

   **Android:** add the Android app, its SHA-1 keys (upload, Play app signing
   and debug) and the web client id Google sign-in uses, as described under
   Sync in `android/README.md`.

   **iPhone:** add the Apple app `cc.hafa.reader` and copy its ids into
   `apple/App/Shared/Sync/SyncConfig.swift`, as described under Sync setup in
   `apple/README.md`.
7. **Deploy the rules and indexes** by running
   [`deploy-firebase`](https://github.com/hafacc/reader/actions/workflows/deploy-firebase.yml)
   on `main`, once "Deploying from GitHub" below is set up. Or by hand from the
   repository root, where `firebase.json` is:

   ```sh
   npm install -g firebase-tools   # or: bunx firebase-tools
   firebase login
   firebase deploy --only firestore   # .firebaserc picks hafa-reader
   ```

   Or paste `firestore.rules` into Firestore Database, Rules, and Publish.
8. **Check in the rules playground** (Firestore Database, Rules, Rules
   playground) before relying on them: a signed-in create of `bodies/{hash}`
   with `{ text }` passes only when `hash` is the lower-case hex SHA-256 of the
   text, and reading or writing another user's `users/{uid}` fails.
9. **App Check:** App Check, register the web app with reCAPTCHA
   Enterprise, the Android app with Play Integrity and the iPhone app with App
   Attest, then enforce it for
   Firestore. Enforcing it while an app does not initialize App Check blocks
   that app's sync.
10. **Billing:** in Google Cloud Billing, Budgets and alerts, create a budget
    for the project with email alerts (for example at 50%, 90% and 100% of a
    small monthly amount). A budget only warns; it does not stop spending. The
    free tier covers testing.
11. **Expiry:** the sync section's "Keep synced articles" setting stamps
    entries, and bodies uploaded under it, with `expireAt`. The time-to-live
    policies on that field, for the `entries` and `bodies` collection groups,
    are declared in `firestore.indexes.json` and created by
    the deploy in step 7. Firestore then deletes expired
    documents from the account only; copies on devices stay. Check them at
    https://console.firebase.google.com/project/hafa-reader/firestore/databases/-default-/ttl.

## Sign in with Apple

Needs the Account Holder or Admin role in the Apple developer team (`N5L2AL4B83`,
the Team ID below). Until steps 1 to 4 are done, "Continue with Apple" fails with
"Sign-in did not work" and nothing else changes. Do steps 1 to 3 at
<https://developer.apple.com/account/resources/identifiers/list>.

1. **[Turn on the capability](https://developer.apple.com/help/account/identifiers/enable-app-capabilities/):**
   Identifiers, the App ID `cc.hafa.reader`, Edit, tick Sign in with Apple,
   Configure, choose to make it the primary App ID, Save, then Save at the top
   right. Leave the server-to-server notification address empty.
   ([Register the App ID](https://developer.apple.com/help/account/identifiers/register-an-app-id/)
   first if it isn't listed.) Existing provisioning profiles stop being valid;
   automatic signing makes new ones.
2. **[Make a Services ID](https://developer.apple.com/help/account/identifiers/register-a-services-id/)**,
   which the web app and Android sign in as: Identifiers, +, Services IDs,
   Continue; description `Reader` (people see it when they sign in), identifier
   `cc.hafa.reader.web`; Continue, Register. Then
   [set it up](https://developer.apple.com/help/account/capabilities/configure-sign-in-with-apple-for-the-web/):
   open it, tick Sign in with Apple, Configure, and enter
   - Primary App ID: `cc.hafa.reader`
   - Website URLs, domain: `hafa-reader.firebaseapp.com`
   - Website URLs, return URL:
     `https://hafa-reader.firebaseapp.com/__/auth/handler`

   then Done, Continue, Save.
3. **[Make a key](https://developer.apple.com/help/account/keys/create-a-private-key/):**
   Keys, +, name `Reader Sign in with Apple`, tick Sign in with Apple and
   [associate it with the primary App ID](https://developer.apple.com/help/account/capabilities/create-a-sign-in-with-apple-private-key/)
   `cc.hafa.reader`, Continue, Confirm, Download, Done. The `.p8`
   file downloads only once: keep it in a password manager, never in this
   repository. Note the Key ID beside it.
4. **[Turn on the provider](https://firebase.google.com/docs/auth/web/apple#enable-apple-as-a-sign-in-provider):**
   [Firebase console, Authentication, Sign-in method](https://console.firebase.google.com/project/hafa-reader/authentication/providers),
   enable Apple, and enter
   - Services ID: `cc.hafa.reader.web`
   - under "OAuth code flow configuration", Apple Team ID: `N5L2AL4B83`
   - Key ID: the one from step 3
   - Private key: everything in the `.p8` file

   The last three are also what deleting an account needs to revoke Reader's
   access at Apple.
5. **Android:** the SHA-1 keys of step 6 above are needed for Apple too.

Apple's private email relay
([its setup](https://developer.apple.com/help/account/capabilities/configure-private-email-relay-service/))
is only for sending mail to hidden addresses. Reader sends none, so skip it; if
Firebase ever sends mail, register `noreply@hafa-reader.firebaseapp.com` there.

Firebase must keep its default of
[one account per email address](https://console.firebase.google.com/project/hafa-reader/authentication/settings)
(User account linking): the messages about an email already in use rely on it.

The rules need nothing for Apple: they check only the uid, which is the same
whichever sign-in opens the account.

## Deploying from GitHub

The `deploy-firebase` workflow publishes `main`'s rules, indexes and
time-to-live policies. It deletes nothing: an index or field setting that is in
the project but not in `firestore.indexes.json` is only reported, and is removed
by hand with `firebase deploy --only firestore:indexes --force`.

It signs in with Workload Identity Federation, so there is no key to store.
Set it up once, in one terminal, as an owner of the project (`gcloud auth
login`) and with `gh` signed in:

1. Turn on the APIs, and look up the two numbers the rest uses. GitHub's
   repository id is used instead of the name because a name can be taken over
   by someone else after a rename or deletion.

   ```sh
   PROJECT=hafa-reader
   DEPLOYER=firestore-deployer@$PROJECT.iam.gserviceaccount.com
   gcloud services enable iam.googleapis.com iamcredentials.googleapis.com \
     sts.googleapis.com cloudresourcemanager.googleapis.com \
     serviceusage.googleapis.com firestore.googleapis.com \
     firebaserules.googleapis.com --project=$PROJECT
   PROJECT_NUMBER=$(gcloud projects describe $PROJECT --format='value(projectNumber)')
   REPOSITORY_ID=$(gh api repos/hafacc/reader --jq .id)
   echo "$PROJECT_NUMBER $REPOSITORY_ID"
   ```

   Go on only if the last line prints two numbers.
2. Create the service account the workflow acts as, and the pool and provider
   that let in this repository's `main` and nothing else:

   ```sh
   gcloud iam service-accounts create firestore-deployer --project=$PROJECT \
     --display-name="Firestore deploys from GitHub"
   gcloud iam workload-identity-pools create github --project=$PROJECT \
     --location=global --display-name="GitHub Actions"
   gcloud iam workload-identity-pools providers create-oidc reader-main \
     --project=$PROJECT --location=global --workload-identity-pool=github \
     --issuer-uri=https://token.actions.githubusercontent.com \
     --attribute-mapping="google.subject=assertion.sub,attribute.repository_id=assertion.repository_id" \
     --attribute-condition="assertion.repository_id == '$REPOSITORY_ID' && assertion.ref == 'refs/heads/main'"
   ```
3. Let the repository act as the service account, and give the account its three
   roles: publish rules, manage indexes and time-to-live policies, and see that
   the APIs are on and call them as this project.

   ```sh
   gcloud iam service-accounts add-iam-policy-binding $DEPLOYER --project=$PROJECT \
     --role=roles/iam.workloadIdentityUser \
     --member="principalSet://iam.googleapis.com/projects/$PROJECT_NUMBER/locations/global/workloadIdentityPools/github/attribute.repository_id/$REPOSITORY_ID"
   for role in firebaserules.admin datastore.indexAdmin serviceusage.serviceUsageConsumer; do
     gcloud projects add-iam-policy-binding $PROJECT --condition=None \
       --member="serviceAccount:$DEPLOYER" --role="roles/$role"
   done
   ```
4. Print the two values, and add each with "New repository variable" at
   <https://github.com/hafacc/reader/settings/variables/actions>. They are names,
   not secrets.

   ```sh
   echo "GCP_WORKLOAD_IDENTITY_PROVIDER: projects/$PROJECT_NUMBER/locations/global/workloadIdentityPools/github/providers/reader-main"
   echo "GCP_DEPLOY_SERVICE_ACCOUNT: $DEPLOYER"
   ```
5. Wait five minutes for Google to apply the access, then run the workflow from
   <https://github.com/hafacc/reader/actions/workflows/deploy-firebase.yml> on
   `main`.

## What is stored

- `users/{uid}/subscriptions/{feedId}`: feed address, title, folder, renamed,
  icon, site address, `updatedAt`, `deleted` (a tombstone when unsubscribed).
- `users/{uid}/entries/{entryId}`: the article's details, `bodyHash`, read,
  starred, `addedAt`, `updatedAt`. `expireAt` only under a finite retention and
  when not starred, which the TTL policy from step 11 acts on.
- `users/{uid}/settings/{viewKey}`: one view's sort, words and topics,
  `updatedAt`, `deleted`. The document id is the view key, URL-encoded.
- `users/{uid}/settings/account`: `retentionDays` (30, 90, 365, or 0 for
  forever), `updatedAt`, and `stampedDays` (the retention the entries were
  last all stamped with; same values, optional).
- `bodies/{hash}`: `{ text }`, shared by everyone, created once; `expireAt`
  too when uploaded under a finite retention.

Delete account, in each app's account screen and at `/delete`, removes everything
under `users/{uid}` (subscriptions, entries, settings), Reader's access at Apple
when Apple is connected, and the Firebase Auth user;
`bodies` stay, since they are shared and hold nothing about who stored them.

Every document under `users` also has `syncedAt`, the server time of its last
write, which devices listen on for changes.

## Indexes

None to create: every query uses one field (`syncedAt`, `published` or
`feedId`) plus the document id, which the automatic single-field indexes cover.
If Firestore logs a "requires an index" error with a link, follow the link,
and add the index to `firestore.indexes.json` so a deploy keeps it.

`firestore.indexes.json` turns indexing off for text no query reads (`bodies`
`text`; `entries` `title`, `excerpt`, `summary`, `categories`, `guid`, `url`,
`author`, `imageUrl`), which saves index storage and write cost. A query on
one of them needs its override removed first.

## Rules

`firestore.rules` accepts only the fields the clients write, with their types,
a size limit on each text field (the same as `FIELD_LIMITS` in
`web/src/lib/sync/documents.ts`; clients cut text to fit before writing) and
`syncedAt` equal to the server time of the write. A client that writes another
field, or longer text, has its whole batch refused.

# Reader plan

An RSS reader for the web, Android and iOS. No server code: every device
fetches feeds itself and syncs through Firebase.

## Decisions

- **Stack:** SvelteKit 3, Svelte 5, Tailwind 4, Vite 8, bun, Biome, static
  adapter.
- **Layout:** `web/`, `extension/`, `android/`, `apple/` (iPhone), `shared/`. Clients share
  behavior and fixtures, not code. `shared/fixtures` holds JSON every client's
  tests must pass.
- **Interface:** three panes (sources, article list with thumbnails, reader) on
  wide screens; list screen then reader screen on phones. Keys, shown by `?`: `j` `k` next and previous article (stepping past either end
  closes it), `v` or `o` open the original, `s` star, `m` read or unread, `Shift A`
  mark all read, `r` refresh the view, `Shift R` refresh every feed, `u` show read,
  `a` add a feed, `,` view settings, `b` collapse the sidebar, `[` `]` previous and
  next feed or group, `g a` and `g s` go to All items and Starred, `Esc` closes.
- **Standalone first:** every client (web with the extension, Android, iOS)
  works completely with no account: feeds, history, read state and search all
  live in its local database. Signing in only turns on upload and
  sync; what is added while signed out stays on the device. Signing in uploads what is already
  on the device and merges it with what the account has, asking first about
  feeds the account lacks; signing out clears the device (see "Signing in and
  out").
- **Sync:** Firebase Auth (sign-in with Google or Apple) plus Firestore. No Cloud Functions.
  The web app loads Firebase only once someone signs in (`web/src/lib/sync/`);
  for Google, Android signs in through Credential Manager (`android/core/.../sync/`), the
  iPhone app through Google's page in the system sign-in sheet (the code flow
  with PKCE against the project's iOS client, `apple/App/iOS/GoogleSignIn.swift`),
  both handing Google's id token to Firebase. For Apple, the iPhone app uses the
  system's own sheet with a hashed nonce (`apple/App/iOS/AppleSignIn.swift`), and
  the web app and Android Firebase's page. The
  extension has no Firebase code. Rules and setup steps are in `firebase/`.
- **Fetching:** the device does it. Web requires the extension (cross-site reads);
  native apps fetch directly.
- **Formats:** RSS 2.0, Atom and JSON Feed.
- **Images:** never stored. The article keeps the image URL and the reader loads
  it from the original site.
- **https only:** no plain http is ever fetched. An `http://` address typed
  or pasted is refused ("Reader can't add http addresses. Try https
  instead."). Any other plain http feed (one listed in an OPML file, a Feedly
  search result, or a followed feed saved with http, as older devices and
  accounts hold) is tried at its https address (`shared/src/https.ts`, ported
  in `android/core/.../HttpsUpgrade.kt`, cases in `shared/fixtures/https.json`):
  it counts only when the answer is a 200 that stays on https, parses as a
  feed, and looks like the same feed (the same name ignoring capitals and
  spacing, an article in common by guid or link, or a site on the same host as
  the known site or the http address, ignoring `www.`; a feed the person
  renamed is not compared by name, since its own name is not kept). An
  imported feed that passes is added at https and one that fails is left out
  and counted; a search result that fails is not shown. An address whose host
  is not a public name (an IP address or a number browsers read as one, a
  name of one label, `localhost`, or a name under `.local`, `.internal`,
  `.home.arpa` or `.lan`), or that has a user name or password, is never
  tried and fails (`probeAllowed`), since these addresses come from files,
  searches and accounts, not from the person, and trying them must not reach
  the device or its network. A followed http feed
  is never put on the schedule and never counts as due; each one is tried once
  each time the app starts (alongside its checks of every feed), at most six
  at once, and again on each later refresh while its tries get no definite
  answer (no answer at all, as offline or after a timeout, or a 408, 425, 429
  or 5xx), at most three tries without one (`UNSETTLED_TRIES`) until the app
  starts again. Background checks (the extension's timer, Android's WorkManager)
  never try them; the app does it when it opens. One that passes keeps its id
  (so its articles, marks, settings and group stay), takes the https address
  as a change of its own (`updatedAt`, sent to the account, so other devices
  move too) and takes the answer as its first check (on the web the answer
  goes to the extension with the feed's address, as `first`, and starts its
  schedule, as an added feed's answer does; answers that would make one
  message larger than 8 MiB of JSON are spread over several `track`
  messages, each listing every feed; the extension skips a `first` that is
  not a fetch's answer and leaves that feed due); one that fails, or whose https
  address is already followed, shows "This feed's address is http, not
  https, so Reader can't fetch it." A redirect from https to plain http is
  followed at the https form of its address, never at http (the extension's
  content policy has `upgrade-insecure-requests`, which browsers apply to
  every redirect; Android follows such redirects itself), and fails when
  nothing answers there. A site that sends its https address back to http
  then loops; the extension tells that from no answer by asking the address
  again without following redirects, and reports a redirect answer as not on
  https, a definite answer ("The feed is not on https." when adding). A feed's id is therefore the hash of the
  address it was first followed at, so adding and importing also treat a feed
  whose address matches as already followed, including one followed at the
  http form of the address; adding that https address moves such a feed there
  when it passes the same comparison, and otherwise adds the https feed as a
  feed of its own beside it. Feed, site, icon and image
  addresses from feeds are kept only when https (http upgraded); links and
  pictures in article text are upgraded to https, and a picture that cannot
  load over https is dropped. The web app's content policy loads pictures and
  media from https and data only.

## Data model

All paths are Firestore. `{uid}` is the Firebase Auth id.

- `users/{uid}/subscriptions/{feedId}`: feed URL, title, folder, renamed, icon,
  site URL, `updatedAt`, `deleted`. `feedId` = sha256 of the normalized feed URL.
  Unsubscribing leaves a tombstone (`deleted` true, the other fields empty) so
  the removal reaches other devices, which then drop the feed's entries; the
  device that unsubscribes also deletes the feed's entry documents.
  `updatedAt` changes only when the person subscribes, renames or regroups. A
  feed's own new title, site or icon (and an icon found after one fails to
  load) is kept on the device that read it, without touching `updatedAt` or
  writing the document, so it never overwrites a person's change from another
  device; every device reads those from the feed itself, and they reach the
  account with the next change the person makes.
- `users/{uid}/entries/{entryId}`: one per article the user has received.
  Fields: `feedId`, `guid`, `title`, `published`, `dated`, `url`, `author`,
  `imageUrl`, `excerpt`, `summary`, `categories`, `categorySchemes` (the
  scheme of each category at the same index, empty for none), `sourceUrl`
  (RSS `<source url>`, empty for none), `bodyHash`, `read`, `starred`,
  `addedAt`, `updatedAt`, and `expireAt` only under a finite retention and
  when not starred. Older clients write neither `categorySchemes` nor
  `sourceUrl` (the rules allow them, not require them) and read without them
  as empty; an entry an older client writes whole loses them, and its
  section then comes from its link.
  `entryId` = sha256(`feedId` + `guid`), so two devices adding the same article
  write the same document.
  An Atom title is stored as it is shown, by its `type`: one given as HTML or
  XHTML without its markup and with its named characters decoded, plain text as
  written. A `guid` that falls back to the title keeps the title as the feed
  has it, so its id does not change.
- `users/{uid}/settings/{viewKey}`: one view's sort, words, topics and
  sections (turned-off sections ride in `offTopics` as `section:{place}`, so
  older clients, which add and remove only topics by name and hide an article
  only when all its topics are off, keep them and are not affected), with
  `updatedAt` and a `deleted` tombstone flag; the id is the URL-encoded view key
  (`all`, `starred`, `folder:{name}`, `feed:{id}`), which the document also
  holds as `key`.
- `users/{uid}/settings/account`: the account's own settings, `retentionDays`
  (an integer: 30, 90 or 365, or 0 for forever), `updatedAt`, and
  `stampedDays`, the retention the account's entries were last all stamped
  with (same values; missing reads as 0); last write wins by `updatedAt`. No
  view key encodes to `account`.
- Every document under `users` carries `syncedAt`, the server time of its last
  write; devices listen for changes by it, so a device's wrong clock cannot hide
  a change. `updatedAt` is the device's clock and decides last write wins.
- `bodies/{hash}`: article text only, shared by all users. `hash` = sha256 of the
  stored text. Never updated or deleted by clients.

Size: an entry is about 0.5 KB; a body about 10 KB.

## History

Each account chooses how long the account keeps entries: 30 days, 90 days, 1
year or forever, the default ("Keep synced articles" in the sync section, shown
only when signed in). The choice is saved in `users/{uid}/settings/account`, so
every device follows it. Expiry removes articles from the account only, never
from a device.

- **Finite retention:** each entry carries an `expireAt` (a time-to-live field)
  of its `addedAt` plus the retention, so Firestore deletes it for $0.01 per
  100,000. Starred entries never carry one: starring clears it and unstarring
  sets it again. A body uploaded under a finite retention carries an `expireAt`
  of its creation time plus the longest retention offered, plus a week (365 + 7
  days); under forever it carries none. A device that still needs a body that
  has expired uploads its local copy again; the rules accept it because the hash
  matches. The web app does this when an article it holds the body of is
  opened and was added longer ago than a body lasts (365 + 7 days): it reads
  `bodies/{hash}` from the server once a session per hash (none when it has
  just downloaded that body) and, if the document does not exist, creates it
  with the usual expiry, the same read and write as the first upload.
- **Changing the retention:** new uploads and mark changes use it at once. The
  device where it was changed then goes over the account's entries once, in
  pages of 500 by id, and sets or clears each one's `expireAt` (starred ones
  cleared), writing only the entries that change and only that field, so other
  devices download nothing again. It shows as syncing, and a reload carries on
  from the last page done; after signing out, whichever device next sees it
  unfinished does it over. A pass belongs to one choice (`retentionDays` and
  `updatedAt`): it runs only once the server has said that is the account's, so
  not at start-up before the settings arrive, and each page is written in a
  transaction that writes nothing when the account's choice is another by then
  (one read a page). A device that finds a pass of an older choice drops it and
  goes over the entries again with the current one, since pages it wrote may
  carry the wrong expiry. The last page's transaction also writes `stampedDays`,
  and a new choice sets it to the choice before. Any device that sees the
  account's `retentionDays` differ from its `stampedDays` runs the pass, so one
  stopped midway, or on a device that never came back, still finishes. The rules
  refuse a pass's write of any `expireAt` but the one the current choice gives,
  which stops older apps that still carry on with an old choice.
- **Forever:** storage grows about 62 MB per user per year at 100 new items a
  day. 1,000 users cost about $9 a month after one year and $47 after five;
  10,000 users cost $93 and $465. Bodies carry no `expireAt`.
- **New devices** load entries newest first in pages of 500: the last 90 days
  straight away, then older pages in the background with a short pause between
  them, so first sync stays fast however long the history is. Progress is kept,
  so a reload carries on where it stopped.
- **Two sign-ins, one account:** the account screen shows which of Google and
  Apple open the account and offers to connect the missing one (Firebase's
  account linking, so the uid, and the data under it, stay the same). Nothing
  disconnects one. A sign-in that already opens another Reader account is left
  there: accounts are never merged or deleted, and the screen links to
  https://reader.hafa.cc/delete for deleting the other account, since doing that
  in the app itself would mean first giving up what this device holds. A sign-in
  whose email alone belongs to another account gets its own message.
  Firebase itself opens the same account for two sign-ins with the same email
  when it trusts both (Apple, and Google for gmail.com addresses); otherwise
  a Google sign-in that comes second is refused, with a message to use Apple and
  connect Google there, and an Apple one that comes second opens the account but
  takes Google's place until Google is connected again. An Apple Account can hide
  its email or give none, so signed in is its own state in the sync report, never
  read off the email. On Android, Apple's page is another app's, and the system may
  end Reader behind it: how it went, problems included, is picked up when Reader
  starts again, except for a deletion, which then has not started.
- **Account deletion:** Delete account in the sync section (pressed twice to
  confirm), or the public page https://reader.hafa.cc/delete (which Google
  Play requires; it works in any browser, with no extension and no reader
  data, and runs the same deletion code), first signs in again, straight from the press, so Firebase accepts
  deleting the sign-in; closing that changes nothing. With Apple connected that
  is always Apple's, since only a fresh Apple sign-in gives what is needed to
  revoke Reader's access, which Apple requires; else it is Google's. Reader's access
  to the Apple Account is revoked at once, since what Apple gives for it lasts five
  minutes. It then waits for writes
  on their way, removes the user's subscriptions, entries and settings from
  Firestore, the device's sync progress for that account and the Firebase
  sign-in itself, then signs out. If removing them took so long that Firebase
  wants a newer sign-in, it asks once more, and revokes Apple's again. If Apple can't be told, the account is deleted
  all the same and the app says so, with how to remove Reader at Apple. If removing the documents fails, sync carries
  on; if only removing the sign-in fails, the device signs out anyway (with the
  failure shown while signed out), so its data is not uploaded into the emptied account. What is on the device stays. Bodies are shared and
  left alone; they are public article text. Expiring bodies (finite retention)
  clear themselves.
- **Signing in and out:** see the section of that name under the sync algorithm.
- **Refused writes:** a batch the rules or the data refuse (permission denied,
  invalid argument, failed precondition) is tried again one document at a
  time; refused documents are dropped and logged, so the valid changes land
  instead of the batch being retried forever.
- **No per-body user counts.** A count needs one extra write per entry (about
  $27 a month more at 10,000 users) and the rules cannot check that a client's
  count is honest, so a bad client could delete text others need. Expiry plus
  re-upload gives the same cleanup with no extra writes.

## Rules

- Entries and subscriptions: read and write only when `request.auth.uid == uid`.
  Writes must hold exactly the fields the clients write, with their types,
  text within the limits in `FIELD_LIMITS` (`web/src/lib/sync/documents.ts`;
  clients cut text to fit, and keep on the device a feed, entry or view whose
  address, guid or key is longer), and `syncedAt` equal to the write's server
  time.
- Bodies: any signed-in user may read one by its hash (listing is not allowed).
  Create only when the document does not
  exist, the id equals `hashing.sha256(text)` (rules have this function), and the
  text is under a size cap. No update, no delete.
- Because the rules check the hash, a forged body cannot sit under a real
  article's hash. Clients still compare the hash after download.
- Turn on App Check so only the real apps can write; it limits junk uploads.

## Sync algorithm (every client)

1. Refresh: the extension owns fetching and timing; the web app cannot read most
   feeds itself, so it requires the extension and links to it when it is missing.
   Phones and tablets cannot install it, so, judged by the user agent alone, an
   Android browser goes straight to the Play Store listing and an iPhone or iPad
   browser gets a short note that Reader is not there yet.
   For each feed the extension keeps one model of when it posts
   (`shared/src/schedule.ts`): a Poisson process whose rate at a time is a base
   daily rate times three factors, for the UTC hour of the day (24 bins), the day
   of the week (7, Monday first) and the day of the month (31). The base rate has
   a Gamma distribution: the first look uses the dates on the items in the feed,
   later checks add how many new items appeared over the expected activity of the
   time in between, and old evidence fades with a 60-day half-life. Each factor
   counts the published dates of the items in the first look and of each check's
   new items (undated items are skipped), fading with the same half-life; reading
   one adds 0.1 to every bin (1 for the day of the month, so it stays near flat
   until a few dozen posts are seen) and divides by the mean, so each factor averages one
   over its own period and a new feed is flat. The expected activity between two
   times is the integral of the three factors' product, in days, stepped hour by
   hour along UTC hours for up to 35 days, each later day counting as one; a flat
   feed's activity is the elapsed days, and a model with no pattern is flat. The
   hour factor stays flat until the feed was watched for 3 days, the weekday one
   for 14 and the date one for 62 (`beta` less the prior's, which fades to 3, 13
   and 44 by then and settles near 87), so a busy feed whose first look covers
   part of one day is not taken to post on that weekday alone; a first look that
   spans months is trusted at once. It
   also remembers the most items the feed has shown at once (its window).

   That one model drives both the timer and refreshes. The next check is the
   longest wait whose expected activity keeps the chance that more new items
   appear than the window can show under 1 in 10,000, counting only half the
   window to allow for clumped posts, so a feed that posts only on weekdays sleeps
   over the weekend and quiet hours are skipped. Each check should also overlap
   the one before it: when fewer than half (`OVERLAP_SHARE`) of the items the
   shorter of the two could share are in both, the next wait is at most half the
   time between them, and the shortest wait when none are; comparing with the
   shorter list leaves alone a feed that only shows fewer items. When none of
   several are in both, the model starts over from the new list as on a first
   look, since how much was missed is unknown. Waits range
   from 15 minutes to 7 days, never shorter than the site's `Retry-After` or `Cache-Control: max-age`,
   and a failing feed backs off from 15 minutes by doubling, or longer when the
   site asks; a check that gets no answer while the device has no network does
   not count, nor does one the phone froze partway, and the feed stays due.
   Opening the app queues a check of every feed without showing a refresh: the feeds past their due time first, waited for, then the rest
   by the chance below. The loading screen waits until the feeds past due are
   saved or 1 second has passed (`OPENING_WAIT_MS`), whichever is first, and
   not at all offline; the other checks go on behind it (the web sends
   `checkDue` with `all`, which the extension answers once the feeds past due
   are saved, then takes in what the extension found; an extension that does
   not know `all` checks only the due feeds and answers at once, and later
   results land through the usual drain), and the refresh controls force a
   check of the feeds they cover, so freshness comes from the reader and the
   schedule only has to avoid missing posts. Every fetch sends `ETag` and `If-Modified-Since`; a `304` ends
   it. The chance a feed has news since its last successful check is
   `1 - (beta / (beta + activity))^alpha` over the expected activity since then;
   a feed never checked counts as one, a failing feed as 0.5 if it is due and
   zero if not.

   A refresh of more than five feeds sorts them by that chance and waits only
   for the first ones: the shortest prefix after which the chances left add up
   to at most 0.5 or 2% of the total, whichever is more, and never fewer than
   the feeds at 0.5 or above. It replies once those are saved; the others are
   still fetched, in order, and land in the inbox, where the web app's drain
   every few seconds picks them up. A refresh of five or fewer waits for all.
   Feeds the refresh waits for get 8 seconds and, if slower, are retried in
   the background with the usual 20. The extension fetches 8 feeds at once, at
   most 2 from one host, one queue shared by refreshes and the timer (a feed
   already queued or being fetched is joined, not fetched twice, and moves up
   if a refresh needs it). Results are saved in batches (16, or every 5
   seconds, or as soon as the waited-for feeds are done), so a stopped
   extension loses at most a batch, and an unfinished feed simply stays due.
   While work is queued the extension makes a cheap browser call every 20
   seconds so Chrome does not stop it for being idle.
2. For each item, compute `entryId`. If it is in the local database, skip. This
   covers items another of your devices already added.
3. Otherwise compute the text hash, read `bodies/{hash}` (one read, a third the
   price of a write), and write it only if missing. Then write the entry.
4. Listen to `entries` with `syncedAt > lastSync`; store results locally.
   Subscriptions and settings are few, so devices listen to all of them. On a
   new device the first run downloads the last 90 days. Signing in on a device
   for the first time also uploads its own feeds, settings and entries that the
   account lacks (each entry looked up by id first) and merges the rest by last
   write wins. Bodies are downloaded only when they are not on the device: for an
   article when it is opened, and for the articles on both sides of it, so
   stepping either way shows the page at once (none of these when the browser
   asks to save data or Android's Data Saver is on). A body is kept once
   downloaded and one download serves everyone waiting for it, so none is read
   twice: at most two extra reads when an article is opened from the list, and
   one for each step after. The hash is
   checked before a body is kept.
5. Local database: IndexedDB on web, SQLite on Android and iOS. Request
   persistent storage on web. Safari clears unused site data, so a cleared device
   re-syncs from Firestore, which is the point of syncing.
6. Read and starred changes write only the entry, last write wins by `updatedAt`;
   so do subscriptions and settings. Changes from the account are stored with
   their own `updatedAt` and never sent back. Writes are batched (at most 500)
   and queued by Firestore's offline cache while offline.
7. Several web tabs can be open at once, and share one database and one
   extension. IndexedDB is the truth: a tab changes only the fields it means to,
   by reading and writing the stored row in one transaction, so neither undoes
   the other's marks or names. Handing the extension the list of feeds and
   taking in what it found happen under a Web Lock, one tab at a time, and each
   reads the stored feeds first, so a feed added in one tab stays checked and
   its articles are stored before they are acknowledged. A `BroadcastChannel`
   tells the other tabs what to read again; it only keeps what they show in
   step, so a tab that is closed or frozen loses nothing.

Background updates: each client has one timer for all its feeds, aimed at the
next feed to fall due. A run checks every due feed and takes along those due
within the next hour that have gone at least half their wait (`wakeBatch`), so
feeds falling due close together share one run. A failing feed is never taken
along, nor one whose next check is not its model's own choice, which is told by
working the wait out again from the stored model: the site asked for longer, or
the last check overlapped too little. The extension uses one Chrome alarm, no
sooner than 15 minutes after the last run (`nextWakeAt`), set again whenever its
checks are done or the web app sends its feeds, and repeating every 15 minutes
if a run ends without setting it. While a phone app is on screen it checks due
feeds every 5 minutes too, and at once on coming back. A phone's background run
checks the feeds likeliest to have lost articles first (`lossProbability`),
since its time may run out.

Android's timer is one inexact alarm that also rings in Doze
(`setAndAllowWhileIdle`; `RefreshAlarm` is the only place that sets it), which
starts one job that needs a network, expedited from Android 12. Since Android
12 such an alarm may ring late by three quarters of its wait, at most an hour,
so it is set that much early (`nextAlarmAt`) and the run takes the feed early; a
feed that may not be checked early gets its due time itself. Alarms are at least
9 minutes apart, about what Android allows in Doze. The alarm is set after each
run, when feeds change, when the app leaves the screen, and each time the
process starts, which a restart of the phone and an app update both cause: at
once to the time it had, kept on the device, or a minute ahead once that has
passed (`restoredAlarmAt`), then for the feeds once they are loaded. Setting it
again keeps the time it has while a feed could be checked then, so it never
moves later for the same feeds. When it rings, a fallback an hour later is set
first, so a run that never finishes cannot stop the timer, and a job still
waiting from before is replaced. The last 50 runs (when planned, rung, started
and ended, the standby bucket, whether in Doze, how it ended) are kept on the
device and written to Logcat (`ReaderRuns`), nowhere else. None of this helps
after a force-stop, with battery use set to Restricted, without a signal, or on
a phone whose maker ends apps itself; before Android 12 an alarm's lateness has
no one-hour limit, so long waits may run over.

iOS's timer is one background app refresh, which starts no sooner than asked and
otherwise when iOS sees fit, for up to 30 seconds. It is asked for by the same
rule, as early and never moving later (`nextRefreshAt`): at launch, background
launches included, when feeds change, when the app leaves the screen, and after
each run's checks, before the task is completed. A run first asks for a fallback
an hour later, so one that is killed does not end the timer. When its time runs
out it saves what it has, drops the checks still running, whose feeds stay due,
and leaves the fallback in place. Each run is written to the log. Nothing here
helps with Background App Refresh off or after the app is swiped away.

A phone's system may still hold the timer back. When a check runs more than 30
minutes late (`OVERDUE_MS`), 90 on Android to leave out an alarm's ordinary
lateness (`DELAYED_MS`), and overlaps the one before too little, articles were
probably missed, so the app says so once, at once or the next time it is on
screen, with a button to the setting that stops it: on Android the app's page in
the system settings (never the direct request to be exempt, which Play
restricts), only while battery optimization applies to the app; on iOS the app's
page in Settings, only while Background App Refresh is off. A feed that fell due
before the app last found no network does not count. Whether there is something
left to say is one flag on the device, not synced; the web has no such setting
and says nothing. Web with the extension closed gets nothing until a device opens.

### Signing in and out (every client)

**Signing out clears the device.** The account keeps everything, so the next
person at the device finds nothing. Pressing Sign out:

1. sends the queued changes and waits up to 5 seconds for everything here to
   reach the account: changes, entries still to upload, their texts, and the
   whole first upload when it is still going. Writes waiting for a network count
   as not there yet; with nothing waiting, signing out works offline too.
2. If something is not there in time, nothing changes and the app asks: "Stay
   signed in" (sync never stopped, so nothing is lost) or "Sign out anyway",
   which loses those changes. They are never dropped without asking, and never
   sent to the next account.
3. Then it signs out, clears the feeds, articles, view settings and removals
   on the device, and forgets the account and how far sync had got. Last it clears
   Firestore's own copy of the account, with any writes it still held.

How far a sign-out has got is saved before it starts, so one cut short (a crash,
a closed app) is finished at the next start, before anything is shown or synced.
Only that press clears. A sign-in that ends by itself (expired, revoked, the
account deleted elsewhere), a failed start, canceling a sign-in and deleting the
account all leave the device's data.

**Signing in on a device with feeds.** The device remembers the account it last
synced with, until a sign-out clears it.

- The same account carries on, with no question.
- For any other, the account's feeds are read first, before anything is sent or
  removed. When the account has no feeds, or has all of the device's, the two are
  merged. When some are missing, the app says how many and waits: "Add them to
  my account" merges, "Remove them" clears the device and then syncs the account,
  and "Cancel sign-in" signs out and leaves the device as it was.
- While the account's feeds cannot be read, as offline, it waits and tries again;
  Cancel sign-in works meanwhile. An app started again before the answer asks
  again.

This replaces the choice a device used to give when a different account signed
in, between replacing its data and canceling: signing out now leaves nothing of
the last account, so what matters is only whether the account lacks feeds the
device has.

Whenever a device's feeds are merged into an account other than the remembered
one, asked about or not, those the account lacks count as changed at that moment,
so its older removals do not take them away again. Removals made while another
account was synced are forgotten rather than sent to this one, also when that
account has since been deleted. The texts still to upload are saved with sync's
progress, so closing the app does not lose track of them.

On the web, the other open tabs are asked to send their changes before a
sign-out, then told to reopen just before anything is cleared or replaced: each
closes its database and stops syncing at once, and one that is opening waits (a
Web Lock) until the clearing is done. The extension is told to forget the feeds,
with their schedules and waiting articles.

## Reading features

- **Per-view settings:** every feed, group, All items and Starred keeps one set of
  settings, the same panel everywhere, stored in the local database (`settings`
  store) and synced like entries. The panel opens where the article does,
  and as a full page on a phone. It holds sort (Newest or Oldest), and in a
  feed's panel its words and filters; the unread-only switch is in the list's
  bar, not here. Words and filters belong only to feeds, so every view
  shows a feed's articles alike: a group and All items list each feed's
  articles as that feed's words and filters leave them. Their panels show
  the words of all their feeds and the filters of all their articles; a
  word in only some feeds' lists, or a chip off in only some of the feeds
  whose articles carry it, is drawn dashed. Adding a word there adds it to
  every feed in the view, removing one removes it from all; tapping a chip
  turns it off in each of those feeds, or back on in all when it is off in
  every one. Words and filters an older client stored for a group or All
  items are deleted (the sort kept) on load and when they arrive by sync. A feed's panel also has its group and Unsubscribe. The panel
  also holds the reading font, which is one choice for the whole app (see below).
- **Words and topics** (`shared/src/filter.ts`): type a word or phrase and press
  Enter; two buttons choose whether new words hide matching articles or, once any
  "only show" word exists, keep only articles that have one. Words match the title
  and summary with capitals ignored, any run of
  whitespace matches any whitespace, a word boundary is required at an end only
  when that end is a word character, and each list is compiled once. Every topic
  the feed supplies starts on; tap one to turn it off, and an article with any
  topic turned off is hidden. The panel's words, and the topics on each
  article's card in the list, are ordered by how many of the view's articles
  carry or match each (most first, then by name; an article lists each of its
  topics once), wrapping into up to three rows; when they need more, they go
  in three rows that scroll sideways together, each chip in turn at the end of
  the row that is shortest so far (the upper on a tie), so the rows are packed
  with no columns. Chips never move when toggled. On a phone each chip, and
  each word's remove button, takes taps 44 pixels tall (48 dp on Android)
  around its smaller outline.
- **Filters** (`shared/src/sections.ts`, `topicGroups` in `shared/src/filter.ts`,
  checked by `shared/fixtures/filters.json`): the panel's "Filters" area, and
  an open article's filter button, show rows of chips: the sections first
  (each led by a link icon), then one row per group of topics; each row is a
  single line that scrolls sideways, its ends fading where more chips lie. The
  panel's rows cover the view's articles with counts; an article's cover only
  it, without counts, and turn chips off in the article's own feed, in every
  view.
  - *Topic groups:* categories are grouped by RSS `<category domain>` / Atom
    `<category scheme>`; no scheme (and JSON Feed tags) is the plain group, as
    is a scheme the view's articles use for only one distinct topic. A topic
    under two schemes appears once, in the group covering more articles (then
    the later scheme in code-unit order). Groups are unnamed and ordered by how
    many articles they cover (then by scheme); chips by count, then name. Every
    topic is kept, one on a single article too.
  - *Name order:* wherever topics or sections go by name, they follow
    `compareNames` (`shared/src/names.ts`, ported to Kotlin): accents and
    capitals ignored, then capitals ignored, then as written, each in UTF-16
    code-unit order, so every platform orders them alike (a locale's collation
    orders punctuation such as `7-1` and `7.1` differently from one engine to
    the next).
  - *Sections:* an article's address is its `<source url>` when the feed gives
    one, else its link; its site is the host without a leading `www.`. Worked
    out when shown, per feed from the feed's stored articles in the view (read
    ones too). The feed's own site is the site of its site address when one of
    those articles is on it, else the site of more than half of them, else
    none. An article on another site has its site as its only section (so
    Hacker News shows each link's site). Sections of articles on the feed's
    own site come from the path: the last part, parts with a digit
    and English month names and abbreviations are dropped (parts are
    lower-cased and percent-decoded first); a part counts only when two of
    those articles have it at that place under the same parents; leading
    parts all of them share are skipped; each level that splits them gives a
    chip (`us`, `us/politics`). In the panel a section is
    followed by those under it. Turning one off stores its full place
    (`nytimes.com/us/politics`) in `offTopics` as `section:{place}`, and hides
    every article whose own place (site, then all its kept path parts) is that
    place or lies under it. Turning a section off clears stored sections under
    it; tapping an off section whose parent is off turns the parent back on.
  - *Article filters:* the article's bar has a filter button (hidden when the
    article has no chips, and in Starred), with an accent dot while any of its
    chips is off. On a phone it opens a sheet over the dimmed article (a
    handle, the filter icon and "Filters", then the rows), closed by dragging
    it down, tapping outside it, Escape or (Android) Back; on a wide screen a
    box below the button, closed by clicking outside it or Escape. Toggling
    there holds the list as toggling a topic from an article does.
- **Managing feeds and groups:** a feed's panel has its name (rename), a group
  field (type a name, with the existing groups suggested; empty for no group) and
  Unsubscribe; a group's
  panel has its name (renaming to an existing name merges the two) and Delete
  group, which leaves its feeds in no group. Adding a feed opens in the same
  detail column, as a full page on a phone, not as a pop-up. A renamed feed keeps
  its name when the feed's own title changes.
- **Feed search and discovery** (`shared/src/resolve.ts`): the add panel takes
  any address or other text. An address is tried as a feed, then what the
  service is known to offer, then feed links in the page, then common paths.
  Known patterns: YouTube channels and playlists, Reddit, GitHub releases and
  commits, Substack and other publications at `/feed`, Medium, Tumblr, Bluesky
  profiles, Mastodon profiles. YouTube `@handle` pages are found through their
  page link. Any other text searches Feedly's public feed search through the
  extension (a dependency to watch: it is not a documented open API and the
  query goes to Feedly). A result listed at plain http is tried at its https
  address before it is shown (see https only), so searching can contact the
  sites of up to eight results the person never picked.
- **OPML import:** drop a file on the panel or choose one; an "Add to group"
  field above it, the same type-or-pick field as a feed's group, puts all the
  imported feeds in the group named (made if new); left empty ("Folders from
  the file") it keeps the file's own folders;
  unusable addresses are skipped; plain http feeds go as https only (see https
  only) and the panel counts those left out; it says when a file lists nothing
  or nothing new. A file's `htmlUrl` is kept as the feed's site, and written
  back on export.
- **Feed pictures:** the feed's own icon, else the site's `/favicon.ico`, else a
  letter tile. The sidebar rows keep one icon column in both states.
- **Refreshing:** the Reader name goes to All items and checks every feed, as
  does `Shift R`; clicking the row of the view you are in, the `r` key and pulling
  the list down from its top or up past its end on a phone check the feeds of that view, as does the
  Refresh bar that ends every non-empty list on a wide screen (shown once every row is drawn);
  there is no Refresh button in the bars. Opening
  the app checks every feed, those past due first, behind the loading screen
  and then in the background: nothing turns, the logo does not pulse, the
  list keeps its rows and Refresh stays usable. While a
  refresh runs the list keeps exactly the rows it shows, read ones included,
  whatever arrives or changes (checks, the account's changes, its
  settings): no row appears, moves or goes. When the last refresh under way
  ends, read articles go, the lists take in everything in the same step, so an
  empty list never shows in between, and the list goes back to its
  top. Changing view or unread only lets the list go at once. On a phone the
  list shows a turning marker until it ends, at the top, or at the end for a refresh
  asked for by a pull past the end. Only a refresh the person asks for shows: an import's
  first check of its feeds runs behind the loading screen, and every other
  check and every change from the account lands unseen.
- **Show filtered:** a funnel button in the list's bar, only while the view's
  filters (words, topics, sections) hide an article it would otherwise list.
  Pressed, it fills in and the hidden articles join the list in place, faded;
  pressed again, or on changing view, they go.
- **Unread only:** one switch for the whole app, on by default: the list's bar (at the bottom
  on a phone) has a Show read button, an eye that is pressed (accent color, open eye) while read
  articles show and muted (eye struck through) while they are hidden. While they are hidden,
  every feed and group (not Starred) lists only unread articles, and the sidebar leaves out
  feeds with nothing unread (the one you are viewing stays). Changing view closes the open article. A failed feed is not
  colored: after two failures in a row a small muted marker appears, with the
  reason in the feed's panel and in a band at the top of its list.
- **Reading font:** Literata (the default) or Public Sans, chosen in every view's
  panel and applied everywhere. It sets article text, article titles and the
  large page headings; the rest of the interface is always Public Sans, and
  counts, bylines and code use the system monospace. It is kept on the device
  only (`h-reader:reading-font` in the web's local storage, the `reader` shared
  preferences on Android, both `literata` or `public-sans`) and is not synced.
  The web serves both fonts from the app's own site (fontsource variable
  weights, upright and italic; the browser fetches only the scripts and styles
  a page uses), so every script fontsource offers (Latin, Cyrillic, Greek,
  Vietnamese) is covered. Android bundles both, upright and italic, cut with
  fonttools from Google Fonts' variable files by `android/scripts/cut-fonts.sh`
  (pinned sources; run it again to remake `res/font`): weights 400 to 800,
  Literata's optical size fixed at 12 pt, and Literata kept to Basic Latin,
  Latin-1, Latin Extended-A and B, Vietnamese, combining marks, general
  punctuation, currency signs, modern Greek and the Cyrillic of Russian,
  Ukrainian, Belarusian, Bulgarian, Serbian and Macedonian (Public Sans has
  Latin only and keeps every glyph). Polytonic Greek, other Cyrillic, and
  Greek and Cyrillic in Public Sans fall back to the system font. The iPhone
  app bundles Android's cut files. Its interface is the system font (San
  Francisco), as iOS's own apps are; the reading font sets the same things.
- **Speed:** the list draws only the first 60 rows and more as the end nears;
  sorting and the word and topic filters are computed once per change, not per
  toggle. The view's topic and word counts, and the topic order each row
  looks its topics up in, are worked out once per view and kept while only
  read or starred marks change. With 20,000 articles, toggling unread only takes about 60 ms, all on
  the main thread.
- **Reading state:** opening an article does not mark
  it read, leaving it does; while it is open its read button already shows it
  as read ("Mark as unread"). Pressing it then only stops leaving from marking
  it read (nothing is saved or synced), and the button offers "Mark as read",
  which marks it read at once. An article already read when opened is marked
  unread at once and stays unread on leaving. The `m` key and the open
  article's card in the list work the same way. Read articles, here or on another device, stay
  listed until the view changes;
  stepping past either end closes the article.
- **Sidebar order:** groups come first, then loose feeds; each list is ordered by
  unread count (most first), then working before failing, then by name; the feeds inside a group
  follow the same rule, and a group counts as failing only when all of its feeds
  do. The `[` and `]` keys follow the same order. The order is worked out when
  the loading screen lets the person in and again after each refresh they ask
  for (not after the checks made on opening), and holds in between; counts
  still update live, and feeds added later go after the rest.
- **Loading logo:** the sidebar logo pulses while feeds refresh at the
  person's request or a feed is being added (not with reduced motion).
- **Loading screen:** while what is loading can still change the lists, an
  opaque screen covers the app and takes every tap, key and swipe (Back still
  leaves the app from the list on Android): at opening, while stored data is
  read (and, on the web, the extension is found and what it fetched while the
  app was closed is taken in), and until the feeds past their due time have
  been checked or 1 s has passed, whether or not the list would open empty; while the account's data arrives, with or
  without the extension, at opening when signed in and after signing in or answering what becomes of this device's feeds, until
  its feeds and settings have come from the server, the entry listener's first
  changes from the server (not the device's own saved copy, whose read marks may
  be out of date) are stored and the first pass has the last 90 days (sync offline,
  failing or waiting for a choice does not hold it); and after an import,
  until its feeds' first check is in. It has no moving logo for its first 300 ms, so an
  instant load shows none, then shows the turning logo for at least 700 ms: until then it is
  blank, except as the Android and iPhone apps open, when it shows the still logo the system's
  splash (or launch) screen does (see below);
  after 15 s it lets the person in whatever is still loading, which goes on
  unseen. Each time it lets the person in, the lists are settled: the article
  list and the sidebar take in everything that has arrived and the sidebar
  order is worked out again. The screens draw a state worked out off the main thread
  on Android and the iPhone, so there the loading screen also stays until the settled lists are
  what is drawn (`covers`); it then fades. The state machine is `web/src/lib/load-gate.ts`
  and `android/core/.../LoadGate.kt`, with the same timing and tests.
- **Splash screen:** the apps open without a seam: the system's splash screen shows
  the still logo, the loading screen takes over with the same logo at the same size and
  place, its arcs set off from that pose once the load is slow, and it fades into the filled
  list; a quick load goes from the still logo straight to the fade. On Android 12 and later the
  system draws the icon 160 dp across in the device's icon shape, over it the 108-unit launcher
  foreground at 240 dp, and Android 8 to 11 get the same from a window background
  (`drawable/splash.xml`); `SplashLogo` draws it again with the shape the device gives. The
  app drops Android's own splash exit fade, and holds its loading screen, still, until
  the splash screen is gone. The iPhone's launch screen shows the logo 56 points across
  (`LaunchLogo`). With animations off the logo stays still.
- **No pop-in:** once the person is in, articles and feeds that arrive in the
  background (checks, the extension's drains, WorkManager, the account) wait
  for the lists to be settled: the article list takes them in when the view
  changes, unread only is switched, or a refresh the person asked for ends; the
  sidebar when unread only is switched or such a refresh ends. A feed the
  sidebar does not list (nothing unread under unread only) stays out when its
  articles arrive, and an article read on another device stays listed until
  the view changes, as one read here does; read articles go when the loading
  screen lets the person in, before the list is seen, and when a refresh ends,
  in the same step as what it brought comes in. An empty list
  waits like any other, so it never opens empty and then fills: what arrives shows
  after the next refresh, or when the view changes. So does what a refresh did not wait for
  (feeds left to the background, slow ones tried again), so nothing appears after the
  turning marker stops. Only a sidebar that lists no feed takes in what arrives. A feed the person
  adds shows at once. Unread counts still change as marks and articles arrive.
- **Refresh dot:** a small accent dot on the sidebar logo and on the logo in the
  phone list's bottom bar ("Some feeds are due for a check") says a refresh would help: a feed's
  scheduled check is more than 30 minutes late (`OVERDUE_MS`, twice the shortest
  wait, so the background timer normally gets there first) and nothing is
  checking feeds. It is worked out from the earliest next check, one pass per
  change and one timer, and clears once a refresh has saved the late feeds. The
  web learns each feed's next check, and whether the extension is checking, from
  its drain replies.
- **First run:** with no feeds, the reader asks for a first feed and, below
  that, offers sign-in ("Already use Reader?", "Sign in to sync your feeds" and
  the Google and Apple buttons of the account screen), for someone whose feeds
  are in an account. Signed in, it shows the sync status instead until the
  account's feeds have come from the server; an empty account, or sync that is
  offline or failing, gets the add prompt.
- **Always a view:** the app opens on the last feed or group used and falls back to
  All items when it is gone.
- **Dates:** an article takes its date from `pubDate`, `dc:date`, `published`,
  `issued`, `created`, `updated` or `modified`, with common time zone names read
  correctly. When a feed gives none, the article shows no time (it is placed by when
  it was first seen) rather than the time of the fetch.
- **Pictures:** an article with no image shows as text only. An image's title or
  longer alt text is shown under it, since web comics hide jokes there. With an
  article open, the app fetches ahead up to four pictures of each article on
  either side (the lead picture, then the body's first, as the sanitizer keeps
  them), unless the browser asks to save data or Android's Data Saver is on; the
  web fetches them without a referrer and at low priority. What is ready, the article
  just left included, is kept until it is more than two rows from the open one,
  and a picture still wanted is never fetched again, so swiping back and forth
  never shows a blank page or a page that changes size. The lead picture is
  the feed's own (Media RSS image contents and image enclosures before
  thumbnails, then those in Media RSS groups; JSON Feed's `image`), given up
  for a later one only when both widths are known and the later is wider, the
  body's first picture coming last as its largest `src` or `srcset`
  candidate (`shared/fixtures/images.xml`). The list and the article both use
  that largest picture; the article shows no separate lead picture when the
  body already shows it at any of its candidates. Pictures are never shown wider than their
  own size (one picture pixel to one CSS pixel or dp) nor scaled down by the
  app. The web keeps `srcset`, `sizes` and `<picture>` sources for the browser
  to choose from; Android, which cannot, loads the largest candidate among the
  image's `srcset` and its `<picture>`'s sources that have no `media` and a
  type every Android version shows.
- **One open article:** the reader's state alone says which article is open. The pager on
  the phone apps opens another only when the person's own swipe ends on it, and
  otherwise goes, by article and not by position, to the one that is open, once what it draws
  has caught up with the state (`PageTurns` in both cores). The web shows whatever
  is open and has nothing to follow.
- **Star and share:** the article's button is "Star", a status that fills when set.
  Share uses the device's share sheet where the browser has one, and otherwise
  copies the link.
- **Not supported:** Instagram, X and Threads publish no feeds and are left out.
  Telegram public channels have only a web preview page, which is not read:
  such readers break when the site changes.
- **Navigation:** one page app; the extension plays the part a service worker does
  for a PWA (fetching, schedule, background). On a phone the list's bottom bar starts with one button, the
  logo, the view's name and a small up-and-down chevron ("Show feeds"), that opens the
  feed list over the articles, as does a swipe in from the left edge on the web (the Android app opens it only from
  the button, since a sideways swipe on a card marks it read); moving between the article list and an article
  adds browser history entries, so Back steps out. On Android, Back on the article list
  leaves the app, Back with the feed list open closes it, and Back from an article or a
  panel returns to the list.
- **Bars (phone):** every screen puts its controls in a bar at the bottom, where a
  thumb reaches them (Material's bottom app bar on Android, the same bar on the web,
  above the home indicator and the keyboard). The list has the button that opens the feed
  list (the logo, which carries the refresh dot and broadcasts its waves while feeds
  are checked, still when the system or browser turns motion off; the view's name,
  cut short with an ellipsis when long; and a small chevron), show filtered (only while filters hide something), show read, view settings
  and mark all as read (dimmed and off, for screen readers too, while the view has
  nothing unread, empty or not; `Shift A` then does nothing); the article has Back, filters (when it has any), star,
  read, share and open the original, which on a phone appear only there; view settings,
  add feed and sync have Back and the screen's name. On Android the bars slide away while
  scrolling down and come back on the way up, on every new screen or article, and
  whenever the article is at its top or end (as when it is too short to scroll), sliding
  back in then as it does after a scroll; there every scrolling screen ends with
  room for the bar's full height and a margin, the same whether the bar is shown or
  not, so the end clears the bar and there is room to scroll back up and bring it back.
  The web's bars always show and sit below the content, so it needs no such room. Wide
  screens keep the bars at the top.
- **Gestures (phone):** swipe a card sideways to mark it read or unread; swipe an
  article left or right and it slides to the next or previous one in the list's order
  (a pager on Android; on the web a swipe of at least 90 pixels steps); a swipe of at
  least 96 pixels (96 dp on Android) of finger travel past the first or last article
  slides the article off and closes it, as stepping past either end does with the
  keys, while a shorter one springs back; a one-finger drag of at least 96 pixels (96 dp) of
  finger travel on past the article's top or end, started with it already there,
  closes it, so a scroll that merely reaches the edge does not. Both are pulls, with
  the same feedback, sideways for the swipe. During the pull the
  article follows the finger less and less (moved `160 × (1 − e^(−travel / 160))`,
  the same function on both, `pullStretch`, in place of the browser's own
  overscroll); a round marker with an arrow, the one pull to refresh shows (Material's
  pull to refresh indicator on Android: its 40 dp raised circle and colors; on the web
  the list's own pull marker), fades and grows in, centered in the gap at that
  edge and pointing the way of the pull, and turns over, in the accent color, once letting go would close
  the article, which screen readers hear as "Release to close", with a short haptic
  tick each time the pull crosses that point, either way (Android's gesture
  threshold feedback; on the web a 10 ms `navigator.vibrate` where the browser has
  it, as Chrome on Android does, and nothing elsewhere). Letting go
  past it slides the article on off the way it was pulled and closes it; short of
  it, it springs back. With motion turned off the article stays put and only the
  arrow shows the pull. Pull down at the top of the
  list to check the view's feeds (Material's pull to refresh on Android, the same
  marker on the web), with the same tick each time a finger's pull crosses the point
  where letting go checks them. Pulling
  the list up past its end, started with it already there (on the web with every row
  drawn), checks them too, built as the article's pull is: the same distance (96),
  `pullStretch`, marker below the list's end turning over at that point ("Release to
  refresh"; on Android, Material's pull to refresh indicator as at the top, coming up
  from the end and centered in the gap once there), tick and spring back; letting go past it checks the feeds as pulling down
  does, and the marker then turns there until they are checked. While they are being
  checked neither pull does anything (no stretch, marker or tick; the list scrolls as
  usual and the turning marker stays where it is), and a refresh starting midway ends
  a pull, which springs back.
- **Screen changes (phone):** the article and the other detail screens slide in
  from the end over the list, which shrinks a little and dims under them (300 ms,
  Material's standard easing). Leaving for the list, by Back, the bar's Back, a
  swipe past either end or a pull past the top or end, the screen slides off,
  toward the end for Back and on the way a drag sent the article, while the list
  comes back up under it, at its scroll position and with the article just left in
  full view (on Android). On Android a pager's
  articles fade a little as they slide; one detail screen replacing another fades
  through. Nothing moves when the system turns animations off or the browser asks
  for reduced motion. The web plays the same entrances when a pane is shown; the
  pane going away disappears at once, except an article swiped or pulled off, which slides.
- **End of list:** on a phone a list ends with its last card; pulling up past it
  checks the feeds (see Gestures). Screen readers still have a way: on Android the
  list has a "Refresh" accessibility action, and on the web the "Refresh" bar below
  stays for them and for the keyboard, unseen until focused. On a wide web screen
  the last row of a list that has articles is that full-width "Refresh" bar,
  tappable anywhere across it, that checks the view's feeds as pulling down does;
  while they are checked it keeps its label, is disabled and its icon turns (still
  when the browser turns motion off). A list with no articles shows only an
  empty tray in thin gray outline, read out as "Nothing here".
- **Sidebar:** a brand header (the icon and "Reader") stays in place while the
  sidebar collapses to an icon strip, which opens over the list when hovered; icons
  and rows keep their positions so the change is a smooth width and fade.
  Below the feeds, in this order: a "Contact us" row that opens the contact
  page, shown signed in or not on every layout so contact details are easy to
  find in the app; a "Feedback" row that opens GitHub issues; the sync row; and
  Add feed.
- **Info pages:** the privacy policy, the terms and the contact page open inside
  the app on every surface, each with a button beside its title (in the bottom
  bar on a phone) that opens the same page on the web. Links between them stay
  in the app; other links open outside it. The policies' text is written once,
  in `shared/policy/`, which the web pages and the Android app both show. The
  contact page and the account's links (Privacy, Terms, Contact, Feedback) link
  to GitHub issues for feedback.
- **Account picture:** when signed in, the sidebar's sync row and the account
  card show the Google account's picture in a round avatar (asked for at 96
  pixels, https only, without a referrer), with the email's first letter until
  it loads and instead when there is none (Apple gives none) or it fails. When
  Apple hides the email or gives none, the letter is the name's, and with no name
  either it is a person. The status dot sits on
  it. The picture's address comes with the sign-in and is not stored apart
  from it.
- **Icon:** built on the feed symbol: a navy tile with an orange dot, a white
  inner arc and a light-blue outer arc. Files: `design/icons/logo.svg` (the source; `bun scripts/icons.ts` in
  `web/`, `bun icons` in `extension/` and `apple/Config/make-icons.sh` make the PNGs from it; the
  iPhone icon has dark and tinted forms on black),
  `web/src/lib/components/logo.svelte`, the Android launcher vectors.
- **Store build:** `bun pack` in `extension/` builds `reader-extension.zip`
  from `manifest.json` as it is, which lets in only the published site. `bun export` builds "Reader
  (dev)" for loading unpacked: `manifest.dev.json` adds localhost and a `key` of its own, so it has
  its own id and installs beside the store's; the web app talks to it under `bun dev`.

## Cost

Firestore prices in us-central1, read from Google's pricing page: reads $0.03,
writes $0.09, deletes $0.01 per 100,000; storage about $0.15 per GB-month. Free
daily quota: 50,000 reads, 20,000 writes, 1 GiB stored. The figures below are my
arithmetic from those prices, with 100 feeds and 100 new items a day per user,
2.5 devices per user, 90 days kept.

| Users | Entry writes | Body writes | Reads (checks and syncing) | Storage | About, per month |
| --- | --- | --- | --- | --- | --- |
| 1,000 | 3M | 0.4M | 12M | 14 GB | $10 |
| 10,000 | 30M | 3.6M | 120M | 150 GB | $100 |
| 100,000 | 300M | 20M | 1.2B | 1.5 TB | $1,000+ |

The table assumes 90 days, but forever is the default, so storage keeps growing
by the amounts in the History section every year. Writes and reads stay as shown.

Levers if it grows: keep fewer days, store an excerpt and load full text from the
original site, pack a day of one feed's entries into a single document, make
sync a paid tier.

Billing of a create that fails because the document exists is not stated in
Google's pricing page, so the design never relies on it: always read first. Run
real traffic against a test project and read the billing report.

## Risks

- Feeds with full text in the feed versus summary only: the reader needs a
  readability fallback that fetches the page, which also needs cross-site access.
- Feed URLs and reading history sit in Firestore under the user's id; the
  privacy policy must say so.
- Per-user writes mean a heavy user costs about $0.01 a month; a user who
  subscribes to hundreds of busy feeds costs far more. Cap items per feed per day.

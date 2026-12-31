import Foundation

/// Words the interface shows, the same as the web's `copy.ts` and Android's `strings.xml`.
enum Copy {
  /// The app's name.
  static let appName = "Reader"
  /// The built-in view of every article.
  static let allItems = "All items"
  /// The built-in view of starred articles.
  static let starred = "Starred"
  /// The feed list's title.
  static let feeds = "Feeds"
  /// Marks every article of the view read.
  static let markAllRead = "Mark all as read"
  /// Marks an article read.
  static let markRead = "Mark as read"
  /// Marks an article unread.
  static let markUnread = "Mark as unread"
  /// Unread articles in a view.
  static func unread(_ count: Int) -> String { "\(count.formatted()) unread" }
  /// An unread article in the list, for screen readers.
  static let unreadMark = "Unread"
  /// Opens the add-feed screen, and adds the feed typed there.
  static let addFeed = "Add feed"
  /// Label of the address or topic field.
  static let findFeed = "Feed address or topic"
  /// What the address field takes.
  static let findHint =
    "Paste a feed or website address, or type a topic such as cooking to search."
  /// The add button while a search runs.
  static let searching = "Searching…"
  /// The add button while a feed or file is being added.
  static let adding = "Adding…"
  /// A search found nothing.
  static let noResults = "Nothing found."
  /// How many follow a search result.
  static func subscribers(_ count: Int64) -> String { "\(count.formatted()) subscribers" }
  /// Heading of the import part of the add screen.
  static let importTitle = "Import from another reader"
  /// What to import.
  static let importBody = "Choose the OPML file exported from your old reader."
  /// Label of the group field for imported feeds.
  static let importGroupLabel = "Add to group"
  /// What the import group field says while empty, which keeps the file's groups.
  static let importKeepFolders = "Folders from the file"
  /// Button that picks an OPML file.
  static let importChoose = "Choose an OPML file"
  /// Plain http feeds in an imported file that have no https version, so were left out.
  static func importSkippedHttp(_ count: Int) -> String {
    count == 1
      ? "Skipped 1 http feed with no https version."
      : "Skipped \(count.formatted()) http feeds with no https version."
  }
  /// Button that saves the feed list as an OPML file.
  static let exportOpml = "Export as OPML"
  /// An imported file lists no feeds.
  static let importNone = "That file does not list any feeds."
  /// An imported file lists only followed feeds.
  static let importNothingNew = "You already follow every feed in that file."
  /// The chosen file could not be read.
  static let importFailed = "Could not read that file."
  /// The OPML export could not be saved.
  static let exportFailed = "Could not save the file."
  /// The switch that lists read articles too.
  static let showRead = "Show read"
  /// The button that lists the articles the filters hide.
  static let showFiltered = "Show filtered articles"
  /// First run: the heading.
  static let emptyTitle = "Add your first feed"
  /// First run: what to do.
  static let emptyBody =
    "Paste a feed address, search for a topic, or import a list from another reader."
  /// A list with no articles.
  static let noEntries = "Nothing here"
  /// Checks the view's feeds.
  static let refresh = "Refresh"
  /// Said by the dot on the logo when feeds are overdue for a check.
  static let refreshSuggested = "Some feeds are due for a check"
  /// Opens the article's page on its site.
  static let openOriginal = "Open original"
  /// The view settings' title and button.
  static let settings = "View settings"
  /// Label of the sort choice.
  static let sortLabel = "Sort"
  /// Newest first.
  static let newest = "Newest"
  /// Oldest first.
  static let oldest = "Oldest"
  /// Label of the reading font choice.
  static let readingFontLabel = "Reading font"
  /// The reading font is one choice for the whole app, though it sits in each view's settings.
  static let readingFontHint = "Applies to every view."
  /// Shown when a late check probably missed articles while Background App Refresh is off for the
  /// app; its button opens the app's page in Settings.
  static let checksDelayed =
    "Background App Refresh is off, so articles may be missed. Turning it on fixes this."
  /// The button on that message.
  static let openSettings = "Settings"
  /// The Literata reading font.
  static let fontLiterata = "Literata"
  /// The Public Sans reading font.
  static let fontPublicSans = "Public Sans"
  /// Heading of a view's words.
  static let rulesLabel = "Words"
  /// New words hide matching articles.
  static let actionHide = "Hide"
  /// New words keep only matching articles.
  static let actionOnly = "Only show"
  /// Placeholder of the word field.
  static let addPhrase = "Add a word or phrase, then press Enter"
  /// Button that removes one word, for screen readers.
  static func removeWord(_ word: String) -> String { "Remove \(word)" }
  /// How words match.
  static let filterHint =
    "Words match whole words in the title or summary, ignoring capitals and spacing."
  /// Label of a row of topic chips, for screen readers.
  static let topics = "Topics"
  /// Label of the row of section chips, for screen readers.
  static let sections = "Sections"
  /// Heading over a view's sections and topics, and the article's filter button and sheet.
  static let filters = "Filters"
  /// A filter chip that is off in only some of the view's feeds, for screen readers.
  static let filterMixed = "Off in some feeds"
  /// The article's filter button while any of its sections or topics is off, for screen readers.
  static let filtersSomeOff = "Filters, some turned off"
  /// How the filter chips work.
  static let filtersHint =
    "Select a section or topic to turn it off. Articles in a turned-off section, or with a turned-off topic, are hidden."
  /// Label of the name field.
  static let nameLabel = "Name"
  /// Label of the group field.
  static let groupLabel = "Group"
  /// What the group field says while empty.
  static let noGroup = "No group"
  /// How the group field works.
  static let groupHint =
    "Type a group name, or pick one you already have. Clear it to take the feed out of its group."
  /// Deletes a group.
  static let deleteGroup = "Delete group"
  /// What deleting a group does.
  static let deleteGroupHint = "The feeds in this group stay in your list, with no group."
  /// Removes a feed.
  static let unsubscribe = "Unsubscribe"
  /// Stars an article; a status that fills when set.
  static let star = "Star"
  /// Shares an article's link.
  static let share = "Share"
  /// Goes back.
  static let back = "Back"
  /// Closes a sheet.
  static let done = "Done"
  /// What the logo in the feed list does, for screen readers.
  static let goHomeHint = "Goes to All items and checks every feed."
  /// A group whose feeds show, for screen readers.
  static let expanded = "Expanded"
  /// A group whose feeds are hidden, for screen readers.
  static let collapsed = "Collapsed"
  /// Steps to the previous article.
  static let previousArticle = "Previous article"
  /// Steps to the next article.
  static let nextArticle = "Next article"
  /// Said once an article is pulled far enough past either end that letting go closes it.
  static let releaseToClose = "Release to close"
  /// The sync section's title.
  static let syncHeading = "Sync"
  /// Signed out: what signing in does, and that it is optional.
  static let syncExplain =
    "Optional. Sign in to keep your feeds and what you have read the same on every device. Use the same sign-in on each one."
  /// The sync row while signed out.
  static let syncSignIn = "Sign in"
  /// Starts Google sign-in; Apple's button brings its own words.
  static let syncContinueGoogle = "Continue with Google"
  /// First run: offered to someone whose feeds are in an account.
  static let firstRunSignInLine = "Already use Reader?"
  /// First run: what the sign-in buttons are for.
  static let firstRunSignIn = "Sign in to sync your feeds"
  /// Signs out and clears the device.
  static let syncSignOut = "Sign out"
  /// Below that button: what signing out does.
  static let syncSignOutNote =
    "Clears your feeds and articles from this device. They stay in your account."
  /// Asked when signing out while changes could not be sent.
  static let syncUnsent = "Some changes on this device have not reached your account."
  /// Below that: what signing out would do.
  static let syncUnsentLoses = "Signing out now loses them."
  /// Keeps the account signed in, and the changes on their way.
  static let syncStay = "Stay signed in"
  /// Signs out all the same, losing those changes.
  static let syncSignOutAnyway = "Sign out anyway"
  /// Before the signed-in account's email address.
  static let syncSignedInAs = "Signed in as"
  /// In place of the line above when Apple gave neither an email address nor a name.
  static let syncSignedInApple = "Signed in with Apple"
  /// Heading of the list of sign-ins connected to the account.
  static let syncSignIns = "Ways to sign in"
  /// A Google account, in that list.
  static let syncGoogle = "Google"
  /// An Apple Account, in that list.
  static let syncApple = "Apple"
  /// Beside a sign-in that opens the account.
  static let syncConnected = "Connected"
  /// Below that list.
  static let syncSignInsNote = "Either one opens this account."
  /// Connecting a sign-in did not work.
  static let syncConnectFailed = "Could not connect it. Try again."
  /// The Google account to connect already opens another Reader account.
  static let syncGoogleInUse =
    "That Google account already has its own Reader account, so nothing changed. To use it, sign out and sign in with Google. To connect it here instead, first sign in with it at"
  /// The Apple Account to connect already opens another Reader account.
  static let syncAppleInUse =
    "That Apple Account already has its own Reader account, so nothing changed. To use it, sign out and sign in with Apple. To connect it here instead, first sign in with it at"
  /// The email address of the sign-in to connect belongs to another Reader account.
  static let syncEmailTaken =
    "The email address of that sign-in already belongs to another Reader account, so nothing changed. To connect it here, first sign in to the other account at"
  /// The delete page's address, as a link after any of those three.
  static let deletePageLink = "reader.hafa.cc/delete"
  /// After that link.
  static let syncInUseSteps = "and delete that account."
  /// Status while sync starts and the account is being checked.
  static let syncConnecting = "Connecting…"
  /// Status while changes are being sent or the account is being read.
  static let syncSyncing = "Syncing…"
  /// Status when everything is sent and received.
  static let syncSynced = "Synced"
  /// Status when offline; changes wait and go out later.
  static let syncOffline = "Offline"
  /// Status when the account refused a read or write.
  static let syncError = "Sync error"
  /// While articles older than 90 days are still loading on a new device.
  static let syncLoadingOlder = "Older articles are still loading."
  /// Label of the retention choice.
  static let retentionLabel = "Keep synced articles"
  /// What the retention choice does.
  static let retentionNote =
    "Older articles are removed from your account only, never from this device."
  /// Keep 30 days.
  static let retention30 = "30 days"
  /// Keep 90 days.
  static let retention90 = "90 days"
  /// Keep a year.
  static let retention365 = "1 year"
  /// Keep everything.
  static let retentionForever = "Forever"
  /// Sign-in did not work.
  static let syncSignInFailed = "Sign-in did not work. Try again."
  /// Google sign-in was refused because its email address belongs to an account that signs in with
  /// Apple; Firebase refuses it only that way around.
  static let syncEmailInUse =
    "That email address already has a Reader account. Sign in with Apple, then connect Google on this screen."
  /// This build has no sign-in settings, so sign-in is not offered.
  static let syncUnavailable = "Sign-in is not set up in this build of Reader."
  /// Status while signing in waits for what to do with this device's feeds.
  static let syncWaiting = "Waiting for you"
  /// Asked when signing in on a device with feeds the account lacks.
  static func syncMissingFeeds(_ count: Int) -> String {
    count == 1
      ? "This device has 1 feed that is not in your account."
      : "This device has \(count) feeds that are not in your account."
  }
  /// Merges this device's feeds and reading into the account.
  static let syncAddLocal = "Add them to my account"
  /// Replaces this device's feeds and reading with the account's.
  static let syncRemoveLocal = "Remove them"
  /// Signs the account out again and keeps this device as it is.
  static let syncCancelSignIn = "Cancel sign-in"
  /// Starts deleting the signed-in account.
  static let syncDeleteAccount = "Delete account"
  /// The same button once pressed, asking for a second press.
  static let syncDeleteConfirm = "Press again to delete your account"
  /// What deleting the account does.
  static let syncDeleteHint =
    "Deletes your feeds, reading and settings from your account, then signs out. This device keeps its copy."
  /// While the account is being deleted.
  static let syncDeleting = "Deleting…"
  /// Deleting the account did not work.
  static let syncDeleteFailed = "Could not delete the account. Try again."
  /// Everything synced is deleted but removing the account itself did not work, so the person is
  /// signed out.
  static let syncDeleteUnfinished =
    "Your synced data is deleted, but the account itself is not. Sign in and delete it again."
  /// The account is deleted, but Apple could not be told to forget the app.
  static let syncAppleStillListed =
    "Your account is deleted, but Apple still lists Reader. To remove it, open Settings, tap your name, then Sign in with Apple, then Reader."
  /// Link to the privacy policy.
  static let privacy = "Privacy"
  /// Link to the terms of service.
  static let terms = "Terms"
  /// Link to the contact page.
  static let contact = "Contact"
  /// The feed list's row that opens the contact page, and that page's title.
  static let contactUs = "Contact us"
  /// Link to the issues on GitHub, for feedback.
  static let feedback = "Feedback"
  /// Link to the source code on GitHub.
  static let source = "Source code"
  /// The privacy policy's title.
  static let privacyTitle = "Privacy policy"
  /// The terms of service's title.
  static let termsTitle = "Terms of service"
  /// Opens the same page on the web.
  static let openOnWeb = "Open on the web"
  /// The contact page's first line, before the email address.
  static let contactBody = "Questions, problems or requests about Reader? Write to us at:"
  /// Copies the support address.
  static let contactCopy = "Copy the address"
  /// The contact page's feedback line, before its link.
  static let contactFeedback = "Found a bug or have an idea? Share feedback"
  /// The feedback link on the contact page.
  static let contactFeedbackLink = "on GitHub"
  /// The contact page's source code line, before its link.
  static let contactSource = "Reader is open source; read the"
  /// The source code link on the contact page.
  static let contactSourceLink = "source code on GitHub"
  /// The contact page's line on deleting the account, before its link.
  static let contactDelete = "To delete your account, use the"
  /// The delete account link on the contact page.
  static let contactDeleteLink = "delete account page"
  /// The contact page's line on what is stored, before its link.
  static let contactPrivacy = "What Reader stores, and where, is in the"
  /// The privacy policy link on the contact page.
  static let contactPrivacyLink = "privacy policy"
  /// Problem: the site did not answer.
  static let errorNoAnswer = "The site did not answer."
  /// Problem: only https addresses can be added.
  static let errorNotHttps = "Only https addresses can be added."
  /// Problem: the feed redirected away from https.
  static let errorNotHttpsFeed = "The feed is not on https."
  /// Problem: a plain http address was typed.
  static let errorHttpRefused = "Reader can't add http addresses. Try https instead."
  /// Problem: a followed feed is at plain http with no https version.
  static let errorHttpFeed = "This feed's address is http, not https, so Reader can't fetch it."
  /// Problem: the address is not a feed.
  static let errorNotAFeed = "That address is not a feed and does not point to one."
  // The problems below, after a check, are worded in `shared/src/check.ts`.
  /// Problem: the site answered with another status.
  static func errorStatus(_ status: Int) -> String { "The site answered \(status)." }
  /// Problem: 401 or 403.
  static let errorRefused = "The site refused to let Reader read it."
  /// Problem: 404 or 410.
  static let errorMissing = "Nothing was found at that address."
  /// Problem: 429.
  static let errorTooMany = "The site asked Reader to slow down."
  /// Problem: a 5xx.
  static let errorSiteTrouble = "The site is having trouble."
  /// Problem: the answer was not a readable feed.
  static let errorUnreadable = "The site answered, but not with a readable feed."
  /// Title when the app cannot open what it saved on the device.
  static let storeFailedTitle = "Your feeds could not be loaded"
  /// Below that title: nothing was changed, and what to do.
  static let storeFailedBody =
    "Reader could not open what it saved on this iPhone, so nothing there was changed. Try again, or restart your iPhone if this keeps happening."
  /// Tries again to open what the app saved.
  static let tryAgain = "Try again"
}

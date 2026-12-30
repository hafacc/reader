/** Words the interface shows. */
export const copy = {
  allItems: "All items",
  starred: "Starred",
  markAllRead: "Mark all as read",
  markRead: "Mark as read",
  markUnread: "Mark as unread",
  unread: (count: number): string => `${count} unread`,
  /** iPhone app only: an unread article in the list, for screen readers. */
  unreadMark: "Unread",
  addFeed: "Add feed",
  findFeed: "Feed address or topic",
  findHint:
    "Paste a feed or website address, or type a topic such as cooking to search.",
  searching: "Searching…",
  /** The add button while a feed or file is being added. */
  adding: "Adding…",
  noResults: "Nothing found.",
  subscribers: (count: number): string =>
    `${count.toLocaleString()} subscribers`,
  importTitle: "Import from another reader",
  importBody: "Choose the OPML file exported from your old reader.",
  /** Label of the group field for imported feeds. */
  importGroupLabel: "Add to group",
  /** What the import group field says while empty, which keeps the groups the file has. */
  importKeepFolders: "Folders from the file",
  /** Plain http feeds in an imported file that have no https version, so were left out. */
  importSkippedHttp: (count: number): string =>
    count === 1
      ? "Skipped 1 http feed with no https version."
      : `Skipped ${count.toLocaleString()} http feeds with no https version.`,
  /** Someone typed something that is not a web address. */
  notWebAddress: "Only https addresses can be added.",
  /** An address being added got no answer at all. */
  noAnswer: "The site did not answer.",
  /** The browser extension that fetches feeds could not be reached. */
  extensionMissing: "The Reader extension is not installed.",
  /** An address being added answered with something other than a feed, and links to none. */
  notFeed: "That address is not a feed and does not point to one.",
  /** An address being added redirected away from https. */
  notHttps: "The feed is not on https.",
  /** Someone typed or pasted a plain http address. */
  httpRefused: "Reader can't add http addresses. Try https instead.",
  /** A followed feed whose address is plain http, with no https version found. */
  httpFeed: "This feed's address is http, not https, so Reader can't fetch it.",
  importDrop: "Drop an OPML file here, or choose one",
  /** Android and iPhone apps only: button that picks an OPML file. */
  importChoose: "Choose an OPML file",
  /** Button that saves the feed list as an OPML file. */
  exportOpml: "Export as OPML",
  importNone: "That file does not list any feeds.",
  importNothingNew: "You already follow every feed in that file.",
  /** The chosen file could not be read. */
  importFailed: "Could not read that file.",
  /** The OPML export could not be saved. */
  exportFailed: "Could not save the file.",
  showRead: "Show read",
  showFiltered: "Show filtered articles",
  emptyTitle: "Add your first feed",
  emptyBody:
    "Paste a feed address, search for a topic, or import a list from another reader.",
  extensionTitle: "Reader needs its browser extension",
  extensionBody:
    "Websites do not let a web page read their feeds, so the extension fetches them for you and keeps them current in the background.",
  installExtension: "Install from the Chrome Web Store",
  iosTitle: "Reader is not on iPhone or iPad yet",
  iosBody:
    "For now it works on Android and on a computer with Chrome, where its browser extension fetches your feeds.",
  /** Shown to Android browsers, which can't run the extension. */
  androidTitle: "Reader for Android is in beta",
  androidBody:
    "The web app needs a browser extension that Android can't run. The Android app is in testing on Google Play, and anyone can join.",
  /** Said before the beta button under the extension's install button. */
  onAndroid: "On Android?",
  /** Button and link that show how to join the Android beta. */
  joinBeta: "Join the Android beta",
  /** The beta steps' heading. */
  betaTitle: "Join the Reader Android beta",
  betaIntro: "The Android app is in testing on Google Play. Anyone can join:",
  /** The beta's first step, around its link to the Google Group. */
  betaGroupBefore: "Join the",
  betaGroupLink: "hafa-beta Google Group",
  betaGroupAfter:
    "with the Google account you use on Google Play. One group covers every hafa app; you still choose which to install.",
  /** The beta's second step, around its link to the testing page. */
  betaTestBefore: "Open",
  betaTestLink: "Reader's testing page",
  betaTestAfter:
    "on Google Play, tap Become a tester, then install from the Google Play link on that page.",
  betaAnywhere: "Both steps work from a phone or a computer.",
  noEntries: "Nothing here",
  refreshButton: "Refresh",
  /** Said by the dot on the logo when feeds are overdue for a check. */
  refreshSuggested: "Some feeds are due for a check",
  selectEntry: "Select an article",
  openOriginal: "Open original",
  settings: "View settings",
  sortLabel: "Sort",
  newest: "Newest",
  oldest: "Oldest",
  readingFontLabel: "Reading font",
  /** The reading font is one choice for the whole app, though it sits in each view's settings. */
  readingFontHint: "Applies to every view.",
  fontLiterata: "Literata",
  fontPublicSans: "Public Sans",
  rulesLabel: "Words",
  actionHide: "Hide",
  actionOnly: "Only show",
  addPhrase: "Add a word or phrase, then press Enter",
  /** Button that removes one word from a view's words, for screen readers. */
  removeWord: (word: string): string => `Remove ${word}`,
  filterHint:
    "Words match whole words in the title or summary, ignoring capitals and spacing.",
  /** Label of a row of topic chips, for screen readers. */
  topics: "Topics",
  /** Label of the row of section chips, for screen readers. */
  sections: "Sections",
  /** Heading over a view's section and topic chips, and the article's filter button and sheet. */
  filters: "Filters",
  /** The article's filter button while any of its sections or topics is turned off, for screen readers. */
  filtersSomeOff: "Filters, some turned off",
  /** A topic chip that is off in only some of the view's feeds, for screen readers in the iPhone app; browsers say "mixed". */
  filterMixed: "Off in some feeds",
  filtersHint:
    "Select a section or topic to turn it off. Articles in a turned-off section, or with a turned-off topic, are hidden.",
  nameLabel: "Name",
  groupLabel: "Group",
  noGroup: "No group",
  groupHint:
    "Type a group name, or pick one you already have. Clear it to take the feed out of its group.",
  deleteGroup: "Delete group",
  confirmDeleteGroup: "Press again to delete the group",
  deleteGroupHint: "The feeds in this group stay in your list, with no group.",
  unsubscribe: "Unsubscribe",
  confirmUnsubscribe: "Press again to unsubscribe",
  /** Title of the pane with the sync section and the keyboard shortcuts. */
  accountTitle: "Account and shortcuts",
  /** Heading of the keyboard shortcuts, under the sync section. */
  shortcutsTitle: "Keyboard shortcuts",
  keyNext: "Next article",
  keyPrevious: "Previous article",
  keyOriginal: "Open the original",
  keyStar: "Star or unstar",
  keyRead: "Mark read or unread",
  keyAllRead: "Mark all as read",
  keyRefresh: "Refresh this view",
  keyRefreshAll: "Refresh every feed",
  keyUnread: "Show read on or off",
  keyAdd: "Add a feed",
  keySettings: "View settings",
  keySidebar: "Collapse or expand the sidebar",
  keyNextFeed: "Next feed or group",
  keyPreviousFeed: "Previous feed or group",
  keyGoAll: "Go to All items",
  keyGoStarred: "Go to Starred",
  keyClose: "Close the open panel or article",
  keyHelp: "Show this list",
  star: "Star",
  share: "Share",
  copied: "Copied",
  /** Name of the app, beside the logo. */
  appName: "Reader",
  back: "Back",
  /** iPhone app only: closes a sheet. */
  done: "Done",
  /** Said once an article is pulled far enough past its top or end that letting go closes it. */
  releaseToClose: "Release to close",
  /** Said once the list is pulled far enough past its end that letting go refreshes it. */
  releaseToRefresh: "Release to refresh",
  close: "Close",
  /** Label of the feed list for screen readers. */
  feeds: "Feeds",
  /** The logo and view's name in the phone bar, which show the feeds when tapped, for screen readers. */
  showFeedsFrom: (view: string): string => `${view}, show feeds`,
  expandSidebar: "Expand sidebar",
  collapseSidebar: "Collapse sidebar",
  /** What the logo over the iPhone app's feed list does, for screen readers. */
  goHomeHint: "Goes to All items and checks every feed.",
  /** A group in the iPhone app's feed list whose feeds show, for screen readers; browsers say it from the markup. */
  expanded: "Expanded",
  /** A group in the iPhone app's feed list whose feeds are hidden, for screen readers. */
  collapsed: "Collapsed",
  /** Heading of the sign-in and sync section in the account pane. */
  syncHeading: "Sync",
  /** Signed out: one sentence on what signing in does, and that it is optional. */
  syncExplain:
    "Optional. Sign in to keep your feeds and what you have read the same on every device. Use the same sign-in on each one.",
  /** The sidebar's sync row while signed out, which opens the account. */
  syncSignIn: "Sign in",
  /** Button that signs in with, or connects, a Google account. */
  syncContinueGoogle: "Continue with Google",
  /** Button that signs in with, or connects, an Apple Account; Apple allows only its own wordings. */
  syncContinueApple: "Continue with Apple",
  firstRunSignInLine: "Already use Reader?",
  firstRunSignIn: "Sign in to sync your feeds",
  /** Button that signs out and clears the device. */
  syncSignOut: "Sign out",
  /** Above that button: what it does to this device. */
  syncSignOutNote:
    "Clears your feeds and articles from this device. They stay in your account.",
  /** Sign out was pressed while something here could not be sent; the two buttons below answer it. */
  syncUnsent:
    "Some changes on this device have not reached your account. Signing out now loses them.",
  /** Button: carry on syncing, with nothing lost. */
  syncStay: "Stay signed in",
  /** Button: sign out and clear the device, unsent changes included. */
  syncSignOutAnyway: "Sign out anyway",
  /** Label shown before the signed-in account's email address. */
  syncSignedInAs: "Signed in as",
  /** In place of the line above when Apple gave neither an email address nor a name. */
  syncSignedInApple: "Signed in with Apple",
  /** Heading of the list of sign-ins connected to the account. */
  syncSignIns: "Ways to sign in",
  /** Under that heading. */
  syncSignInsNote: "Either one opens this account.",
  /** A Google account, in that list. */
  syncGoogle: "Google",
  /** An Apple Account, in that list. */
  syncApple: "Apple",
  /** Beside a sign-in that opens the account. */
  syncConnected: "Connected",
  /** Connecting a sign-in did not work. */
  syncConnectFailed: "Could not connect it. Try again.",
  /** The Google account to connect already opens another Reader account; before the delete page's link. */
  syncGoogleInUse:
    "That Google account already has its own Reader account, so nothing changed. To use it, sign out and sign in with Google. To connect it here instead, first sign in with it at",
  /** The Apple Account to connect already opens another Reader account; before the delete page's link. */
  syncAppleInUse:
    "That Apple Account already has its own Reader account, so nothing changed. To use it, sign out and sign in with Apple. To connect it here instead, first sign in with it at",
  /** The email address of the sign-in to connect belongs to another Reader account; before the delete page's link. */
  syncEmailTaken:
    "The email address of that sign-in already belongs to another Reader account, so nothing changed. To connect it here, first sign in to the other account at",
  /** The delete page's address, as a link. */
  deletePageLink: "reader.hafa.cc/delete",
  /** After that link. */
  syncInUseSteps: "and delete that account.",
  /** Status while Firebase starts and the account is being checked. */
  syncConnecting: "Connecting…",
  /** Status while changes are being sent or the account is being read. */
  syncSyncing: "Syncing…",
  /** Status when everything is sent and received. */
  syncSynced: "Synced",
  /** Status when the browser is offline; changes wait and go out later. */
  syncOffline: "Offline",
  /** Status when the account refused a read or write; details are in the console. */
  syncError: "Sync error",
  /** Extra line while articles older than 90 days are still loading on a new device. */
  syncLoadingOlder: "Older articles are still loading.",
  retentionLabel: "Keep synced articles",
  retentionNote:
    "Older articles are removed from your account only, never from this device.",
  retention30: "30 days",
  retention90: "90 days",
  retention365: "1 year",
  retentionForever: "Forever",
  /** Shown when sign-in did not work. */
  syncSignInFailed: "Sign-in did not work. Try again.",
  /** Google sign-in was refused because its email address belongs to an account that signs in with Apple; Firebase refuses it only that way around. */
  syncEmailInUse:
    "That email address already has a Reader account. Sign in with Apple, then connect Google on this screen.",
  /** In place of the sign-in explanation in an iPhone app built without sign-in settings. */
  syncUnavailable: "Sign-in is not set up in this build of Reader.",
  /** Shown when the browser blocked the sign-in window. */
  syncPopupBlocked:
    "The sign-in window was blocked. Allow pop-ups for this site, then try again.",
  /** Status while the question below waits for an answer. */
  syncWaiting: "Waiting for you",
  /** Someone signed in on a device with feeds the account lacks; the three buttons below answer it. */
  syncMissing: (count: number): string =>
    count === 1
      ? "This device has 1 feed that is not in your account."
      : `This device has ${count.toLocaleString()} feeds that are not in your account.`,
  /** Button: merge what is on the device into the account. */
  syncAddLocal: "Add them to my account",
  /** Button: clear the device, then sync the account to it. */
  syncRemoveLocal: "Remove them",
  /** Button: sign out again and keep this device as it is. */
  syncCancelSignIn: "Cancel sign-in",
  /** Button that starts deleting the signed-in account. */
  syncDeleteAccount: "Delete account",
  deletePageTitle: "Delete your Reader account",
  deleteSignInLine:
    "Sign in to delete your account and everything synced to it.",
  deleteOtherAccount: "Use a different account",
  deleteExplain:
    "This deletes your account and everything synced to it: your feeds, articles, read marks and settings. It happens right away and can't be undone. Copies on your devices stay where they are.",
  deleteEverything: "Delete everything",
  deleteFailedPage:
    "Deleting didn't finish. Some data may already be gone. Please try again.",
  deleteDone: "Your account is deleted.",
  /** On the delete page, when Google sign-in was refused because its email address belongs to an account that signs in with Apple. */
  deleteEmailInUse:
    "That email address has a Reader account that signs in with Apple. Continue with Apple instead.",
  deleteLoading: "Loading",
  deleteInApps:
    "The Android and iPhone apps have the same option in their account screens.",
  /** The same button once pressed, asking for a second press. */
  syncDeleteConfirm: "Press again to delete your account",
  /** What deleting the account does. */
  syncDeleteHint:
    "Deletes your feeds, reading and settings from your account, then signs out. This device keeps its copy.",
  /** While the account is being deleted. */
  syncDeleting: "Deleting…",
  /** Deleting the account did not work. */
  syncDeleteFailed: "Could not delete the account. Try again.",
  /** Everything synced is deleted but removing the account itself did not work, so the person is signed out. */
  syncDeleteUnfinished:
    "Your synced data is deleted, but the account itself is not. Sign in and delete it again.",
  /** The account is deleted, but Apple could not be told to forget the app; around its link. */
  appleListed:
    "Your account is deleted, but Apple still lists Reader. To remove it, go to",
  /** Where to remove it. */
  appleListedLink: "account.apple.com",
  appleListedSteps: "and choose Sign in with Apple, then Reader.",
  /** What the landing page says to a browser with script turned off. */
  noScript: "Reader needs JavaScript to run.",
  /** Link to the privacy policy. */
  privacy: "Privacy",
  /** Link to the terms of service. */
  terms: "Terms",
  /** Link to the contact page. */
  contact: "Contact",
  /** The sidebar entry that opens the contact page, and that page's title. */
  contactUs: "Contact us",
  /** Link to the issues on GitHub, for feedback. */
  feedback: "Feedback",
  /** Link to the source code on GitHub. */
  source: "Source code",
  /** The privacy policy's title in the app. */
  privacyTitle: "Privacy policy",
  /** The terms of service's title in the app. */
  termsTitle: "Terms of service",
  /** Link from a page in the app to the same page on the web. */
  openOnWeb: "Open on the web",
  /** The contact page's first line, before the email address. */
  contactBody: "Questions, problems or requests about Reader? Write to us at:",
  /** Copies the support address on the iPhone app's contact page; Android says it in lower case, as TalkBack puts it in a sentence. */
  contactCopy: "Copy the address",
  /** The contact page's feedback line, before the link to the issues on GitHub. */
  contactFeedback: "Found a bug or have an idea? Share feedback",
  /** The link to the issues on GitHub on the contact page. */
  contactFeedbackLink: "on GitHub",
  /** The contact page's source code line, before its link. */
  contactSource: "Reader is open source; read the",
  /** The link to the source code on the contact page. */
  contactSourceLink: "source code on GitHub",
  /** The contact page's line on deleting the account, before its link. */
  contactDelete: "To delete your account, use the",
  /** The link to the delete account page on the contact page. */
  contactDeleteLink: "delete account page",
  /** The contact page's line on what is stored, before the link to the privacy policy. */
  contactPrivacy: "What Reader stores, and where, is in the",
  /** The link to the privacy policy on the contact page. */
  contactPrivacyLink: "privacy policy",
  /** Title when the iPhone app cannot open what it saved on the device. */
  storeFailedTitle: "Your feeds could not be loaded",
  /** Below that title in the iPhone app: nothing was changed, and what to do. */
  storeFailedBody:
    "Reader could not open what it saved on this iPhone, so nothing there was changed. Try again, or restart your iPhone if this keeps happening.",
  /** Button in the iPhone app that tries again to open what it saved. */
  tryAgain: "Try again",
};

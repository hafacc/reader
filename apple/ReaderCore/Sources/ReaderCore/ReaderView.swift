import Foundation
import Synchronization

/// Everything the reader holds; the screens show what ``deriveView(_:)`` makes of it.
public struct ReaderState: Sendable, Equatable {
  /// Subscribed feeds.
  public var feeds: [Feed]
  /// Every stored article.
  public var entries: [Entry]
  /// The view the list shows.
  public var selection: Selection
  /// When each view's settings last changed, by view key.
  public var settingsTimes: [String: Int64]
  /// When each removed feed or setting was removed, by tombstone key (`feed:{id}` or
  /// `settings:{viewKey}`).
  public var tombstones: [String: Int64]
  /// Saved settings by view key; see ``viewKey(_:)``.
  public var settings: [String: ViewSettings]
  /// Entries read in this view; they stay listed until the view changes.
  public var pinned: Set<String>
  /// Topics each view filtered on before a topic was toggled from an article, by settings key; the
  /// list keeps using them until the next refresh or view change.
  public var heldTopics: [String: [String]]
  /// Only list articles not yet read, and feeds that have any; one switch for every view.
  public var unreadOnly: Bool
  /// List the articles the filters hide too, until the view changes.
  public var showFiltered: Bool
  /// Id of the open article; empty for none.
  public var currentId: String
  /// Open articles not to mark read on leaving, since the person took that mark back or marked
  /// them unread.
  public var keptUnread: Set<String>
  /// Sanitized body of the open article.
  public var body: String
  /// Id of the article ``body`` belongs to; empty while it loads.
  public var bodyId: String
  /// Sanitized bodies of the open article's neighbors, ready before they are opened, by entry id.
  public var aheadBodies: [String: String]
  /// Pictures of the open article's neighbors to fetch ahead; empty while saving data.
  public var aheadPictures: [String]
  /// Whether stored data has been read.
  public var loaded: Bool
  /// Refreshes under way.
  public var refreshCount: Int
  /// Whether any feed is queued, being checked or waiting to be saved, for a refresh or in the
  /// background.
  public var checking: Bool
  /// Whether a feed is being added or imported.
  public var adding: Bool
  /// Sidebar positions fixed at load and at each refresh; rows added later follow them.
  public var frozenRank: [String: Int]?
  /// Ids of the articles the list may show; ones that arrive later wait until the list is next
  /// settled, so rows never move under the person. Nil lets every article in.
  public var heldEntries: Set<String>?
  /// Ids of the feeds the sidebar may list, held like ``heldEntries``; nil lets every feed in.
  public var heldFeeds: Set<String>?
  /// Imports whose feeds are being checked for the first time.
  public var importing: Int
  /// The list as it stood when a refresh the person asked for began. That view lists exactly these
  /// articles, whatever arrives or changes, until the refresh ends; nil when none is held.
  public var frozenList: FrozenList?
  /// Refreshes the person asked for that have ended; the list goes back to its top at each.
  public var refreshesEnded: Int
  /// Whether a refresh the person asked for settled the list last and the checks it did not wait
  /// for are still going, so it holds even while it shows nothing: what those checks bring lands
  /// after it ends and waits for the list to be next settled.
  public var refreshSettled: Bool

  /// A state; every field defaults to that of a reader that has loaded nothing.
  public init(
    feeds: [Feed] = [],
    entries: [Entry] = [],
    selection: Selection = .all,
    settingsTimes: [String: Int64] = [:],
    tombstones: [String: Int64] = [:],
    settings: [String: ViewSettings] = [:],
    pinned: Set<String> = [],
    heldTopics: [String: [String]] = [:],
    unreadOnly: Bool = true,
    showFiltered: Bool = false,
    currentId: String = "",
    keptUnread: Set<String> = [],
    body: String = "",
    bodyId: String = "",
    aheadBodies: [String: String] = [:],
    aheadPictures: [String] = [],
    loaded: Bool = false,
    refreshCount: Int = 0,
    checking: Bool = false,
    adding: Bool = false,
    frozenRank: [String: Int]? = nil,
    heldEntries: Set<String>? = nil,
    heldFeeds: Set<String>? = nil,
    importing: Int = 0,
    frozenList: FrozenList? = nil,
    refreshesEnded: Int = 0,
    refreshSettled: Bool = false
  ) {
    self.feeds = feeds
    self.entries = entries
    self.selection = selection
    self.settingsTimes = settingsTimes
    self.tombstones = tombstones
    self.settings = settings
    self.pinned = pinned
    self.heldTopics = heldTopics
    self.unreadOnly = unreadOnly
    self.showFiltered = showFiltered
    self.currentId = currentId
    self.keptUnread = keptUnread
    self.body = body
    self.bodyId = bodyId
    self.aheadBodies = aheadBodies
    self.aheadPictures = aheadPictures
    self.loaded = loaded
    self.refreshCount = refreshCount
    self.checking = checking
    self.adding = adding
    self.frozenRank = frozenRank
    self.heldEntries = heldEntries
    self.heldFeeds = heldFeeds
    self.importing = importing
    self.frozenList = frozenList
    self.refreshesEnded = refreshesEnded
    self.refreshSettled = refreshSettled
  }

  /// Whether feeds are being checked now.
  public var refreshing: Bool { refreshCount > 0 }

  /// Whether an entry shows as read: it is, or it is open and will be marked read when it is left.
  public func shownRead(_ entry: Entry) -> Bool {
    entry.read || (entry.id == currentId && !keptUnread.contains(entry.id))
  }
}

/// A list held still while a refresh runs.
public struct FrozenList: Sendable, Hashable {
  /// Key of the view it belongs to; see ``viewKey(_:)``.
  public var key: String
  /// Ids of its articles, in order.
  public var ids: [String]

  /// A held list.
  public init(key: String, ids: [String]) {
    self.key = key
    self.ids = ids
  }
}

/// When a refresh starts to help: once the first feed is overdue (see ``overdueAt(_:)``), or
/// `Int64.max` while nothing is overdue or feeds are being checked, so the suggestion clears once
/// a refresh has saved them. A plain http feed is never on the schedule, so it is never overdue.
public func refreshSuggestedAt(_ state: ReaderState) -> Int64 {
  if state.refreshing || state.checking {
    Int64.max
  } else {
    overdueAt(
      state.feeds.filter { feed in !isPlainHttp(feed.url) }.map { feed in feed.schedule.nextFetch })
  }
}

/// A feed in the sidebar, with what it is ordered by.
public struct FeedRow: Sendable, Hashable {
  /// The feed.
  public var feed: Feed
  /// Its unread articles.
  public var unread: Int
  /// Whether its checks keep failing.
  public var failing: Bool

  /// A row.
  public init(feed: Feed, unread: Int, failing: Bool) {
    self.feed = feed
    self.unread = unread
    self.failing = failing
  }
}

/// A top-level sidebar item: a group with its feeds, or a feed on its own.
public enum TreeRow: Sendable, Hashable {
  /// A group: its name, unread articles, whether it counts as failing, and its feeds in sidebar
  /// order.
  case group(name: String, unread: Int, failing: Bool, feeds: [FeedRow])
  /// A feed in no group.
  case loose(FeedRow)

  /// Unread articles under the row.
  public var unread: Int {
    switch self {
    case .group(_, let unread, _, _): unread
    case .loose(let row): row.unread
    }
  }

  /// Whether the row counts as failing.
  public var failing: Bool {
    switch self {
    case .group(_, _, let failing, _): failing
    case .loose(let row): row.failing
    }
  }

  /// Name the row is ordered by.
  public var name: String {
    switch self {
    case .group(let name, _, _, _): name
    case .loose(let row): row.feed.title
    }
  }
}

/// Name of a view: one of the two built-in ones, or a feed's or group's own.
public enum ViewTitle: Sendable, Hashable {
  /// "All items".
  case allItems
  /// "Starred".
  case starred
  /// A feed or group name.
  case named(String)
}

/// What the screens show, worked out from a ``ReaderState``.
public struct ReaderView: Sendable, Equatable {
  /// Settings of the current view.
  public var viewSettings: ViewSettings
  /// Entries that belong to the current view, before any rules.
  public var baseEntries: [Entry]
  /// Entries in the current view, in the chosen order, as listed.
  public var visible: [Entry]
  /// Whether the filters hide any article the current list would otherwise show.
  public var filtersHide: Bool
  /// Ids of listed entries the filters hide, shown because filtered articles are showing.
  public var shownFiltered: Set<String>
  /// The topics in the current view, commonest first, kept as the same object while they stay the
  /// same.
  public var topicOrder: TopicOrder
  /// The current view's sections and topic groups, kept as the same object while its articles
  /// stay the same.
  public var filters: ViewFilters
  /// Name of the current view.
  public var viewTitle: ViewTitle
  /// Feeds in the current view; empty means every feed.
  public var viewFeedIds: [String]
  /// Feeds whose words and filters the current view's settings show and change; none in Starred.
  public var filterFeedIds: [String]
  /// The words of the current view's feeds that hide articles, each once whatever its capitals.
  public var hideWords: [String]
  /// The words of the current view's feeds that keep only matching articles, each once whatever
  /// its capitals.
  public var onlyWords: [String]
  /// The open entry, if any.
  public var current: Entry?
  /// Unread entries per feed id that the feed's own words and topics keep.
  public var unreadByFeed: [String: Int]
  /// The sidebar's groups, then its loose feeds.
  public var tree: [TreeRow]
  /// Total unread entries.
  public var unreadTotal: Int
  /// Starred entries.
  public var starredCount: Int
  /// Group names in use, sorted.
  public var folders: [String]
  /// Whether mark all as read has anything to mark in the current view.
  public var canMarkAllRead: Bool

  /// A view.
  public init(
    viewSettings: ViewSettings,
    baseEntries: [Entry],
    visible: [Entry],
    filtersHide: Bool = false,
    shownFiltered: Set<String> = [],
    topicOrder: TopicOrder,
    filters: ViewFilters,
    viewTitle: ViewTitle,
    viewFeedIds: [String],
    filterFeedIds: [String],
    hideWords: [String],
    onlyWords: [String],
    current: Entry?,
    unreadByFeed: [String: Int],
    tree: [TreeRow],
    unreadTotal: Int,
    starredCount: Int,
    folders: [String],
    canMarkAllRead: Bool
  ) {
    self.viewSettings = viewSettings
    self.baseEntries = baseEntries
    self.visible = visible
    self.filtersHide = filtersHide
    self.shownFiltered = shownFiltered
    self.topicOrder = topicOrder
    self.filters = filters
    self.viewTitle = viewTitle
    self.viewFeedIds = viewFeedIds
    self.filterFeedIds = filterFeedIds
    self.hideWords = hideWords
    self.onlyWords = onlyWords
    self.current = current
    self.unreadByFeed = unreadByFeed
    self.tree = tree
    self.unreadTotal = unreadTotal
    self.starredCount = starredCount
    self.folders = folders
    self.canMarkAllRead = canMarkAllRead
  }
}

/// Most unread first, then working before failing, then by name in the device's language.
private func compareRows(
  _ firstUnread: Int, _ firstFailing: Bool, _ firstName: String,
  _ secondUnread: Int, _ secondFailing: Bool, _ secondName: String
) -> Int {
  let byCount = secondUnread - firstUnread
  let byFailing = (firstFailing ? 1 : 0) - (secondFailing ? 1 : 0)
  return byCount != 0
    ? byCount : byFailing != 0 ? byFailing : compareCollated(firstName, secondName)
}

private func sortRows(_ rows: [FeedRow]) -> [FeedRow] {
  rows.sortedWith { first, second in
    compareRows(
      first.unread, first.failing, first.feed.title, second.unread, second.failing,
      second.feed.title)
  }
}

/// Order items by a saved position, keeping the given order for unsaved ones, which go last.
private func holdOrder<Item>(_ items: [Item], _ keyOf: (Item) -> String, _ rank: [String: Int]?)
  -> [Item]
{
  if let rank {
    return items.stableSorted { first, second in
      (rank[keyOf(first)] ?? Int.max) < (rank[keyOf(second)] ?? Int.max)
    }
  } else {
    return items
  }
}

/// Unread articles the filters keep, per feed, per group and in all.
public struct UnreadCounts: Sendable, Hashable {
  /// Per feed id: unread articles its own words and topics keep.
  public var byFeed: [String: Int]
  /// Per group: those its feeds' own words and topics keep.
  public var byFolder: [String: Int]
  /// Those every feed's own words and topics keep.
  public var total: Int

  /// Counts.
  public init(byFeed: [String: Int], byFolder: [String: Int], total: Int) {
    self.byFeed = byFeed
    self.byFolder = byFolder
    self.total = total
  }
}

private func settingsKeep(_ settings: ViewSettings?, _ entry: Entry) -> Bool {
  passes(settings ?? defaultSettings, entry)
}

/// The inputs and result of the last count, so counts are worked out again only when one changes.
private struct CountedFrom {
  let entries: [Entry]
  let feeds: [Feed]
  let settings: [String: ViewSettings]
  let counts: UnreadCounts
}

private let lastCounts = Mutex<CountedFrom?>(nil)

/// Unread articles each feed's own words and topics keep, in the feed, its group and All items
/// alike. Worked out again only when the entries, feeds or settings change.
public func unreadCounts(_ entries: [Entry], _ feeds: [Feed], _ settings: [String: ViewSettings])
  -> UnreadCounts
{
  if let cached = lastCounts.withLock({ cached in cached }), cached.entries == entries,
    cached.feeds == feeds, cached.settings == settings
  {
    return cached.counts
  } else {
    var byFeed: [String: Int] = [:]
    var byFolder: [String: Int] = [:]
    var total = 0
    var folderOf: [String: String] = [:]
    for feed in feeds {
      folderOf[feed.id] = feed.folder
    }
    for entry in entries where !entry.read && settingsKeep(settings["feed:\(entry.feedId)"], entry)
    {
      byFeed[entry.feedId, default: 0] += 1
      let folder = folderOf[entry.feedId] ?? ""
      if !folder.isEmpty {
        byFolder[folder, default: 0] += 1
      }
      total += 1
    }
    let counts = UnreadCounts(byFeed: byFeed, byFolder: byFolder, total: total)
    lastCounts.withLock { cached in
      cached = CountedFrom(entries: entries, feeds: feeds, settings: settings, counts: counts)
    }
    return counts
  }
}

/// Whether mark all as read marks `entry` in the current view, which lists `visible`: unread, and
/// listed or in the view's unread count.
public func markedByMarkAllRead(_ state: ReaderState, _ visible: Set<String>, _ entry: Entry)
  -> Bool
{
  !entry.read && (visible.contains(entry.id) || countedInView(state, entry))
}

/// Whether the current view's unread count includes an entry, read or not.
public func countedInView(_ state: ReaderState, _ entry: Entry) -> Bool {
  state.selection == .starred || settingsKeep(state.settings["feed:\(entry.feedId)"], entry)
}

/// Group names in use, sorted.
public func foldersOf(_ feeds: [Feed]) -> [String] {
  var seen = Set<String>()
  return feeds.map(\.folder)
    .filter { folder in !folder.isEmpty && seen.insert(folder).inserted }
    .sortedWith(compareCodeUnits)
}

/// The sidebar's groups, then its loose feeds, each most unread first, then working before
/// failing, then by name; with a `rank`, rows keep their frozen places and new ones go after.
public func buildTree(_ feeds: [Feed], _ counts: UnreadCounts, _ rank: [String: Int]?)
  -> [TreeRow]
{
  func rowOf(_ feed: Feed) -> FeedRow {
    FeedRow(feed: feed, unread: counts.byFeed[feed.id] ?? 0, failing: !feed.error.isEmpty)
  }
  let groups = foldersOf(feeds).map { name in
    let rows = holdOrder(
      sortRows(feeds.filter { feed in feed.folder == name }.map(rowOf)),
      { row in "feed:\(row.feed.id)" },
      rank)
    return TreeRow.group(
      name: name, unread: counts.byFolder[name] ?? 0,
      failing: rows.allSatisfy(\.failing), feeds: rows)
  }
  .sortedWith { first, second in
    compareRows(
      first.unread, first.failing, first.name, second.unread, second.failing, second.name)
  }
  let loose = holdOrder(
    sortRows(feeds.filter { feed in feed.folder.isEmpty }.map(rowOf)),
    { row in "feed:\(row.feed.id)" },
    rank
  ).map(TreeRow.loose)
  return holdOrder(groups, { group in "folder:\(group.name)" }, rank) + loose
}

/// Sidebar positions of every group and feed as the counts stand now.
public func frozenRankOf(
  _ feeds: [Feed], _ entries: [Entry], _ settings: [String: ViewSettings]
) -> [String: Int] {
  var rank: [String: Int] = [:]
  for item in buildTree(feeds, unreadCounts(entries, feeds, settings), nil) {
    switch item {
    case .group(let name, _, _, let rows):
      rank["folder:\(name)"] = rank.count
      for row in rows {
        rank["feed:\(row.feed.id)"] = rank.count
      }
    case .loose(let row):
      rank["feed:\(row.feed.id)"] = rank.count
    }
  }
  return rank
}

private func inView(_ entry: Entry, _ selection: Selection, _ feedFolders: [String: String])
  -> Bool
{
  switch selection {
  case .all: true
  case .starred: entry.starred
  case .folder(let name): feedFolders[entry.feedId] == name
  case .feedView(let id): entry.feedId == id
  }
}

private func holding(_ state: ReaderState, _ key: String, _ settings: ViewSettings)
  -> ViewSettings
{
  if let held = state.heldTopics[key] {
    var holding = settings
    holding.offTopics = held
    return holding
  } else {
    return settings
  }
}

/// Whether the article's own feed's words and topics keep it; held topics count instead of
/// current ones.
private func keeps(_ state: ReaderState, _ entry: Entry) -> Bool {
  if state.selection == .starred {
    return true
  } else {
    let ownKey = "feed:\(entry.feedId)"
    return passes(holding(state, ownKey, state.settings[ownKey] ?? defaultSettings), entry)
  }
}

/// Entries of the current view before any rules.
public func baseEntriesOf(_ state: ReaderState) -> [Entry] {
  var feedFolders: [String: String] = [:]
  for feed in state.feeds {
    feedFolders[feed.id] = feed.folder
  }
  return state.entries.filter { entry in inView(entry, state.selection, feedFolders) }
}

private func compareValues<Value: Comparable>(_ first: Value, _ second: Value) -> Int {
  first < second ? -1 : first > second ? 1 : 0
}

/// Newest first: by date, then the later sighting, then higher in its feed, then by guid and
/// address (the same on every device, unlike the place in the feed), then by id, so equal dates
/// always come out in the same order.
///
/// Returns a negative number when `first` goes first, as a comparator does.
public func newestFirst(_ first: Entry, _ second: Entry) -> Int {
  let byDate = compareValues(second.published, first.published)
  let bySighting = compareValues(second.addedAt, first.addedAt)
  let byPosition = compareValues(first.position, second.position)
  let byGuid = compareCodeUnits(first.guid, second.guid)
  let byUrl = compareCodeUnits(first.url, second.url)
  return [byDate, bySighting, byPosition, byGuid, byUrl].first { order in order != 0 }
    ?? compareCodeUnits(first.id, second.id)
}

private let lastTopicOrder = Mutex<TopicOrder?>(nil)

/// The topics of `entries` in order, reusing the last order when the counts have not changed, so
/// screens can skip.
private func topicOrderOf(_ entries: [Entry]) -> TopicOrder {
  let counts = topicCounts(entries)
  return lastTopicOrder.withLock { cached in
    if let found = cached, found.counts == counts {
      return found
    } else {
      let order = TopicOrder(counts)
      cached = order
      return order
    }
  }
}

/// A view's sections and topic groups, as its filter rows show them.
public final class ViewFilters: Sendable, Equatable {
  /// The view's sections with how many articles each covers, each followed by those under it.
  public let sections: [CountedSection]
  /// Each article's section chips by entry id, from its own feed's articles in the view.
  public let articleSections: [String: [SectionChip]]
  /// The view's topics in groups, the group covering most articles first.
  public let groupOrder: GroupOrder
  /// Whether the view filters at all; Starred does not.
  public let applies: Bool
  /// Feeds by each topic, lower-cased, that the view's articles carry.
  private let topicFeeds: [String: Set<String>]
  /// Feeds by each section place that the view's articles fall in.
  private let sectionFeeds: [String: Set<String>]

  /// Filters for a view.
  public init(
    sections: [CountedSection],
    articleSections: [String: [SectionChip]],
    groupOrder: GroupOrder,
    applies: Bool = true,
    topicFeeds: [String: Set<String>] = [:],
    sectionFeeds: [String: Set<String>] = [:]
  ) {
    self.sections = sections
    self.articleSections = articleSections
    self.groupOrder = groupOrder
    self.applies = applies
    self.topicFeeds = topicFeeds
    self.sectionFeeds = sectionFeeds
  }

  /// Feeds in the view whose articles carry `topic`.
  public func feedsWithTopic(_ topic: String) -> [String] {
    Array(topicFeeds[topic.lowercased()] ?? [])
  }

  /// Feeds in the view whose articles fall in the section at `place`.
  public func feedsWithSection(_ place: String) -> [String] {
    Array(sectionFeeds[place] ?? [])
  }

  /// An article's sections and topics as the filter rows show them; none where the view does not
  /// filter.
  public func of(_ entry: Entry) -> ArticleFilters {
    if applies {
      ArticleFilters(
        feedId: entry.feedId, sections: articleSections[entry.id] ?? [],
        topics: groupOrder.articleRows(entry.categories))
    } else {
      ArticleFilters(feedId: entry.feedId, sections: [], topics: [])
    }
  }

  /// Whether both are the same filters, as Kotlin compares a plain class.
  public static func == (first: ViewFilters, second: ViewFilters) -> Bool {
    first === second
  }
}

/// An open article's filters: its section chips, then its topics in one row per group.
public struct ArticleFilters: Sendable, Hashable {
  /// Id of its feed, whose settings the chips change.
  public var feedId: String
  /// Its sections, outermost first.
  public var sections: [SectionChip]
  /// Its topics, one row per group of the view.
  public var topics: [[String]]

  /// An article's filters.
  public init(feedId: String, sections: [SectionChip], topics: [[String]]) {
    self.feedId = feedId
    self.sections = sections
    self.topics = topics
  }

  /// Whether it has any chip.
  public var isEmpty: Bool { sections.isEmpty && topics.isEmpty }

  /// Whether any of its sections or topics is turned off in its feed, given every view's
  /// `settings` by key.
  public func anyOff(_ settings: [String: ViewSettings]) -> Bool {
    let own = feedSettings(settings, feedId)
    return sections.contains { section in sectionOff(own.offTopics, section.place) }
      || topics.contains { row in row.contains { topic in topicOff(own, topic) } }
  }
}

/// Whether a filter is on, off, or off in only some of the feeds it covers.
public enum FilterState: Sendable, Hashable {
  /// On in every feed.
  case on
  /// Off in every feed.
  case off
  /// Off in only some.
  case mixed
}

/// Whether a filter is on, off or mixed, given whether each feed has it off.
private func filterState(_ offs: [Bool]) -> FilterState {
  let offCount = offs.count { off in off }
  return offCount == 0 ? .on : offCount == offs.count ? .off : .mixed
}

/// Whether a topic is on, off or off in only some of the feeds `ids`, given every view's
/// `settings` by key.
public func topicState(_ settings: [String: ViewSettings], _ ids: [String], _ topic: String)
  -> FilterState
{
  filterState(ids.map { id in topicOff(feedSettings(settings, id), topic) })
}

/// Whether a section is on, off or off in only some of the feeds `ids`, given every view's
/// `settings` by key.
public func sectionState(_ settings: [String: ViewSettings], _ ids: [String], _ place: String)
  -> FilterState
{
  filterState(ids.map { id in sectionOff(feedSettings(settings, id).offTopics, place) })
}

/// Which of a feed's word lists.
public enum WordList: Sendable, Hashable {
  /// Words that hide matching articles.
  case hide
  /// Words that keep only matching articles.
  case only

  /// This list of `settings`.
  public func of(_ settings: ViewSettings) -> [String] {
    self == .hide ? settings.hideWords : settings.onlyWords
  }

  /// `settings` with this list set to `words`.
  public func with(_ settings: ViewSettings, _ words: [String]) -> ViewSettings {
    var changed = settings
    if self == .hide {
      changed.hideWords = words
    } else {
      changed.onlyWords = words
    }
    return changed
  }
}

/// The words of the feeds `ids` in `list`, each once whatever its capitals.
private func wordsOf(_ settings: [String: ViewSettings], _ ids: [String], _ list: WordList)
  -> [String]
{
  var seen = Set<String>()
  return ids.flatMap { id in list.of(feedSettings(settings, id)) }
    .filter { word in seen.insert(word.lowercased()).inserted }
}

/// Whether `word` is in `list` of only some of the feeds `ids`, given every view's `settings` by
/// key.
public func wordMixed(
  _ settings: [String: ViewSettings], _ ids: [String], _ list: WordList, _ word: String
) -> Bool {
  !ids.allSatisfy { id in
    list.of(feedSettings(settings, id)).contains { known in
      known.caseInsensitiveCompare(word) == .orderedSame
    }
  }
}

/// Settings of feed `feedId`, given every view's `settings` by key.
public func feedSettings(_ settings: [String: ViewSettings], _ feedId: String) -> ViewSettings {
  settings["feed:\(feedId)"] ?? defaultSettings
}

private let noFilters = ViewFilters(
  sections: [], articleSections: [:], groupOrder: GroupOrder([]), applies: false)

/// The articles, feed sites and filters of the last ``filtersOf``, reused while the articles'
/// addresses and topics and the sites stay the same.
private struct CountedFilters {
  let entries: [Entry]
  let sites: [String: String]
  let filters: ViewFilters
}

private let lastFilters = Mutex<CountedFilters?>(nil)

private func sameArticles(_ first: [Entry], _ second: [Entry]) -> Bool {
  first.count == second.count
    && zip(first, second).allSatisfy { known, other in
      known.id == other.id && known.categories == other.categories && known.url == other.url
        && known.sourceUrl == other.sourceUrl
    }
}

/// Each article's section chips, worked out per feed from all of that feed's articles given and
/// its site in `sites`.
private func sectionsByEntry(_ entries: [Entry], _ sites: [String: String]) -> [String:
  [SectionChip]]
{
  var chips: [String: [SectionChip]] = [:]
  var feedOrder: [String] = []
  var byFeed: [String: [Entry]] = [:]
  for entry in entries {
    if byFeed[entry.feedId] == nil {
      feedOrder.append(entry.feedId)
    }
    byFeed[entry.feedId, default: []].append(entry)
  }
  for feedId in feedOrder {
    let articles = byFeed[feedId] ?? []
    for (index, sections) in feedSections(articles, siteUrl: sites[feedId] ?? "").enumerated()
    where !sections.isEmpty {
      chips[articles[index].id] = sections
    }
  }
  return chips
}

/// The sections and topic groups of a view's `entries`, given each feed's site in `sites`; none
/// in Starred.
private func filtersOf(_ selection: Selection, _ entries: [Entry], _ sites: [String: String])
  -> ViewFilters
{
  if selection == .starred {
    return noFilters
  } else if let cached = lastFilters.withLock({ cached in cached }), cached.sites == sites,
    sameArticles(cached.entries, entries)
  {
    return cached.filters
  } else {
    let byEntry = sectionsByEntry(entries, sites)
    var topicFeeds: [String: Set<String>] = [:]
    var sectionFeeds: [String: Set<String>] = [:]
    for entry in entries {
      for topic in entry.categories {
        topicFeeds[topic.lowercased(), default: []].insert(entry.feedId)
      }
      for section in byEntry[entry.id] ?? [] {
        sectionFeeds[section.place, default: []].insert(entry.feedId)
      }
    }
    let filters = ViewFilters(
      sections: sectionCounts(byEntry.values), articleSections: byEntry,
      groupOrder: GroupOrder(topicGroups(entries)), applies: true, topicFeeds: topicFeeds,
      sectionFeeds: sectionFeeds)
    lastFilters.withLock { cached in
      cached = CountedFilters(entries: entries, sites: sites, filters: filters)
    }
    return filters
  }
}

/// Work out what the screens show from the reader's state.
public func deriveView(_ state: ReaderState) -> ReaderView {
  let selection = state.selection
  let viewSettings = state.settings[viewKey(selection)] ?? defaultSettings
  let baseEntries = baseEntriesOf(state)
  let ordered =
    viewSettings.sort == .newest
    ? baseEntries.sortedWith(newestFirst)
    : baseEntries.stableSorted { first, second in newestFirst(second, first) < 0 }
  let kept = Set(baseEntries.filter { entry in keeps(state, entry) }.map(\.id))
  let unreadOnly = state.unreadOnly && selection != .starred
  let held = state.heldEntries
  let visible: [Entry]
  if let frozen = state.frozenList, frozen.key == viewKey(selection) {
    var byId: [String: Entry] = [:]
    for entry in state.entries {
      byId[entry.id] = entry
    }
    visible = frozen.ids.compactMap { id in byId[id] }
  } else {
    visible = ordered.filter { entry in
      entry.id == state.currentId
        || ((held.map { found in found.contains(entry.id) } ?? true)
          && (state.showFiltered || kept.contains(entry.id))
          && !(unreadOnly && entry.read && !state.pinned.contains(entry.id)))
    }
  }
  let filtersHide = baseEntries.contains { entry in
    !kept.contains(entry.id) && !(unreadOnly && entry.read && !state.pinned.contains(entry.id))
  }
  let shownFiltered =
    state.showFiltered ? Set(visible.map(\.id).filter { id in !kept.contains(id) }) : []
  let counts = unreadCounts(state.entries, state.feeds, state.settings)
  let tree = buildTree(state.feeds, counts, state.frozenRank)
  let viewTitle: ViewTitle
  switch selection {
  case .all: viewTitle = .allItems
  case .starred: viewTitle = .starred
  case .folder(let name): viewTitle = .named(name)
  case .feedView(let id):
    viewTitle =
      state.feeds.first { feed in feed.id == id }.map { feed in .named(feed.title) }
      ?? .allItems
  }
  let viewFeedIds: [String]
  switch selection {
  case .folder(let name):
    viewFeedIds = state.feeds.filter { feed in feed.folder == name }.map(\.id)
  case .feedView(let id): viewFeedIds = [id]
  default: viewFeedIds = []
  }
  let filterFeedIds: [String]
  switch selection {
  case .all: filterFeedIds = state.feeds.map(\.id)
  case .starred: filterFeedIds = []
  default: filterFeedIds = viewFeedIds
  }
  var sites: [String: String] = [:]
  for feed in state.feeds {
    sites[feed.id] = feed.siteUrl
  }
  let shown = Set(visible.map(\.id))
  return ReaderView(
    viewSettings: viewSettings,
    baseEntries: baseEntries,
    visible: visible,
    filtersHide: filtersHide,
    shownFiltered: shownFiltered,
    topicOrder: topicOrderOf(baseEntries),
    filters: filtersOf(selection, baseEntries, sites),
    viewTitle: viewTitle,
    viewFeedIds: viewFeedIds,
    filterFeedIds: filterFeedIds,
    hideWords: wordsOf(state.settings, filterFeedIds, .hide),
    onlyWords: wordsOf(state.settings, filterFeedIds, .only),
    current: state.entries.first { entry in entry.id == state.currentId },
    unreadByFeed: counts.byFeed,
    tree: tree,
    unreadTotal: counts.total,
    starredCount: state.entries.count { entry in entry.starred },
    folders: foldersOf(state.feeds),
    canMarkAllRead: baseEntries.contains { entry in markedByMarkAllRead(state, shown, entry) }
  )
}

/// One row of the sidebar's feed list.
public struct SidebarRow: Sendable, Hashable {
  /// The view the row opens.
  public var selection: Selection
  /// Name shown.
  public var label: String
  /// Unread count shown; zero shows none.
  public var count: Int
  /// The feed, for a feed row.
  public var feed: Feed?
  /// Whether the row sits under a group.
  public var nested: Bool

  /// A row.
  public init(selection: Selection, label: String, count: Int, feed: Feed?, nested: Bool) {
    self.selection = selection
    self.label = label
    self.count = count
    self.feed = feed
    self.nested = nested
  }
}

/// The group and feed rows the sidebar lists, in order. With unread only on, a feed is listed only
/// when it has something unread or is the one open, and a group only when it lists a feed or is
/// the one open.
public func sidebarRows(_ state: ReaderState, _ view: ReaderView) -> [SidebarRow] {
  listedRows(state, view.tree, view.unreadByFeed)
}

/// Whether the sidebar lists a feed, given each feed's `unread` count: it is the one open, or it
/// was there when the sidebar was last settled and has something unread or unread only is off.
public func feedListed(_ state: ReaderState, _ unread: [String: Int], _ feed: Feed) -> Bool {
  let held = state.heldFeeds
  return state.selection == .feedView(feed.id)
    || ((held.map { found in found.contains(feed.id) } ?? true)
      && (!state.unreadOnly || (unread[feed.id] ?? 0) > 0))
}

private func listedRows(_ state: ReaderState, _ tree: [TreeRow], _ unread: [String: Int])
  -> [SidebarRow]
{
  var rows: [SidebarRow] = []
  for item in tree {
    switch item {
    case .group(let name, let groupUnread, _, let feedRows):
      let listed = feedRows.filter { row in feedListed(state, unread, row.feed) }
      if !listed.isEmpty || state.selection == .folder(name) {
        rows.append(
          SidebarRow(
            selection: .folder(name), label: name, count: groupUnread, feed: nil, nested: false))
        for row in listed {
          rows.append(
            SidebarRow(
              selection: .feedView(row.feed.id), label: row.feed.title, count: row.unread,
              feed: row.feed, nested: true))
        }
      }
    case .loose(let row):
      if feedListed(state, unread, row.feed) {
        rows.append(
          SidebarRow(
            selection: .feedView(row.feed.id), label: row.feed.title, count: row.unread,
            feed: row.feed, nested: false))
      }
    }
  }
  return rows
}

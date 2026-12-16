import ReaderCore

/// A feed for tests, with any fields replaced through `changed(_:_:)`.
func sampleFeed() -> Feed {
  Feed(
    id: "feed-1",
    url: "https://example.com/feed",
    title: "Example",
    siteUrl: "https://example.com/",
    icon: "",
    renamed: false,
    folder: "",
    error: "",
    updatedAt: 100
  )
}

/// An entry for tests, with any fields replaced through `changed(_:_:)`.
func sampleEntry() -> Entry {
  Entry(
    id: "entry-1",
    feedId: "feed-1",
    guid: "guid-1",
    title: "Title",
    url: "https://example.com/1",
    published: 1000,
    dated: true,
    author: "",
    imageUrl: "",
    excerpt: "Start",
    summary: "",
    categories: ["News"],
    read: false,
    starred: false,
    addedAt: 2000,
    position: 0,
    bodyHash: "",
    updatedAt: 2000
  )
}

/// A copy of `value` with `change` applied, as Kotlin's `copy`.
func changed<Value>(_ value: Value, _ change: (inout Value) -> Void) -> Value {
  var copy = value
  change(&copy)
  return copy
}

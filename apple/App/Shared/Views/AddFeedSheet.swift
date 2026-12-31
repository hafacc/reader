import ReaderCore
import ReaderState
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
  /// An OPML feed list.
  static let opml = UTType(importedAs: "org.opml.opml", conformingTo: .xml)
}

/// The feed list as an OPML file, for the exporter.
struct OpmlFile: FileDocument {
  static let readableContentTypes: [UTType] = [.opml]

  /// The file's text.
  let text: String

  /// A file holding `text`.
  init(text: String) {
    self.text = text
  }

  init(configuration: ReadConfiguration) throws {
    text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: Data(text.utf8))
  }
}

private func looksLikeAddress(_ text: String) -> Bool {
  text.contains("://") || (text.contains(".") && !text.contains(where: \.isWhitespace))
}

/// What the address field says under itself.
private enum FieldMessage: Equatable {
  case hint
  case problem(FeedProblem)
  case noResults
}

/// Adding a feed in a sheet: an address or topic, search results, OPML import into a group, and
/// export.
struct AddFeedSheet: View {
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var message = FieldMessage.hint
  @State private var hits: [FeedHit] = []
  @State private var searching = false
  @State private var importGroup = ""
  @State private var importing = false
  @State private var exporting = false
  @FocusState private var fieldFocused: Bool

  var body: some View {
    let adding = app.state.adding || searching
    NavigationStack {
      Form {
        Section {
          HStack {
            Image(systemName: "magnifyingglass")
              .foregroundStyle(.secondary)
            TextField(Copy.findFeed, text: $query)
              .keyboardType(.URL)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .submitLabel(.go)
              .focused($fieldFocused)
              .onSubmit(submit)
              .onChange(of: query) { message = .hint }
          }
        } footer: {
          footer
        }
        Section {
          Button(action: submit) {
            Text(adding ? (searching ? Copy.searching : Copy.adding) : Copy.addFeed)
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.glassProminent)
          .controlSize(.large)
          .disabled(adding || query.trimmingCharacters(in: .whitespaces).isEmpty)
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
        }
        if !hits.isEmpty {
          Section {
            ForEach(hits, id: \.url) { hit in
              Button {
                subscribe(hit.url, fromField: false, searchIfItFails: false)
              } label: {
                HitRow(hit: hit)
              }
              .tint(.primary)
              .disabled(adding)
            }
          }
        }
        Section {
          GroupField(
            current: "", folders: app.view.folders, placeholder: Copy.importKeepFolders,
            enabled: !adding, onEdit: { group in importGroup = group })
          Button(Copy.importChoose, systemImage: "square.and.arrow.down") {
            importing = true
          }
          .disabled(adding)
        } header: {
          Text(Copy.importTitle)
        } footer: {
          Text(Copy.importBody)
        }
        if !app.state.feeds.isEmpty {
          Section {
            Button(Copy.exportOpml, systemImage: "square.and.arrow.up") {
              exporting = true
            }
          }
        }
      }
      .navigationTitle(Copy.addFeed)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(role: .close) {
            dismiss()
          }
        }
      }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.opml, .xml, .data]) {
        result in
        let source = (try? result.get()).flatMap(readCapped)
        let group = importGroup.trimmingCharacters(in: .whitespaces)
        Task { await app.importOpml(source, group: group.isEmpty ? nil : group) }
      }
      .fileExporter(
        isPresented: $exporting,
        document: OpmlFile(text: buildOpml(opmlFeedsOf(app.state.feeds))),
        contentType: .opml, defaultFilename: "reader.opml"
      ) { result in
        if case .failure = result {
          app.notify(Copy.exportFailed)
        }
      }
    }
    .presentationDetents([.large])
  }

  @ViewBuilder
  private var footer: some View {
    switch message {
    case .hint: Text(Copy.findHint)
    case .noResults: Text(Copy.noResults)
    case .problem(let problem):
      Label(problemText(problem), systemImage: "exclamationmark.circle")
        .foregroundStyle(.red)
    }
  }

  private func submit() {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    message = .hint
    if looksLikeAddress(text) {
      subscribe(text, fromField: true, searchIfItFails: !text.contains("://"))
    } else if !text.isEmpty {
      search(text, problem: nil)
    }
  }

  // When an address could not be added and was searched for instead, finding nothing gives the
  // address's problem.
  private func search(_ text: String, problem: FeedProblem?) {
    searching = true
    Task {
      let found = await app.model.searchFeeds(text)
      searching = false
      hits = found
      message = !found.isEmpty ? .hint : problem.map(FieldMessage.problem) ?? .noResults
    }
  }

  private func subscribe(_ address: String, fromField: Bool, searchIfItFails: Bool) {
    message = .hint
    Task {
      do {
        try await app.addFeed(address)
      } catch let failure as FeedProblemError {
        if searchIfItFails {
          search(address, problem: failure.problem)
        } else if fromField {
          message = .problem(failure.problem)
        } else {
          app.notify(problemText(failure.problem))
        }
      } catch {
        message = .problem(.noAnswer)
      }
    }
  }
}

/// A chosen file's text, or nil when it cannot be read or is larger than a feed may be.
private func readCapped(_ url: URL) -> String? {
  let access = url.startAccessingSecurityScopedResource()
  defer {
    if access {
      url.stopAccessingSecurityScopedResource()
    }
  }
  if let data = try? Data(contentsOf: url), Int64(data.count) <= maxBodyBytes {
    return String(decoding: data, as: UTF8.self)
  } else {
    return nil
  }
}

/// One search result: picture, name, description and how many follow it.
private struct HitRow: View {
  let hit: FeedHit

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      SiteIcon(
        source: hit.icon.isEmpty ? faviconFor(hit.url) : hit.icon, title: hit.title, size: 28)
      VStack(alignment: .leading, spacing: 2) {
        Text(hit.title)
          .font(.body.weight(.semibold))
          .lineLimit(1)
        if !hit.description.isEmpty {
          Text(hit.description)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(2)
        }
        Text(Copy.subscribers(hit.subscribers))
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

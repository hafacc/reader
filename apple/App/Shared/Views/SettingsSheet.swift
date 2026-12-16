import ReaderCore
import ReaderState
import SwiftUI

/// A group name field: type a name or pick one of `folders` from its menu; `placeholder` shows
/// while empty. `onCommit` gets the name when Return is pressed, a group is picked or the field is
/// left changed from `current`.
struct GroupField: View {
  /// The group set now.
  let current: String
  /// Group names in use.
  let folders: [String]
  /// What the field says while empty.
  let placeholder: String
  /// Whether it takes input.
  var enabled = true
  /// Called with every edit.
  var onEdit: (String) -> Void = { _ in }
  /// Called with the name once chosen.
  var onCommit: (String) -> Void = { _ in }

  @State private var text = ""
  @FocusState private var focused: Bool

  var body: some View {
    HStack {
      TextField(placeholder, text: $text)
        .focused($focused)
        .submitLabel(.done)
        .textInputAutocapitalization(.words)
        .onSubmit(commit)
        .onChange(of: text) { onEdit(text) }
        .onChange(of: focused) {
          if !focused {
            commit()
          }
        }
      if !folders.isEmpty {
        Menu {
          ForEach(folders, id: \.self) { name in
            Button(name) {
              text = name
              commit()
            }
          }
        } label: {
          Image(systemName: "chevron.up.chevron.down")
            .foregroundStyle(.secondary)
        }
        .accessibilityLabel(Copy.groupLabel)
      }
    }
    .disabled(!enabled)
    .onAppear { text = current }
    .onChange(of: current) { text = current }
  }

  private func commit() {
    if text.trimmingCharacters(in: .whitespaces) != current {
      onCommit(text)
    }
  }
}

/// A name field whose value is used when Return is pressed or the field is left; a blank one goes
/// back to `value`.
private struct NameField: View {
  let value: String
  let onCommit: (String) -> Void

  @State private var text = ""
  @FocusState private var focused: Bool

  var body: some View {
    TextField(Copy.nameLabel, text: $text)
      .focused($focused)
      .submitLabel(.done)
      .onSubmit(commit)
      .onChange(of: focused) {
        if !focused {
          commit()
        }
      }
      .onAppear { text = value }
      .onChange(of: value) { text = value }
  }

  private func commit() {
    if text.trimmingCharacters(in: .whitespaces).isEmpty {
      text = value
    } else if text != value {
      onCommit(text)
    }
  }
}

/// The current view's settings in a sheet: its name, sort, the reading font, words, filters, and
/// the feed's group and Unsubscribe or the group's removal.
struct SettingsSheet: View {
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  @Environment(\.readingFont) private var readingFont
  @State private var list = WordList.hide
  @State private var draft = ""
  @State private var confirmingRemoval = false
  @State private var detent = PresentationDetent.medium

  var body: some View {
    let state = app.state
    let view = app.view
    let selection = state.selection
    let feed: Feed? =
      if case .feedView(let id) = selection { state.feeds.first { item in item.id == id } } else {
        nil
      }
    let folder = if case .folder(let name) = selection { name } else { "" }
    let title = viewTitleText(view.viewTitle)
    NavigationStack {
      Form {
        if let feed, !feed.error.isEmpty {
          Section {
            Label(problemText(code: feed.error), systemImage: "exclamationmark.triangle")
              .foregroundStyle(.red)
          }
        }
        if let feed {
          Section(Copy.nameLabel) {
            NameField(value: title) { name in app.model.renameFeed(feed.id, name) }
          }
        } else if !folder.isEmpty {
          Section(Copy.nameLabel) {
            NameField(value: title) { name in app.model.renameFolder(folder, name) }
          }
        }
        Section {
          Picker(
            Copy.sortLabel,
            selection: Binding(
              get: { view.viewSettings.sort },
              set: { sort in
                app.model.changeSettings { settings in
                  var changed = settings
                  changed.sort = sort
                  return changed
                }
              })
          ) {
            Text(Copy.newest).tag(Sort.newest)
            Text(Copy.oldest).tag(Sort.oldest)
          }
        }
        Section {
          Picker(
            Copy.readingFontLabel,
            selection: Binding(
              get: { app.readingFont }, set: { font in app.chooseReadingFont(font) })
          ) {
            ForEach(ReadingFont.allCases, id: \.self) { font in
              Text(font.label).tag(font)
            }
          }
        } footer: {
          Text(Copy.readingFontHint)
        }
        // Starred lists what was starred by hand, so it offers only the sort.
        if selection != .starred {
          wordsSection(state: state, view: view)
          filtersSection(state: state, view: view)
        }
        if let feed {
          Section {
            GroupField(current: feed.folder, folders: view.folders, placeholder: Copy.noGroup) {
              name in
              app.model.setFolder(feed.id, name)
            }
          } header: {
            Text(Copy.groupLabel)
          } footer: {
            Text(Copy.groupHint)
          }
          Section {
            Button(Copy.unsubscribe, role: .destructive) {
              confirmingRemoval = true
            }
            .confirmationDialog(
              Copy.unsubscribe, isPresented: $confirmingRemoval, titleVisibility: .hidden
            ) {
              Button(Copy.unsubscribe, role: .destructive) {
                app.model.removeFeed(feed.id)
                dismiss()
              }
            }
          }
        } else if !folder.isEmpty {
          Section {
            Button(Copy.deleteGroup, role: .destructive) {
              confirmingRemoval = true
            }
            .confirmationDialog(
              Copy.deleteGroup, isPresented: $confirmingRemoval, titleVisibility: .visible
            ) {
              Button(Copy.deleteGroup, role: .destructive) {
                app.model.deleteFolder(folder)
                dismiss()
              }
            } message: {
              Text(Copy.deleteGroupHint)
            }
          } footer: {
            Text(Copy.deleteGroupHint)
          }
        }
      }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(role: .close) {
            dismiss()
          }
        }
      }
    }
    .presentationDetents([.medium, .large], selection: $detent)
    .onAppear {
      if app.sheetsStartLarge {
        detent = .large
      }
    }
    .presentationDragIndicator(.visible)
  }

  @ViewBuilder
  private func wordsSection(state: ReaderState, view: ReaderView) -> some View {
    let words = list == .hide ? view.hideWords : view.onlyWords
    let counts = wordCounts(view.baseEntries, words)
    Section {
      Picker(Copy.rulesLabel, selection: $list) {
        Text(Copy.actionHide).tag(WordList.hide)
        Text(Copy.actionOnly).tag(WordList.only)
      }
      .pickerStyle(.segmented)
      .listRowSeparator(.hidden)
      TextField(Copy.addPhrase, text: $draft)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(.done)
        .onSubmit(addWord)
      if !words.isEmpty {
        ChipRows {
          ForEach(byCount(words) { word in counts[word] ?? 0 }, id: \.self) { word in
            WordChip(
              word: word, count: counts[word] ?? 0,
              mixed: wordMixed(state.settings, view.filterFeedIds, list, word)
            ) {
              app.model.removeWord(list, word)
            }
          }
        }
      }
    } header: {
      Text(Copy.rulesLabel)
    } footer: {
      Text(Copy.filterHint)
    }
  }

  @ViewBuilder
  private func filtersSection(state: ReaderState, view: ReaderView) -> some View {
    let filters = view.filters
    if !filters.sections.isEmpty || !filters.groupOrder.groups.isEmpty {
      Section {
        FilterRows(
          sections: filters.sections.map { section in
            let ids = filters.feedsWithSection(section.place)
            return FilterChipItem(
              id: section.place, label: section.label, count: section.count,
              state: sectionState(state.settings, ids, section.place)
            ) {
              app.model.toggleSection(ids, section.place, fromArticle: false)
            }
          },
          topics: filters.groupOrder.groups.map { group in
            group.map { item in
              let ids = filters.feedsWithTopic(item.topic)
              return FilterChipItem(
                id: item.topic.lowercased(), label: item.topic, count: item.count,
                state: topicState(state.settings, ids, item.topic)
              ) {
                app.model.toggleTopic(ids, item.topic, fromArticle: false)
              }
            }
          })
      } header: {
        Text(Copy.filters)
      } footer: {
        Text(Copy.filtersHint)
      }
    }
  }

  private func addWord() {
    let word = draft.trimmingCharacters(in: .whitespaces)
    let view = app.view
    let words = list == .hide ? view.hideWords : view.onlyWords
    if !word.isEmpty,
      !words.contains(where: { known in known.caseInsensitiveCompare(word) == .orderedSame })
    {
      app.model.addWord(list, word)
    }
    draft = ""
  }
}

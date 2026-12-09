import ReaderState
import SwiftUI

/// What shows when the database cannot be opened: that the saved feeds could not be loaded, and a
/// button to try again.
struct StoreFailedScreen: View {
  /// The font for the title.
  let readingFont: ReadingFont
  /// Tries again to open the database.
  let retry: () -> Void

  var body: some View {
    ContentUnavailableView {
      Label {
        Text(Copy.storeFailedTitle)
          .font(readingFont.font(size: 28, relativeTo: .title).weight(.bold))
      } icon: {
        Logo()
          .frame(width: 56, height: 56)
      }
    } description: {
      Text(Copy.storeFailedBody)
    } actions: {
      Button(Copy.tryAgain, action: retry)
        .buttonStyle(.glassProminent)
        .controlSize(.large)
    }
  }
}

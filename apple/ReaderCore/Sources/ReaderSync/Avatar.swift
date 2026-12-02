import Foundation

private let googlePhotoHost = ".googleusercontent.com"

/// The start of a Google photo's size suffix such as `=s96-c` at the end of `address`, if it has
/// one.
private func googleSizeSuffixStart(_ address: String) -> String.Index? {
  let body = address.hasSuffix("-c") ? address.dropLast(2) : Substring(address)
  let digits = body.reversed().prefix { character in ("0"..."9").contains(character) }.count
  let marker = body.dropLast(digits)
  return digits > 0 && marker.hasSuffix("=s") ? marker.index(marker.endIndex, offsetBy: -2) : nil
}

/// The address to load an account photo from, `sizePx` pixels square.
///
/// Https only (empty otherwise), and for a Google photo, its size suffix (such as `=s96-c`) set to
/// that size so no larger picture is downloaded.
public func avatarPhotoAddress(_ photoUrl: String, sizePx: Int) -> String {
  let address = photoUrl.trimmingCharacters(in: .whitespacesAndNewlines)
  let afterScheme = address.hasPrefix("https://") ? address.dropFirst(8) : Substring(address)
  let host = afterScheme.prefix { character in character != "/" }
    .prefix { character in character != ":" }.lowercased()
  let lastSegment = address.split(separator: "/", omittingEmptySubsequences: false).last ?? ""
  if !address.lowercased().hasPrefix("https://") || host.isEmpty {
    return ""
  } else if !host.hasSuffix(googlePhotoHost) || address.contains("?") || address.contains("#") {
    return address
  } else if let suffix = googleSizeSuffixStart(address) {
    return address[..<suffix] + "=s\(sizePx)-c"
  } else if lastSegment.contains("=") {
    return address
  } else {
    return "\(address)=s\(sizePx)-c"
  }
}

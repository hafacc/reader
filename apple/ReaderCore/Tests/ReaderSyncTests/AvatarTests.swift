import Testing

@testable import ReaderSync

struct AvatarTests {
  @Test("a Google photo is asked for at the size shown") func googlePhotoSize() {
    #expect(
      avatarPhotoAddress("https://lh3.googleusercontent.com/a/abc=s96-c", sizePx: 88)
        == "https://lh3.googleusercontent.com/a/abc=s88-c")
    #expect(
      avatarPhotoAddress("https://lh3.googleusercontent.com/a/abc=s96", sizePx: 88)
        == "https://lh3.googleusercontent.com/a/abc=s88-c")
    #expect(
      avatarPhotoAddress("https://lh3.googleusercontent.com/a/abc", sizePx: 88)
        == "https://lh3.googleusercontent.com/a/abc=s88-c")
  }

  @Test("other photos are left as they are") func otherPhotos() {
    #expect(
      avatarPhotoAddress("https://example.com/me.png", sizePx: 88) == "https://example.com/me.png")
    #expect(
      avatarPhotoAddress("https://lh3.googleusercontent.com/a/abc=w100-h100", sizePx: 88)
        == "https://lh3.googleusercontent.com/a/abc=w100-h100")
  }

  @Test("only https photos are loaded") func httpsOnly() {
    #expect(avatarPhotoAddress("http://lh3.googleusercontent.com/a/abc=s96-c", sizePx: 88) == "")
    #expect(avatarPhotoAddress("", sizePx: 88) == "")
    #expect(avatarPhotoAddress("data:image/png;base64,AAAA", sizePx: 88) == "")
  }
}

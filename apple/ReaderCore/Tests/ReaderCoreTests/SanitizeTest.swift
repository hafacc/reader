import Testing

@testable import ReaderCore

struct SanitizeTest {
  @Test("scripts and styles go, captions are added under pictures")
  func scriptsGoCaptionsAdded() {
    let html = """
      <p style="color:red" onclick="x()">Hi<script>alert(1)</script></p>
                  <a href="/comic"><img src="/c.png" title="The joke"></a><form><input></form>
      """
    let clean = sanitize(html, baseUrl: "https://comic.example/today")
    #expect(!clean.contains("script"))
    #expect(!clean.contains("style"))
    #expect(!clean.contains("onclick"))
    #expect(!clean.contains("input"))
    #expect(clean.contains("https://comic.example/c.png"))
    #expect(clean.contains(#"<p class="alt-text">The joke</p>"#))
    #expect(clean.contains("</a>"))
  }

  @Test("short alt text is not a caption")
  func shortAltText() {
    #expect(!sanitize(#"<img src="https://x.example/a.png" alt="a cat">"#).contains("alt-text"))
    #expect(
      sanitize(#"<img src="https://x.example/a.png" alt="a cat looking at a dog">"#)
        .contains("a cat looking at a dog</p>"))
  }

  @Test("excerpts are plain text cut to length")
  func excerpts() {
    #expect(excerpt("<p>Hello</p>\n<p>world</p>") == "Hello world")
    #expect(excerpt("abcdefgh", limit: 5).count == 5)
    #expect(
      excerpt(
        "<style>p{}</style><script>x()</script><noscript>no</noscript><template>t</template><p>Shown</p>"
      ) == "Shown")
  }

  @Test("script links, handlers and embedded pages are removed")
  func unsafeRemoved() {
    let html = """
      <a href="javascript:alert(1)">a</a><a href="data:text/html,x">b</a>
                  <img src="data:image/png;base64,AA" onerror="x()"><iframe src="https://evil.example/"></iframe>
                  <style>p{}</style><form action="https://evil.example/"><input></form><div onmouseover="x()">c</div>
      """
    let clean = sanitize(html, baseUrl: "https://site.example/post")
    for unsafe in [
      "javascript:", "data:text", "onerror", "onmouseover", "iframe", "<style", "<form", "<input",
    ] {
      #expect(!clean.contains(unsafe), "\(unsafe)")
    }
    #expect(clean.contains("c</div>"))
    // Pictures written into the page itself stay, as on the web.
    #expect(clean.contains("src=\"data:image/png;base64,AA\""))
  }

  @Test("links move to https and srcset keeps data pictures whole while upgrading the rest")
  func linksMoveToHttps() {
    let clean = sanitize(
      #"<a href="http://site.example/x">x</a><img srcset="data:image/png;base64,AA,BB 1x, http://cdn.example/a.png 2x, ftp://f.example/b.png 3x">"#,
      baseUrl: "https://site.example/post")
    #expect(clean.contains("href=\"https://site.example/x\""))
    #expect(
      clean.contains("srcset=\"data:image/png;base64,AA,BB 1x, https://cdn.example/a.png 2x\""))
  }

  @Test("srcset candidates are read as browsers read them")
  func srcsetCandidatesRead() {
    #expect(
      srcsetCandidates(" a.png 1x,data:x,y, b.png 640w") == [
        SrcsetCandidate(address: "a.png", descriptor: "1x"),
        SrcsetCandidate(address: "data:x,y", descriptor: ""),
        SrcsetCandidate(address: "b.png", descriptor: "640w"),
      ])
  }

  @Test("classes, ids and styles go and srcset addresses resolve")
  func classesGo() {
    let clean = sanitize(
      #"<p class="x" id="y" style="color:red">t</p><img src="a.png" srcset="a.png 1x, /b.png 2x">"#,
      baseUrl: "https://site.example/blog/post")
    #expect(!clean.contains("class="))
    #expect(!clean.contains("id="))
    #expect(!clean.contains("style="))
    #expect(
      clean.contains(
        "srcset=\"https://site.example/blog/a.png 1x, https://site.example/b.png 2x\""))
  }

  @Test("article pictures move to https")
  func picturesMoveToHttps() {
    let clean = sanitize(
      #"<img src="http://p.example/a.png" srcset="http://p.example/a.png 1x, http://p.example/b.png 2x">"#,
      baseUrl: "https://s.example/post")
    #expect(!clean.contains("http://"))
    #expect(clean.contains("https://p.example/b.png 2x"))
  }

  @Test("plain bodies are escaped paragraphs")
  func plainBodies() {
    #expect(plainBody(" a <b> & c ") == "<p>a &lt;b&gt; &amp; c</p>")
    #expect(plainBody("  ") == "")
  }

  @Test("relative addresses resolve against the article and need one")
  func relativeAddresses() {
    let clean = sanitize(
      #"<a href="../other">x</a><img src="pic.png">"#, baseUrl: "https://site.example/blog/post")
    #expect(clean.contains("https://site.example/other"))
    #expect(clean.contains("https://site.example/blog/pic.png"))
    #expect(!sanitize(#"<img src="pic.png">"#).contains("pic.png"))
  }
}

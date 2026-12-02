import Foundation
import SwiftSoup

/// Deepest an element may sit below its document, the limit jsoup's parser holds markup to.
let maxElementDepth = 512

/// Whether any element sits deeper than ``maxElementDepth`` below the document.
func tooDeep(_ document: Document) -> Bool {
  var pending: [(element: Element, depth: Int)] = [(document, 0)]
  var found = false
  while !found, let (element, depth) = pending.popLast() {
    if depth > maxElementDepth {
      found = true
    } else {
      pending += element.children().array().map { child in (child, depth + 1) }
    }
  }
  return found
}

/// A parsed document as it is, or as its text alone when its markup is nested deeper than
/// ``maxElementDepth``. SwiftSoup's parser keeps any depth, and its changes to a tree recurse up
/// it, which for such markup overflows a thread's stack (and takes time for each node).
private func capped(_ document: Document, _ baseUrl: String) throws -> Document {
  if tooDeep(document) {
    try SwiftSoup.parseBodyFragment(plainBody(try document.text()), baseUrl)
  } else {
    document
  }
}

/// An HTML fragment parsed into a document's body, as text alone when nested too deep.
func parseBodyCapped(_ html: String, _ baseUrl: String = "") throws -> Document {
  try capped(try SwiftSoup.parseBodyFragment(html, baseUrl), baseUrl)
}

/// An HTML page parsed, as text alone when nested too deep.
func parseCapped(_ html: String) throws -> Document {
  try capped(try SwiftSoup.parse(html), "")
}

/// Stack for work with SwiftSoup: its parser's frames are large enough in debug and sanitizer
/// builds to overflow the 512 KB of a worker thread, where Swift concurrency runs.
let largeStackSize = 4 << 20

/// A value handed between threads.
private final class Handoff<Value>: @unchecked Sendable {
  var value: Value?
}

/// The result of `work`, run on a thread with a stack of ``largeStackSize`` unless this one has as
/// much. The calling thread waits for it.
func onLargeStack<Value>(_ work: () -> Value) -> Value {
  if pthread_get_stacksize_np(pthread_self()) >= largeStackSize {
    return work()
  } else {
    return withoutActuallyEscaping(work) { escaping in
      let task = Handoff<() -> Value>()
      task.value = escaping
      let result = Handoff<Value>()
      let done = DispatchSemaphore(value: 0)
      let thread = Thread {
        result.value = task.value?()
        // let go of the work before the caller returns, as it must not outlive the call
        task.value = nil
        done.signal()
      }
      thread.stackSize = largeStackSize
      thread.start()
      done.wait()
      // set before the signal
      return result.value!
    }
  }
}

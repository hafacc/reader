import ReaderCore
import ReaderSync
import Testing

@testable import ReaderState

struct LoadGateTests {
  private let timing = GateTiming()

  /// The gate after each of `steps`, a busy flag at a time, from the app opening at 0.
  private func run(_ steps: (busy: Bool, now: Int64)...) -> LoadGate {
    steps.reduce(LoadGate.started(0)) { gate, step in gate.step(busy: step.busy, now: step.now) }
  }

  @Test("holds the person from the start without the logo")
  func holdsFromStart() {
    let gate = LoadGate.started(0)
    #expect(gate.phase == .waiting)
    #expect(gate.blocks)
    #expect(gate.wakeAt() == timing.delayMs)
  }

  @Test("an instant load never shows the logo")
  func instantLoad() {
    #expect(run((true, 50)).phase == .waiting)
    #expect(run((true, 50), (false, 120)).phase == .open)
  }

  @Test("a slow load shows the logo then lets the person in")
  func slowLoad() {
    let shown = run((true, timing.delayMs))
    #expect(shown.phase == .shown)
    #expect(shown.shownSince == timing.delayMs)
    let done = shown.step(busy: false, now: timing.delayMs + timing.minShownMs + 1)
    #expect(done.phase == .open)
    #expect(done.wakeAt() == nil)
  }

  @Test("the logo stays its shortest time")
  func logoStays() {
    let early = run((true, timing.delayMs), (false, timing.delayMs + 100))
    #expect(early.phase == .shown)
    #expect(early.wakeAt() == timing.delayMs + timing.minShownMs)
    #expect(early.step(busy: false, now: timing.delayMs + timing.minShownMs).phase == .open)
  }

  @Test("a load that runs too long lets the person in")
  func tooLong() {
    let late = run((true, timing.delayMs), (true, timing.timeoutMs))
    #expect(late.phase == .open)
    #expect(late.timedOut)
    #expect(late.wakeAt() == nil)
    #expect(!late.step(busy: true, now: timing.timeoutMs * 2).blocks)
  }

  @Test("a new load starts over")
  func newLoad() {
    let later = run((false, 10), (true, 1000))
    #expect(later.phase == .waiting)
    #expect(later.busySince == 1000)
    #expect(later.step(busy: true, now: 1000 + timing.delayMs).phase == .shown)
  }

  @Test("a load after one that timed out holds again")
  func afterTimeout() {
    let next = run(
      (true, timing.timeoutMs), (false, timing.timeoutMs + 1), (true, timing.timeoutMs + 2))
    #expect(next.phase == .waiting)
    #expect(!next.timedOut)
  }

  @Test("wakes for the logo, then for the time limit")
  func wakes() {
    #expect(run((true, 10)).wakeAt() == timing.delayMs)
    #expect(run((true, timing.delayMs)).wakeAt() == timing.timeoutMs)
  }

  @Test("the account holds the person while it arrives, but not offline or failing")
  func accountHolds() {
    let loaded = ReaderState(loaded: true)
    let email = "reader@example.com"
    #expect(loadingBusy(ReaderState(), SyncReport(status: .off), awaited: false))
    #expect(!loadingBusy(loaded, SyncReport(status: .off), awaited: true))
    #expect(loadingBusy(loaded, SyncReport(status: .connecting), awaited: true))
    #expect(loadingBusy(loaded, SyncReport(status: .syncing, email: email), awaited: true))
    #expect(!loadingBusy(loaded, SyncReport(status: .offline, email: email), awaited: true))
    #expect(!loadingBusy(loaded, SyncReport(status: .error, email: email), awaited: true))
    #expect(
      !loadingBusy(loaded, SyncReport(status: .synced, email: email, caughtUp: true), awaited: true)
    )
    #expect(!loadingBusy(loaded, SyncReport(status: .syncing, email: email), awaited: false))
    #expect(
      loadingBusy(ReaderState(loaded: true, importing: 1), SyncReport(status: .off), awaited: false)
    )
  }
}

@MainActor
@Suite(.serialized)
struct LoadingScreenTests {
  private let clock = VirtualClock(now: 0)
  private let timing = GateTiming()

  @Test("a quick load lets the person in without the logo")
  func quickLoad() async {
    var letIn = 0
    let screen = LoadingScreen(clock: clock) { letIn += 1 }
    #expect(screen.gate.phase == .waiting)
    await clock.advance(by: 100)
    screen.setBusy(false)
    #expect(screen.gate.phase == .open)
    #expect(letIn == 1)
  }

  @Test("a slow load shows the logo on time, keeps it its shortest time, then lets the person in")
  func slowLoad() async {
    var letIn = 0
    let screen = LoadingScreen(clock: clock) { letIn += 1 }
    await clock.advance(by: timing.delayMs)
    #expect(screen.gate.phase == .shown)
    await clock.advance(by: 100)
    screen.setBusy(false)
    #expect(screen.gate.phase == .shown)
    #expect(letIn == 0)
    await clock.advance(by: timing.minShownMs)
    #expect(screen.gate.phase == .open)
    #expect(letIn == 1)
  }

  @Test("a load that runs too long lets the person in and goes on behind")
  func tooLong() async {
    var letIn = 0
    let screen = LoadingScreen(clock: clock) { letIn += 1 }
    await clock.advance(by: timing.timeoutMs)
    #expect(screen.gate.phase == .open)
    #expect(screen.gate.timedOut)
    #expect(letIn == 1)
    screen.setBusy(false)
    screen.setBusy(true)
    #expect(screen.gate.phase == .waiting)
  }
}

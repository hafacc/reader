import Observation
import ReaderCore
import ReaderSync

/// Whether something that can still change the lists is loading: the stored data, the first
/// check of imported feeds, or, while the person waits for it (`awaited`), the signed-in
/// account's data: sync is starting, or it has not caught up and is neither offline nor failing.
public func loadingBusy(_ state: ReaderState, _ sync: SyncReport, awaited: Bool) -> Bool {
  let arriving =
    sync.status == .connecting
    || (!sync.caughtUp && (sync.status == .syncing || sync.status == .synced))
  return !state.loaded || state.importing > 0 || (awaited && arriving)
}

/// Longest time, in milliseconds, the loading screen waits at opening for the checks of feeds
/// past their due time; checks still running then go on behind it, and what they bring waits
/// for the lists to be settled. The same as the web app's `OPENING_WAIT_MS`.
public let openingWaitMs: Int64 = 1_000

/// Whether the loading screen covers `drawn`, the state the screens draw now (nil before the
/// first). It does while `gate` holds the person, and, since what is drawn is worked out late,
/// until that has loaded and holds the lists as they were settled by the last of `letIns` times
/// the gate opened.
public func covers(_ gate: LoadGate, drawn: ReaderState?, letIns: Int) -> Bool {
  if let drawn {
    gate.blocks || !drawn.loaded || drawn.letIns < letIns
  } else {
    true
  }
}

/// What the loading screen shows.
public enum GatePhase: Sendable, Hashable {
  /// Nothing: the person is let in.
  case open

  /// No moving logo for a moment, so a quick load shows none: blank, or as the app opens the still
  /// logo of the launch screen.
  case waiting

  /// The turning logo.
  case shown
}

/// How long the loading screen waits, stays and holds out.
public struct GateTiming: Sendable, Hashable {
  /// How long a load runs before the logo shows.
  public var delayMs: Int64
  /// Shortest time the logo stays once shown, so it never flickers.
  public var minShownMs: Int64
  /// Longest time a load holds the person; after it they are let in and the load goes on behind.
  public var timeoutMs: Int64

  /// Timings; each defaults to the app's own.
  public init(delayMs: Int64 = 300, minShownMs: Int64 = 700, timeoutMs: Int64 = 15_000) {
    self.delayMs = delayMs
    self.minShownMs = minShownMs
    self.timeoutMs = timeoutMs
  }
}

/// The loading screen, which holds the person while what can still change the lists loads;
/// `step(busy:now:timing:)` moves it on. It matches the web app's `load-gate.ts`.
public struct LoadGate: Sendable, Hashable {
  /// What the screen shows now.
  public var phase: GatePhase
  /// When the current load began; nil when nothing is loading.
  public var busySince: Int64?
  /// When the logo appeared; nil when it is not shown.
  public var shownSince: Int64?
  /// Whether the current load ran out of time, so it goes on without holding anyone.
  public var timedOut: Bool

  /// A loading screen; open with nothing loading by default.
  public init(
    phase: GatePhase = .open, busySince: Int64? = nil, shownSince: Int64? = nil,
    timedOut: Bool = false
  ) {
    self.phase = phase
    self.busySince = busySince
    self.shownSince = shownSince
    self.timedOut = timedOut
  }

  /// A loading screen whose load begins at `now`, as when the app opens.
  public static func started(_ now: Int64) -> LoadGate {
    LoadGate(phase: .waiting, busySince: now)
  }

  /// Whether the screen holds the person: nothing behind it takes taps or keys.
  public var blocks: Bool { phase != .open }

  /// The loading screen at `now`, with `busy` saying whether something that can still change
  /// the lists is loading.
  ///
  /// A load holds the person behind a still screen at first, and behind the turning logo once
  /// it has run ``GateTiming/delayMs``; an instant load never shows it. Once shown, the logo
  /// stays at least ``GateTiming/minShownMs``. A load still running after
  /// ``GateTiming/timeoutMs`` lets the person in and holds no one until it ends; the next one
  /// starts over.
  public func step(busy: Bool, now: Int64, timing: GateTiming = GateTiming()) -> LoadGate {
    let since = busySince ?? now
    if !busy {
      if phase == .shown, let shown = shownSince, now < shown + timing.minShownMs {
        var held = self
        held.busySince = nil
        held.timedOut = false
        return held
      } else {
        return LoadGate()
      }
    } else if timedOut {
      var open = self
      open.phase = .open
      open.shownSince = nil
      return open
    } else if now - since >= timing.timeoutMs {
      return LoadGate(phase: .open, busySince: since, shownSince: nil, timedOut: true)
    } else if phase == .shown {
      var shown = self
      shown.busySince = since
      return shown
    } else if now - since >= timing.delayMs {
      return LoadGate(phase: .shown, busySince: since, shownSince: now)
    } else {
      return LoadGate(phase: .waiting, busySince: since)
    }
  }

  /// When the screen next changes on its own, for a timer; nil when it will not.
  public func wakeAt(timing: GateTiming = GateTiming()) -> Int64? {
    var times: [Int64] = []
    if let since = busySince, !timedOut {
      times.append(since + timing.timeoutMs)
      if phase == .waiting {
        times.append(since + timing.delayMs)
      }
    }
    // A load that ended while the logo was up lets the person in once it has stayed long enough.
    if phase == .shown, busySince == nil, let shown = shownSince {
      times.append(shown + timing.minShownMs)
    }
    return times.min()
  }
}

/// The loading screen as it runs: steps its ``LoadGate`` whenever what is loading changes and
/// whenever the gate asks to wake, for SwiftUI to observe.
///
/// It starts holding the person, as the app opens. The app reports what is loading with
/// ``setBusy(_:)``: the opening checks (``ReaderModel/openChecks(waitMs:)``) still running, or
/// ``loadingBusy(_:_:awaited:)`` of the model's state and the sync report. When the gate lets the
/// person in, `onLetIn` runs; the app then calls ``ReaderModel/letIn()`` and stops awaiting the
/// account until the person next signs in.
///
/// ```swift
/// let screen = LoadingScreen { model.letIn() }
/// screen.setBusy(opening || loadingBusy(model.state, report, awaited: awaited))
/// if screen.gate.phase == .shown { /* the turning logo */ }
/// ```
@MainActor
@Observable
public final class LoadingScreen {
  /// The loading screen now.
  public private(set) var gate: LoadGate

  @ObservationIgnored private let clock: any SyncClock
  @ObservationIgnored private let timing: GateTiming
  @ObservationIgnored private let onLetIn: @MainActor () -> Void
  @ObservationIgnored private var busy = true
  @ObservationIgnored private var timer: Task<Void, Never>?

  /// A loading screen holding the person from now, with `clock` for its time and waits.
  public init(
    clock: any SyncClock = SystemSyncClock(), timing: GateTiming = GateTiming(),
    onLetIn: @escaping @MainActor () -> Void
  ) {
    self.clock = clock
    self.timing = timing
    self.onLetIn = onLetIn
    gate = LoadGate.started(clock.now())
    arm()
  }

  /// Say whether something that can still change the lists is loading; repeating the same
  /// answer changes nothing.
  public func setBusy(_ next: Bool) {
    if next != busy {
      busy = next
      stepGate()
    }
  }

  /// Move the gate on, letting the person in when it opens, and wait for its next change.
  private func stepGate() {
    let before = gate
    gate = before.step(busy: busy, now: clock.now(), timing: timing)
    if before.blocks && !gate.blocks {
      onLetIn()
    }
    arm()
  }

  private func arm() {
    timer?.cancel()
    timer = nil
    if let wake = gate.wakeAt(timing: timing) {
      let clock = self.clock
      timer = Task { [weak self] in
        do {
          try await clock.sleep(milliseconds: max(0, wake - clock.now()))
          self?.stepGate()
        } catch {
          // replaced by a newer step
        }
      }
    }
  }
}

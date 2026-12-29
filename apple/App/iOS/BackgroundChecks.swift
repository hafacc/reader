import BackgroundTasks
import Foundation
import ReaderCore
import ReaderState
import UIKit
import os

private let logger = Logger(subsystem: "cc.hafa.reader", category: "checks")

// Wait before the next refresh when a run never got to ask for one.
private let fallbackMs: Int64 = 60 * 60 * 1000

// Longest a run whose time is up may take to save what it found.
private let stopLimit = Duration.seconds(2)

private let plannedKey = "refresh-planned"

/// When feeds are checked outside the screens' own refreshes, as Android's `RefreshAlarm` and the
/// timer in its `ReaderApplication`.
///
/// iOS wakes the app for one background app refresh (`cc.hafa.reader.checkFeeds`), no sooner than
/// asked and when it sees fit, and the due feeds and those nearly due are checked then. The refresh
/// is asked for at launch, when feeds change, when the app leaves the screen, and at the start and
/// end of each run, so one is always pending. While a scene is in the foreground due feeds are
/// checked every ``dueCheckMs``, and at once on coming back; checks still running when the app
/// leaves the screen get the time iOS allows to finish.
@MainActor
final class BackgroundChecks {
  /// The background task's identifier, listed in `Info-iOS.plist`.
  static let taskIdentifier = "cc.hafa.reader.checkFeeds"

  /// The reader whose feeds are checked; set once the database is open, which asks for the next
  /// refresh, as each change of its feeds does.
  var model: ReaderModel? {
    didSet { followFeeds() }
  }

  /// Called each time a scene comes to the foreground.
  var onForeground: @MainActor () -> Void = {}

  /// Sends the changes still waiting to go to the account, and returns once they have gone or
  /// waiting is over; called when the last scene leaves the foreground.
  var onBackground: @MainActor () async -> Void = {}

  /// Whether a scene has been in the foreground since the app started.
  private(set) var shown = false

  private var foregroundScenes = 0
  private var dueTimer: Task<Void, Never>?
  private var finishing = UIBackgroundTaskIdentifier.invalid
  private var sending = UIBackgroundTaskIdentifier.invalid
  private var observers: [any NSObjectProtocol] = []
  private var following: Task<Void, Never>?
  // Whether a background refresh is under way; it asks for the next one when it ends.
  private var running = false
  // When the refresh was last asked for; kept because a task does not say when it was due.
  private var planned: Int64? {
    get { UserDefaults.standard.object(forKey: plannedKey) as? Int64 }
    set { UserDefaults.standard.set(newValue, forKey: plannedKey) }
  }

  /// Register the background task and follow the scenes.
  ///
  /// Make it before the app finishes launching, as iOS requires of the registration.
  init() {
    let registered = BGTaskScheduler.shared.register(
      forTaskWithIdentifier: Self.taskIdentifier, using: .main
    ) { [weak self] task in
      MainActor.assumeIsolated {
        if let refresh = task as? BGAppRefreshTask, let self {
          self.run(refresh)
        } else {
          task.setTaskCompleted(success: false)
        }
      }
    }
    if !registered {
      logger.warning("background refresh could not be registered")
    }
    if let next = restoredRefreshAt(planned, nowMs: currentTimeMillis()) {
      submit(next)
    }
    let center = NotificationCenter.default
    observers = [
      center.addObserver(
        forName: UIScene.willEnterForegroundNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.sceneEnteredForeground() }
      },
      center.addObserver(
        forName: UIScene.didEnterBackgroundNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.sceneEnteredBackground() }
      },
    ]
  }

  /// Keep the app running while checks a refresh left to the background finish, for as long as
  /// iOS allows; the reader calls this when it queues checks it does not wait for.
  func finishInBackground() {
    if finishing == .invalid, let model {
      // iOS calls the expiration handler only for the task still running, which is `finishing`
      let started = UIApplication.shared.beginBackgroundTask(withName: "Finish feed checks") {
        [weak self] in
        MainActor.assumeIsolated {
          if let self {
            self.endFinishing(self.finishing)
          }
        }
      }
      finishing = started
      Task {
        await model.awaitChecks()
        await model.awaitWrites()
        endFinishing(started)
      }
    }
  }

  /// End the background task `task` if it is still the one running; a later one is left alone.
  private func endFinishing(_ task: UIBackgroundTaskIdentifier) {
    if task != .invalid && finishing == task {
      UIApplication.shared.endBackgroundTask(task)
      finishing = .invalid
    }
  }

  private func sceneEnteredForeground() {
    // Coming back checks what fell due meanwhile, since iOS may have held back the background
    // refresh; the first time leaves that to the checks the screen makes when it opens.
    let returning = shown
    shown = true
    foregroundScenes += 1
    onForeground()
    if dueTimer == nil {
      dueTimer = Task { [weak self] in
        if !returning {
          try? await Task.sleep(for: .milliseconds(dueCheckMs))
        }
        while !Task.isCancelled {
          await self?.model?.queueDue()
          try? await Task.sleep(for: .milliseconds(dueCheckMs))
        }
      }
    }
  }

  private func sceneEnteredBackground() {
    foregroundScenes = max(foregroundScenes - 1, 0)
    if foregroundScenes == 0 {
      dueTimer?.cancel()
      dueTimer = nil
      Task { await schedule() }
      sendChanges()
    }
  }

  /// Keep the app running, for as long as iOS allows, while ``onBackground`` sends what is waiting.
  private func sendChanges() {
    // one at a time, so the expiration handler below ends only the task still running
    endSending(sending)
    let started = UIApplication.shared.beginBackgroundTask(withName: "Send changes") {
      [weak self] in
      MainActor.assumeIsolated {
        if let self {
          self.endSending(self.sending)
        }
      }
    }
    sending = started
    Task {
      await onBackground()
      endSending(started)
    }
  }

  /// End the background task `task` if it is still the one sending; a later one is left alone.
  private func endSending(_ task: UIBackgroundTaskIdentifier) {
    if task != .invalid && sending == task {
      UIApplication.shared.endBackgroundTask(task)
      sending = .invalid
    }
  }

  /// Ask for the next refresh now and each time feeds are added, moved or removed.
  private func followFeeds() {
    following?.cancel()
    if let model {
      following = Task { [weak self] in
        var known: [String]?
        for await feeds in Observations({ model.state.feeds.map { feed in feed.id + feed.url } })
        where feeds != known {
          known = feeds
          await self?.schedule()
        }
      }
    }
  }

  /// Ask iOS for the next background refresh, or for none while there are no feeds; `afterRun` when
  /// one has just ended, so the time it fell back on does not count. Does nothing during one.
  private func schedule(afterRun: Bool = false) async {
    do {
      let next = try await model?.nextRefresh(setFor: afterRun ? nil : planned)
      if model != nil && (afterRun || !running) {
        if let next {
          submit(next)
        } else {
          planned = nil
          BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
        }
      }
    } catch {
      logger.warning("the next refresh could not be chosen: \(String(describing: error))")
    }
  }

  /// Ask iOS for a background refresh no sooner than `next`, instead of any asked for before.
  private func submit(_ next: Int64) {
    planned = next
    let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
    request.earliestBeginDate = Date(timeIntervalSince1970: Double(next) / 1000)
    do {
      try BGTaskScheduler.shared.submit(request)
    } catch {
      logger.warning("background refresh not scheduled: \(String(describing: error))")
    }
  }

  private func run(_ task: BGAppRefreshTask) {
    let record = RunRecord(planned: planned, started: currentTimeMillis())
    running = true
    // Before any work, so a run that is killed does not end the timer.
    submit(currentTimeMillis() + fallbackMs)
    let model = model
    let ending = RefreshEnding(task) { [weak self] expired in
      self?.running = false
      record.log(expired: expired)
    }
    let work = Task {
      var succeeded = model != nil
      do {
        try await model?.refreshDue()
        await model?.awaitWrites()
      } catch {
        succeeded = false
        logger.warning("background checks failed: \(String(describing: error))")
      }
      if !Task.isCancelled {
        // Before the task is completed, since iOS may suspend the app at once then.
        await schedule(afterRun: true)
        ending.end(success: succeeded)
      }
    }
    task.expirationHandler = {
      Task { @MainActor in
        work.cancel()
        Task {
          try? await Task.sleep(for: stopLimit)
          ending.end(success: false, expired: true)
        }
        // With a screen up the checks go on.
        if self.foregroundScenes == 0 {
          await model?.stopBackgroundChecks()
        }
        ending.end(success: false, expired: true)
      }
    }
  }
}

/// When one background run was asked for, started and ended; written to the log only, to learn why
/// runs come late.
private struct RunRecord {
  /// When it was asked for, in milliseconds since the epoch; nil if unknown.
  let planned: Int64?
  /// When it started.
  let started: Int64

  /// Log the run as ending now, `expired` when its time ran out.
  func log(expired: Bool) {
    func time(_ millis: Int64?) -> String {
      millis.map { value in
        Date(timeIntervalSince1970: Double(value) / 1000).formatted(.iso8601)
      } ?? "unknown"
    }
    let line =
      "run planned=\(time(planned)) started=\(time(started)) ended=\(time(currentTimeMillis())) expired=\(expired)"
    logger.notice("\(line, privacy: .public)")
  }
}

/// Completes a background refresh exactly once, whether its checks finish or its time runs out.
@MainActor
private final class RefreshEnding {
  private let task: BGAppRefreshTask
  private let onEnd: @MainActor (Bool) -> Void
  private var ended = false

  /// Wait to complete `task`, calling `onEnd` just before with whether its time ran out.
  init(_ task: BGAppRefreshTask, onEnd: @escaping @MainActor (Bool) -> Void) {
    self.task = task
    self.onEnd = onEnd
  }

  /// Complete the task unless it already is.
  func end(success: Bool, expired: Bool = false) {
    if !ended {
      ended = true
      onEnd(expired)
      task.setTaskCompleted(success: success)
    }
  }
}

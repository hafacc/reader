import BackgroundTasks
import Foundation
import ReaderCore
import ReaderState
import UIKit
import os

private let logger = Logger(subsystem: "cc.hafa.reader", category: "checks")

/// When feeds are checked outside the screens' own refreshes, as Android's `RefreshWorker` and
/// the timer in its `ReaderApplication`.
///
/// iOS wakes the app for a background app refresh (`cc.hafa.reader.checkFeeds`) at most as soon as
/// the earliest feed falls due, and checks the due feeds then. While a scene is in the foreground
/// it checks due feeds every ``dueCheckMs``, and at once on coming back; checks still running when
/// the app leaves the screen get the time iOS allows to finish.
@MainActor
final class BackgroundChecks {
  /// The background task's identifier, listed in `Info-iOS.plist`.
  static let taskIdentifier = "cc.hafa.reader.checkFeeds"

  /// The reader whose feeds are checked; set once the database is open.
  var model: ReaderModel?

  /// Called each time a scene comes to the foreground.
  var onForeground: @MainActor () -> Void = {}

  /// Sends the changes still waiting to go to the account, and returns once they have gone or
  /// waiting is over; called when the last scene leaves the foreground.
  var onBackground: @MainActor () async -> Void = {}

  /// The time, in milliseconds, of the earliest feed's next check, nil for no feeds; set once the
  /// database is open.
  var earliestCheck: @MainActor () async -> Int64? = { nil }

  /// Whether a scene has been in the foreground since the app started.
  private(set) var shown = false

  private var foregroundScenes = 0
  private var dueTimer: Task<Void, Never>?
  private var finishing = UIBackgroundTaskIdentifier.invalid
  private var sending = UIBackgroundTaskIdentifier.invalid
  private var observers: [any NSObjectProtocol] = []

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
      schedule()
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

  /// Ask iOS for a background refresh once the earliest feed falls due, and no sooner than the
  /// schedule's shortest wait; none while there are no feeds.
  func schedule() {
    Task {
      if let earliest = await earliestCheck() {
        let soonest = currentTimeMillis() + minIntervalMs
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = Date(
          timeIntervalSince1970: Double(max(earliest, soonest)) / 1000)
        do {
          try BGTaskScheduler.shared.submit(request)
        } catch {
          logger.warning("background refresh not scheduled: \(String(describing: error))")
        }
      }
    }
  }

  private func run(_ task: BGAppRefreshTask) {
    let model = model
    let ending = RefreshEnding(task) { [weak self] in self?.schedule() }
    let work = Task {
      do {
        try await model?.refreshDue()
        await model?.awaitWrites()
      } catch {
        logger.warning("background checks failed: \(String(describing: error))")
      }
      ending.end(success: !Task.isCancelled)
    }
    // iOS wants the task completed as soon as its time is up, while checks may still be waited on
    task.expirationHandler = {
      Task { @MainActor in
        work.cancel()
        ending.end(success: false)
      }
    }
  }
}

/// Completes a background refresh exactly once, whether its checks finish or its time runs out,
/// and asks for the next one.
@MainActor
private final class RefreshEnding {
  private let task: BGAppRefreshTask
  private let then: @MainActor () -> Void
  private var ended = false

  /// Wait to complete `task`, calling `then` once it is.
  init(_ task: BGAppRefreshTask, then: @escaping @MainActor () -> Void) {
    self.task = task
    self.then = then
  }

  /// Complete the task unless it already is.
  func end(success: Bool) {
    if !ended {
      ended = true
      task.setTaskCompleted(success: success)
      then()
    }
  }
}

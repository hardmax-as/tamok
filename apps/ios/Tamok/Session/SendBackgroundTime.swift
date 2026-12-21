import BackgroundTasks
import UIKit

/// Time iOS gives a send that started in the foreground to finish after the user leaves the app (TAM-182).
protocol BackgroundTime: AnyObject {
  /// `uploads`: the send carries files, which can take minutes on a mobile network. `expired` runs on the main actor
  /// when the time is up, or when the user stops the send from the system's progress view.
  func begin(uploads: Bool, expired: @escaping @MainActor @Sendable () -> Void) -> any BackgroundTimeTask
}

protocol BackgroundTimeTask: AnyObject {
  var isInBackground: Bool { get }
  /// How far the send has come, from 0 to 1, and one line about it. iOS shows both, on the Lock Screen too, so the
  /// line never holds session text or file names.
  func report(_ fraction: Double, status: String)
  /// Ends the task. Ending it again does nothing.
  func end(delivered: Bool)
}

/// `UIApplication.beginBackgroundTask`, about 30 seconds, for every send. One with files also asks for a
/// `BGContinuedProcessingTask`, which iOS lets run for as long as it makes progress and shows to the user. The
/// Simulator, and a system without room for one, refuse it: then the short time is all there is.
final class SystemBackgroundTime: BackgroundTime {
  func begin(uploads: Bool, expired: @escaping @MainActor @Sendable () -> Void) -> any BackgroundTimeTask {
    let task = SystemBackgroundTask(expired: expired)
    task.beginShortTime()
    if uploads {
      task.requestLongTime()
    }
    return task
  }
}

/// The part of `BGContinuedProcessingTask` a send uses; tests pass a fake, because only iOS can create the real one.
protocol LongRunningTask: AnyObject {
  var progress: Progress { get }
  func updateTitle(_ title: String, subtitle: String)
  func setTaskCompleted(success: Bool)
}

extension BGContinuedProcessingTask: LongRunningTask {}

final class SystemBackgroundTask: BackgroundTimeTask {
  static let title = "Sending message"
  static let units: Int64 = 1000

  private let expired: @MainActor @Sendable () -> Void
  private var shortTime = UIBackgroundTaskIdentifier.invalid
  private var longTime: (any LongRunningTask)?
  private var requestedIdentifier: String?
  private var latest: (fraction: Double, status: String) = (0, "Starting…")
  private var isOver = false

  private let appIsActive: () -> Bool

  init(
    expired: @escaping @MainActor @Sendable () -> Void,
    appIsActive: @escaping () -> Bool = { UIApplication.shared.applicationState == .active }
  ) {
    self.expired = expired
    self.appIsActive = appIsActive
  }

  var isInBackground: Bool {
    !appIsActive()
  }

  func report(_ fraction: Double, status: String) {
    latest = (fraction, status)
    showProgress()
  }

  func end(delivered: Bool) {
    guard !isOver else { return }
    isOver = true
    endShortTime()
    if let longTime {
      if delivered {
        longTime.progress.completedUnitCount = Self.units
      }
      longTime.setTaskCompleted(success: delivered)
    } else if let requestedIdentifier {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: requestedIdentifier)
    }
    longTime = nil
    requestedIdentifier = nil
  }

  // MARK: The short time

  fileprivate func beginShortTime() {
    shortTime = UIApplication.shared.beginBackgroundTask(withName: Self.title) { [weak self] in
      self?.shortTimeExpired()
    }
  }

  /// Only the end of the send's time while no longer task runs.
  func shortTimeExpired() {
    endShortTime()
    if longTime == nil {
      expire()
    }
  }

  private func endShortTime() {
    guard shortTime != .invalid else { return }
    UIApplication.shared.endBackgroundTask(shortTime)
    shortTime = .invalid
  }

  // MARK: The long time

  /// Each request has an identifier of its own under the wildcard in Info.plist: iOS stops an app that registers the
  /// same one twice.
  fileprivate func requestLongTime() {
    guard let bundle = Bundle.main.bundleIdentifier else { return }
    let identifier = bundle + ".send." + UUID().uuidString
    let registered = BGTaskScheduler.shared
      .register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
        guard let self, let task = task as? BGContinuedProcessingTask else {
          task.setTaskCompleted(success: false)
          return
        }
        task.expirationHandler = { @Sendable [weak self] in
          Task { @MainActor in self?.longTimeExpired() }
        }
        longTimeStarted(task)
      }
    guard registered else { return }
    let request = BGContinuedProcessingTaskRequest(
      identifier: identifier, title: Self.title, subtitle: latest.status
    )
    do {
      try BGTaskScheduler.shared.submit(request)
      requestedIdentifier = identifier
    } catch {
      // The short time still runs.
    }
  }

  func longTimeStarted(_ task: any LongRunningTask) {
    guard !isOver else {
      task.setTaskCompleted(success: true)
      return
    }
    longTime = task
    task.progress.totalUnitCount = Self.units
    showProgress()
  }

  /// iOS needs the time back, or the user stopped the send in the system's progress view. The two look the same, so in
  /// the background the send stops either way and waits for Retry. With the app in front the send needs no such time.
  func longTimeExpired() {
    guard let longTime else { return }
    self.longTime = nil
    requestedIdentifier = nil
    longTime.setTaskCompleted(success: false)
    if isInBackground {
      expire()
    }
  }

  private func expire() {
    guard !isOver else { return }
    expired()
    end(delivered: false)
  }

  private func showProgress() {
    guard let longTime else { return }
    longTime.progress.completedUnitCount = Int64(min(max(latest.fraction, 0), 1) * Double(Self.units))
    longTime.updateTitle(Self.title, subtitle: latest.status)
  }
}

#if DEBUG && canImport(SwiftTerm)
  import SwiftTerm
  import SwiftUI
  import TamokProtocol
  import UIKit

  final class TerminalTimingInput {
    weak var experiment: TerminalUpdateExperiment?
  }

  extension EnvironmentValues {
    @Entry var terminalTimingInput: TerminalTimingInput?
  }

  struct TerminalExperimentSettings: View {
    @AppStorage(TerminalUpdateExperiment.setting) private var enabled = false
    @AppStorage(TerminalFrameTrace.setting) private var recording = false

    var body: some View {
      Section {
        Toggle("Schedule redraws with UIUpdateLink", isOn: $enabled)
        Toggle("Record terminal frame timings", isOn: $recording)
      } header: {
        Text("Terminal experiment")
      } footer: {
        Text("Leaving the live terminal saves this run’s timing file on this iPhone.")
      }
      .listRowBackground(Palette.card)
    }
  }

  extension TerminalScreenContainer {
    func configureExperiment(enabled: Bool, recording: Bool, visible: Bool, input: TerminalTimingInput?) {
      guard visible, enabled || recording else {
        experiment?.stop()
        experiment = nil
        return
      }
      if experiment == nil {
        experiment = TerminalUpdateExperiment(view: self)
      }
      experiment?.configure(enabled: enabled, recording: recording)
      input?.experiment = experiment
    }
  }

  /// Paces the feed of complete live grids. SwiftTerm still owns preparation and painting.
  final class TerminalUpdateExperiment {
    static let setting = "debugTerminalUpdateLink"
    private weak var view: TerminalScreenContainer?
    private(set) var link: UIUpdateLink?
    private let resources: @MainActor () -> (lowPower: Bool, reduced: Bool)
    private var enabled = false
    private var recording = false
    private var burstUntil: CFTimeInterval = 0
    private(set) var trace: TerminalFrameTrace?
    var pending: ScreenSnapshot?

    init(view: TerminalScreenContainer, resources: @escaping @MainActor () -> (Bool, Bool) = systemResources) {
      self.view = view
      self.resources = resources
    }

    private static func systemResources() -> (Bool, Bool) {
      let reduced: Bool = if #available(iOS 27, *) {
        UIApplication.shared.systemPrefersReducedResourceUsage
      } else {
        false
      }
      return (ProcessInfo.processInfo.isLowPowerModeEnabled, reduced)
    }

    var canSchedule: Bool {
      guard enabled, link != nil else { return false }
      let state = resources()
      return !state.lowPower && !state.reduced
    }

    func configure(enabled: Bool, recording: Bool) {
      self.enabled = enabled
      self.recording = recording
      updateAttachment()
    }

    func updateAttachment() {
      guard let view, view.window != nil else {
        stop()
        return
      }
      if link == nil {
        let link = UIUpdateLink(view: view)
        link.addAction(to: .beforeCADisplayLinkDispatch) { [weak self] _, _ in self?.update() }
        link.addAction(to: .afterUpdateComplete) { [weak self] _, info in
          guard let self, let trace, let view = self.view else { return }
          trace.afterUpdate(
            renders: view.terminal.diagnostics.renders, presentation: info.estimatedPresentationTime,
            linked: canSchedule
          )
        }
        self.link = link
      }
      if recording, trace == nil {
        trace = TerminalFrameTrace(renders: view.terminal.diagnostics.renders)
      } else if !recording {
        finishTrace()
      }
      view.terminal.notifyUpdateChanges = recording
      if !canSchedule {
        idle()
        flush()
      }
      link?.isEnabled = recording || burstUntil > 0
    }

    func schedule(_ snapshot: ScreenSnapshot) {
      pending = snapshot
      wake()
    }

    func keyDispatched(_ key: TerminalKey) {
      if canSchedule {
        wake()
      }
      guard let trace, let view, key == .one || key == .two else { return }
      trace.key(key, currentRow: view.terminal.visibleRowsText(0 ..< 1).first, linked: canSchedule)
    }

    func preparedFirstRow() {
      guard let trace, trace.awaitingEcho, let terminal = view?.terminal else { return }
      trace.prepared(row: terminal.visibleRowsText(0 ..< 1).first, renders: terminal.diagnostics.renders)
    }

    private func wake() {
      guard let link, let screen = view?.window?.windowScene?.screen else { return }
      burstUntil = CACurrentMediaTime() + 0.15
      guard !link.requiresContinuousUpdates else { return }
      let peak = Float(screen.maximumFramesPerSecond)
      link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, peak), maximum: peak, preferred: peak)
      link.wantsLowLatencyEventDispatch = true
      link.wantsImmediatePresentation = true
      link.requiresContinuousUpdates = true
      link.isEnabled = true
    }

    private func update() {
      if !canSchedule || CACurrentMediaTime() >= burstUntil {
        idle()
      }
      flush()
    }

    private func flush() {
      guard let pending else { return }
      self.pending = nil
      view?.apply(pending)
    }

    private func idle() {
      guard let link, link.requiresContinuousUpdates else { return }
      burstUntil = 0
      link.requiresContinuousUpdates = false
      link.wantsLowLatencyEventDispatch = false
      link.wantsImmediatePresentation = false
      link.preferredFrameRateRange = .default
      link.isEnabled = recording
    }

    func stop() {
      idle()
      link?.isEnabled = false
      link = nil
      flush()
      view?.terminal.notifyUpdateChanges = false
      finishTrace()
    }

    private func finishTrace() {
      trace?.save()
      trace = nil
    }
  }
#endif

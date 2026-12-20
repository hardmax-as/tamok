import Darwin
import Foundation
import IOKit.pwr_mgt
import SwiftUI
import TamokProtocol

/// One non-Tamok user process currently holding a macOS display or idle-sleep power assertion.
nonisolated struct ExternalKeepAwakeBlocker: Identifiable, Equatable, Sendable {
  let pid: Int32
  let processName: String
  let assertionType: String

  var id: String {
    "\(pid):\(processName)"
  }

  var assertionDescription: String {
    switch assertionType {
    case "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion":
      "Display sleep prevented"
    default:
      "Idle sleep prevented"
    }
  }
}

/// Lightweight, strictly read-only IOKit inspector for active external Keep Awake assertions (`caffeinate`,
/// Amphetamine, etc.). Uses `IOPMCopyAssertionsByProcess` directly without spawning any subprocesses.
nonisolated enum ExternalKeepAwakeReader {
  static let trackedAssertionTypes: Set<String> = [
    "PreventUserIdleDisplaySleep",
    "PreventUserIdleSystemSleep",
    "NoDisplaySleepAssertion",
    "NoIdleSleepAssertion",
  ]

  static let excludedProcessNames: Set<String> = [
    "tamok-host",
    "tamokworkspace",
    "tamok workspace",
    "powerd",
    "sharingd",
    "addressbooksourcesync",
    "runningboardd",
    "windowserver",
    "coreaudiod",
    "backupd",
    "mds",
    "mds_stores",
    "cloudd",
    "usereventagent",
    "apsd",
    "hidd",
    "bluetoothd",
    "loginwindow",
    "nsurlsessiond",
    "softwareupdated",
    "timemachine",
  ]

  static func readActive() -> [ExternalKeepAwakeBlocker] {
    var rawAssertions: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&rawAssertions) == kIOReturnSuccess,
          let byPID = rawAssertions?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
    else { return [] }
    var converted: [Int32: [[String: Any]]] = [:]
    converted.reserveCapacity(byPID.count)
    for (number, list) in byPID {
      converted[number.int32Value] = list
    }
    return parse(assertionsByPID: converted)
  }

  static func parse(
    assertionsByPID: [Int32: [[String: Any]]],
    ownPID: Int32 = getpid(),
    resolveProcessName: (Int32) -> String? = ExternalKeepAwakeReader.processName(for:)
  ) -> [ExternalKeepAwakeBlocker] {
    var byPID: [Int32: ExternalKeepAwakeBlocker] = [:]
    for (pid, assertions) in assertionsByPID where pid > 0 && pid != ownPID {
      var chosenType: String?
      var fallbackName: String?
      for assertion in assertions {
        guard let type = assertion["AssertType"] as? String, trackedAssertionTypes.contains(type) else {
          continue
        }
        if let level = (assertion["AssertLevel"] as? NSNumber)?.intValue, level == 0 {
          continue
        }
        if fallbackName == nil {
          fallbackName = metadataName(in: assertion)
        }
        if let current = chosenType {
          if isDisplaySleepType(type), !isDisplaySleepType(current) {
            chosenType = type
          }
        } else {
          chosenType = type
        }
      }
      guard let assertionType = chosenType else { continue }
      let rawName = resolveProcessName(pid) ?? fallbackName ?? "PID \(pid)"
      let name = sanitizeProcessName(rawName)
      guard !name.isEmpty, !excludedProcessNames.contains(name.lowercased()) else { continue }
      byPID[pid] = ExternalKeepAwakeBlocker(pid: pid, processName: name, assertionType: assertionType)
    }
    return byPID.values.sorted { lhs, rhs in
      let order = lhs.processName.localizedCaseInsensitiveCompare(rhs.processName)
      return order != .orderedSame ? order == .orderedAscending : lhs.pid < rhs.pid
    }
  }

  static func processName(for pid: Int32) -> String? {
    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    if proc_pidpath(pid, &path, UInt32(path.count)) > 0, let end = path.firstIndex(of: 0),
       let fullPath = String(bytes: path[..<end].map(UInt8.init(bitPattern:)), encoding: .utf8),
       !fullPath.isEmpty
    {
      let base = URL(fileURLWithPath: fullPath).lastPathComponent
      if !base.isEmpty {
        return base
      }
    }
    var short = [CChar](repeating: 0, count: 64)
    if proc_name(pid, &short, UInt32(short.count)) > 0, let end = short.firstIndex(of: 0),
       let name = String(bytes: short[..<end].map(UInt8.init(bitPattern:)), encoding: .utf8),
       !name.isEmpty
    {
      return name
    }
    return nil
  }

  private static func isDisplaySleepType(_ type: String) -> Bool {
    type == "PreventUserIdleDisplaySleep" || type == "NoDisplaySleepAssertion"
  }

  private static func metadataName(in assertion: [String: Any]) -> String? {
    for key in ["Process Name", "AssertName"] {
      if let value = assertion[key] as? String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          return trimmed
        }
      }
    }
    return nil
  }

  private static func sanitizeProcessName(_ raw: String) -> String {
    let filtered = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    return String(String.UnicodeScalarView(filtered))
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .prefix(64)
      .description
  }
}

/// Pure display state for the Keep Awake status bar pill, combining Tamok's own mode and external blockers.
struct KeepAwakePillPresentation: Equatable {
  let mode: KeepAwakeMode
  let externalBlockers: [ExternalKeepAwakeBlocker]

  var isTamokActive: Bool {
    mode != .off
  }

  var hasExternalBlockers: Bool {
    !externalBlockers.isEmpty
  }

  var isActive: Bool {
    isTamokActive || hasExternalBlockers
  }

  var iconName: String {
    isActive ? "cup.and.saucer.fill" : "cup.and.saucer"
  }

  var label: String {
    if isTamokActive {
      return mode.title
    }
    if hasExternalBlockers {
      return "External"
    }
    return mode.title
  }

  var iconColor: Color {
    if isTamokActive {
      return .orange
    }
    if hasExternalBlockers {
      return TabStatusMark.warmAmber
    }
    return .secondary
  }

  var labelColor: Color {
    if isTamokActive {
      return .orange
    }
    if hasExternalBlockers {
      return TabStatusMark.warmAmber
    }
    return .primary
  }

  var pillTint: Color? {
    if isTamokActive {
      return .orange
    }
    if hasExternalBlockers {
      return TabStatusMark.warmAmber
    }
    return nil
  }

  var tooltip: String {
    let externalList = externalBlockers.map { "\($0.processName) (PID \($0.pid))" }.joined(separator: ", ")
    if !isTamokActive, hasExternalBlockers {
      return "External Keep Awake active: \(externalList)"
    }
    if isTamokActive, hasExternalBlockers {
      return "Keep Mac Awake: \(mode.title) · External active: \(externalList)"
    }
    return "Keep Mac Awake: \(mode.title)"
  }

  var accessibilityValue: String {
    if !isTamokActive, hasExternalBlockers {
      let names = externalBlockers.map(\.processName).joined(separator: ", ")
      return "External (\(names))"
    }
    return mode.title
  }
}

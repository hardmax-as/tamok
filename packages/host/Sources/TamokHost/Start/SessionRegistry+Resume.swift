import Foundation
import TamokProtocol

struct ResumeConversation: Hashable, Codable {
  let agent: StartAgent
  let id: String

  init?(agent: StartAgent, id: String?) {
    guard let id else { return nil }
    if agent == .opencode {
      guard OpenCodeRecords.validID(id, prefix: "ses") else { return nil }
      self.agent = agent
      self.id = id
      return
    }
    guard let uuid = UUID(uuidString: id) else { return nil }
    self.agent = agent
    self.id = uuid.uuidString.lowercased()
  }

  static func isValidID(_ raw: String?, for agent: StartAgent) -> Bool {
    guard let raw else { return false }
    if agent == .opencode {
      return OpenCodeRecords.validID(raw, prefix: "ses")
    }
    return UUID(uuidString: raw) != nil
  }

  func matches(_ row: SessionSummary) -> Bool {
    guard row.keeperResume == nil, row.agent == agent.rawValue, let sessionID = row.agentSessionID else { return false }
    if agent == .opencode {
      return sessionID == id
    }
    return UUID(uuidString: sessionID)?.uuidString.lowercased() == id
  }
}

struct ResumeClaim: Codable {
  let id: UUID
  let cancelAfter: Date
}

extension SessionRegistry {
  func checkResumeAvailability(_ conversation: ResumeConversation) throws {
    try loadResumeClaims()
    if let claim = resumeClaims[conversation] {
      var error = WireError(code: .refused, message: "Already resuming this conversation. Check the inbox.")
      if now() >= claim.cancelAfter, !launchingResumes.contains(claim.id) {
        error.resumeClaimToCancel = claim.id
      }
      throw error
    }
    let unidentified = merged.values.contains {
      $0.keeperResume == nil && $0.agent == conversation.agent
        .rawValue && !ResumeConversation.isValidID($0.agentSessionID, for: conversation.agent)
    }
    let identified = Set(inventories.values.flatMap(\.identified))
    let missingSourcesCovered = missingResumeSources.isEmpty || inventories.values
      .contains { $0.complete && $0.scannedSystemProcesses }
    guard missingSourcesCovered, !unidentified, sources.allSatisfy({ inventories[$0.id]?.complete == true }),
          inventories.values.allSatisfy({ $0.unidentified.isSubset(of: identified) })
    else {
      throw WireError(code: .refused, message: "Can't verify running conversations. Try again after the next scan.")
    }
    guard !inventories.values.contains(where: { $0.live.contains(conversation) }),
          !merged.values.contains(where: conversation.matches),
          !discovered.values.contains(where: { $0.contains(where: conversation.matches) })
    else {
      throw WireError(code: .refused, message: "This conversation is already live. Check the inbox.")
    }
  }

  /// Recheck and install atomically, after the asynchronous start preparation.
  func claimResume(_ conversation: ResumeConversation) throws -> UUID {
    try checkResumeAvailability(conversation)
    let claim = ResumeClaim(id: UUID(), cancelAfter: now().addingTimeInterval(30))
    var next = resumeClaims
    next[conversation] = claim
    try saveResumeClaims(next)
    launchingResumes.insert(claim.id)
    return claim.id
  }

  func finishResumeStart(_ conversation: ResumeConversation, claimID: UUID, failed: Bool) throws {
    launchingResumes.remove(claimID)
    if failed, resumeClaims[conversation]?.id == claimID {
      var next = resumeClaims
      next.removeValue(forKey: conversation)
      try saveResumeClaims(next)
    }
  }

  /// The token identifies the attempt the user confirmed. A stale prompt cannot cancel a later launch.
  func cancelResumeClaim(_ id: UUID) throws {
    try loadResumeClaims()
    guard let entry = resumeClaims.first(where: { $0.value.id == id }),
          !launchingResumes.contains(id), now() >= entry.value.cancelAfter
    else {
      throw WireError(code: .stalePrompt, message: "This resume can no longer be cancelled. Check the inbox.")
    }
    var next = resumeClaims
    next.removeValue(forKey: entry.key)
    try saveResumeClaims(next)
  }

  func reconcileResumeClaims() {
    guard (try? loadResumeClaims()) != nil, !resumeClaims.isEmpty else { return }
    var next = resumeClaims
    for scan in inventories.values {
      for key in scan.live {
        next.removeValue(forKey: key)
      }
    }
    for row in merged.values where row.keeperResume == nil {
      if let agent = StartAgent(rawValue: row.agent), let key = ResumeConversation(
        agent: agent,
        id: row.agentSessionID
      ) {
        next.removeValue(forKey: key)
      }
    }
    if next.count != resumeClaims.count {
      // Keep the claim if persistence fails. The next discovery retries.
      try? saveResumeClaims(next)
    }
  }

  private func loadResumeClaims() throws {
    guard !loadedResumeClaims else { return }
    if let resumeClaimFile {
      do {
        let data = try Data(contentsOf: resumeClaimFile)
        resumeClaims = try JSONDecoder().decode([ResumeConversation: ResumeClaim].self, from: data)
      } catch CocoaError.fileReadNoSuchFile {}
    }
    loadedResumeClaims = true
  }

  private func saveResumeClaims(_ next: [ResumeConversation: ResumeClaim]) throws {
    if let resumeClaimFile {
      try SecureFile.write(JSONEncoder().encode(next), to: resumeClaimFile)
    }
    resumeClaims = next
  }
}

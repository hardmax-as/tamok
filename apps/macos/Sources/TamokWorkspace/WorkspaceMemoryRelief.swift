import Darwin

/// Returns unused dirty malloc pages from transient startup allocations back to macOS without retaining any timer.
nonisolated enum WorkspaceMemoryRelief {
  static func reclaimIdlePages() {
    _ = malloc_zone_pressure_relief(nil, 0)
  }
}

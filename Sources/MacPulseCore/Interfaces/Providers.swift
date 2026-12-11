// Protocols for the live system readers. The stores depend only on these, never on
// the concrete `Live…Provider` classes, so tests and SwiftUI previews can inject fakes
// that return fixed numbers. All readers are synchronous and may throw `MetricsError`.

import Foundation

/// Reads whole-system CPU usage. Implementations are stateful (they keep the previous
/// tick counts) and must be safe to call from any thread.
public protocol CPUUsageProviding: Sendable {
    func currentCPUUsage() throws -> CPUUsage
}

/// Reads physical memory usage. Stateless; safe to call from any thread.
public protocol MemoryUsageProviding: Sendable {
    func currentMemoryUsage() throws -> MemoryUsage
}

/// Reads startup-volume capacity. Stateless; safe to call from any thread.
public protocol DiskUsageProviding: Sendable {
    func currentDiskUsage() throws -> DiskUsage
}

/// Produces a complete `SystemSnapshot`. `MetricsStore` depends only on this protocol,
/// so tests can inject a fake provider. The shipping app uses `LiveSystemMetricsProvider`.
public protocol SystemMetricsProviding: Sendable {
    func currentSnapshot() throws -> SystemSnapshot
}

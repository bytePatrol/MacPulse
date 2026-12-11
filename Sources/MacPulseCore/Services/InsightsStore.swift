// InsightsStore: drives the "What's using your Mac" section.
//
// Every `refreshInterval` seconds it:
//   1. reads every process on a background thread (`scan()`),
//   2. keeps the last `cpuAveragingWindow` seconds of those readings (`history`),
//   3. hands the oldest and newest reading to `UsageAnalyzer`, which works out each
//      app's CPU share, groups helper processes into their apps and writes the summary,
//   4. publishes the result as `summary` for the UI.
//
// Only one analysis runs at a time; extra `refresh()` calls join the running one.
// The very first analysis needs two readings to measure CPU, so it takes two scans
// about half a second apart before publishing.

import Foundation
import Observation

/// Publishes the "What's using your Mac" summary. Scans processes off the main actor every
/// `refreshInterval` seconds and averages per-app CPU over the last `cpuAveragingWindow` seconds.
@MainActor
@Observable
public final class InsightsStore {
    // MARK: - Defaults

    nonisolated public static let defaultRefreshInterval: TimeInterval = 2
    nonisolated public static let defaultCPUAveragingWindow: TimeInterval = 10

    // MARK: - Published state (observed by SwiftUI)

    /// Latest summary; nil until the first analysis completes.
    public private(set) var summary: UsageSummary?
    /// Readable message from the last failed scan; cleared on the next success.
    public private(set) var lastError: String?
    /// True between `start()` and `stop()`.
    public private(set) var isRunning = false

    // MARK: - Configuration and dependencies

    /// Seconds between analyses.
    public let refreshInterval: TimeInterval
    /// Per-app CPU is averaged over this many seconds, so short spikes don't jump around.
    public let cpuAveragingWindow: TimeInterval

    /// System-wide totals, used to size the "macOS & background services" remainder row.
    private let metrics: MetricsStore?
    /// Process reader: `LiveProcessListProvider` in the app, a fake in tests and previews.
    private let provider: any ProcessListProviding
    /// Number of CPU cores; a process using one full core on an 8-core Mac is 12.5%.
    private let logicalCPUCount: Int
    /// Installed RAM, used to express each app's memory as a percentage.
    private let physicalMemoryBytes: UInt64
    /// Repeating main-run-loop timer; nil while stopped.
    @ObservationIgnored private var timer: Timer?
    /// The analysis currently running, if any. New refresh requests reuse it.
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    /// Identifies the current analysis so a stale one (cancelled by `stop()`) never publishes.
    @ObservationIgnored private var analysisID: UUID?
    /// Recent scans, oldest first, covering at most `cpuAveragingWindow` seconds.
    @ObservationIgnored private var history: [ProcessListSnapshot] = []

    // MARK: - Lifecycle

    /// - Parameter metrics: source of system-wide CPU/RAM totals for the "macOS & background
    ///   services" remainder; nil omits that group.
    public init(
        metrics: MetricsStore?,
        provider: any ProcessListProviding = LiveProcessListProvider(),
        refreshInterval: TimeInterval = InsightsStore.defaultRefreshInterval,
        cpuAveragingWindow: TimeInterval = InsightsStore.defaultCPUAveragingWindow,
        logicalCPUCount: Int = ProcessInfo.processInfo.activeProcessorCount,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        self.metrics = metrics
        self.provider = provider
        self.logicalCPUCount = logicalCPUCount
        self.physicalMemoryBytes = physicalMemoryBytes
        self.refreshInterval = refreshInterval
        self.cpuAveragingWindow = cpuAveragingWindow
    }

    deinit {
        timer?.invalidate()
        analysisTask?.cancel()
    }

    /// Analyses immediately, then every `refreshInterval` seconds. Idempotent.
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        refresh()
        let timer = Timer(timeInterval: refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Stops periodic analysis. Idempotent.
    public func stop() {
        timer?.invalidate()
        timer = nil
        analysisTask?.cancel()
        analysisTask = nil
        analysisID = nil
        isRunning = false
    }

    // MARK: - Requesting an analysis

    /// Requests one analysis now without blocking (coalesced if one is already running).
    public func refresh() { _ = beginAnalysis() }

    /// Performs one analysis and returns after `summary`/`lastError` are updated.
    public func refreshNow() async { await beginAnalysis().value }

    // MARK: - Analysis

    /// Returns the running analysis, or starts a new one tagged with a fresh `analysisID`.
    private func beginAnalysis() -> Task<Void, Never> {
        if let analysisTask { return analysisTask }
        let id = UUID()
        analysisID = id
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.analyze(id: id)
        }
        analysisTask = task
        return task
    }

    /// One full analysis: scan, trim history, run `UsageAnalyzer`, publish.
    /// Publishes only if `id` is still current, i.e. `stop()` wasn't called meanwhile.
    private func analyze(id: UUID) async {
        defer {
            // A stopped scan may complete after a replacement has started.
            // It must neither publish nor clear the replacement's task handle.
            if analysisID == id {
                analysisTask = nil
                analysisID = nil
            }
        }
        do {
            // Reserve the final 100 ms of the 1.5 s startup budget for grouping
            // and publication after the asynchronous shared-memory warm-up.
            let initialDeadline = DispatchTime.now().uptimeNanoseconds + 1_400_000_000
            // Step 1: take a new reading on top of the recent history.
            var snapshots = history
            snapshots.append(try await scan())
            // First run: there is no earlier reading to measure CPU against, so take a
            // second one shortly after, and give shared-memory measurement a moment to finish.
            if history.isEmpty {
                // The default is 500 ms. Short custom windows still get two
                // readings that fit inside that window instead of fabricated CPU.
                let delay = min(0.5, max(0, cpuAveragingWindow / 2))
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                snapshots.append(try await scan())
                if let live = provider as? LiveProcessListProvider, let newest = snapshots.last {
                    snapshots[snapshots.count - 1] = try await live.initialMemorySnapshot(newest, deadline: initialDeadline)
                }
            }
            try Task.checkCancellation()
            guard analysisID == id, let newest = snapshots.last else { return }
            // Step 2: drop readings older than the averaging window (or from a clock reset).
            let window = max(0, cpuAveragingWindow)
            snapshots.removeAll {
                $0.uptimeNanoseconds > newest.uptimeNanoseconds
                    || Double(newest.uptimeNanoseconds - $0.uptimeNanoseconds) / 1_000_000_000 > window
            }
            // Step 3: per-process CPU between the oldest and newest reading, then group into apps.
            let oldest = snapshots.first ?? newest
            let cpu = UsageAnalyzer.cpuPercentByPID(from: oldest, to: newest, logicalCPUCount: logicalCPUCount)
            let groups = UsageAnalyzer.groupConsumers(processes: newest.processes,
                cpuPercentByPID: cpu, physicalMemoryBytes: physicalMemoryBytes)
            let span = Double(newest.uptimeNanoseconds - oldest.uptimeNanoseconds) / 1_000_000_000
            // Average system CPU over the same window as the per-app figures.
            var system = metrics?.latest
            let samples = metrics?.cpuHistory.filter { $0.timestamp >= oldest.timestamp && $0.timestamp <= newest.timestamp } ?? []
            if !samples.isEmpty {
                system?.cpu.percent = samples.reduce(0) { $0 + $1.value } / Double(samples.count)
            }
            // Step 4: rank, write the headline and insights, and publish.
            summary = UsageAnalyzer.summarize(groups: groups, system: system,
                measuredProcessCount: newest.processes.count,
                unmeasuredProcessCount: newest.unreadableProcessCount,
                cpuAveragedOverSeconds: span, timestamp: newest.timestamp)
            history = snapshots
            lastError = nil
        } catch is CancellationError {
            // stop() cancels publication without turning it into a user error.
        } catch {
            guard !Task.isCancelled, analysisID == id else { return }
            if let error = error as? MetricsError {
                switch error {
                case let .kernelCallFailed(call, code):
                    lastError = "Process analysis unavailable: \(call) failed (code \(code))."
                case let .volumeInfoUnavailable(path):
                    lastError = "Process analysis unavailable for \(path)."
                }
            } else {
                lastError = error.localizedDescription
            }
        }
    }

    // MARK: - Scanning

    /// Reads the process list on a background thread (it takes tens of milliseconds) and
    /// cancels that work if this analysis is cancelled.
    private func scan() async throws -> ProcessListSnapshot {
        let provider = self.provider
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try provider.currentProcessList()
        }
        return try await withTaskCancellationHandler(operation: {
            let snapshot = try await task.value
            try Task.checkCancellation()
            return snapshot
        }, onCancel: { task.cancel() })
    }
}

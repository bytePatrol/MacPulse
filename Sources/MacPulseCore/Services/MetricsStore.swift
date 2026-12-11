// MetricsStore: polls whole-system CPU, memory and disk on a timer and keeps a short
// rolling history for the charts. The dashboard's cards and charts read straight from it.
//
// Lifecycle: create -> `start()` (sample now, then every `refreshInterval`) -> `stop()`.
// Everything runs on the main actor; one sample is cheap (well under a millisecond
// after the first call), so it is taken synchronously.

import Foundation
import Observation

/// The single source of truth the UI observes. Samples the provider every
/// `refreshInterval` seconds and keeps `historyWindow` seconds of CPU/memory history.
@MainActor
@Observable
public final class MetricsStore {
    // MARK: - Defaults

    nonisolated public static let defaultRefreshInterval: TimeInterval = 2
    nonisolated public static let defaultHistoryWindow: TimeInterval = 60

    // MARK: - Published state (observed by SwiftUI)

    /// Most recent successful snapshot, nil until the first one succeeds.
    public private(set) var latest: SystemSnapshot?
    /// CPU % samples, oldest first, covering at most `historyWindow` seconds.
    public private(set) var cpuHistory: [MetricSample] = []
    /// Memory used % samples, oldest first, covering at most `historyWindow` seconds.
    public private(set) var memoryHistory: [MetricSample] = []
    /// Human-readable message from the last failed sample; cleared on the next success.
    public private(set) var lastError: String?
    /// True between `start()` and `stop()`.
    public private(set) var isRunning = false

    // MARK: - Configuration

    /// Seconds between samples.
    public let refreshInterval: TimeInterval
    /// Seconds of history kept for the charts; older samples are dropped.
    public let historyWindow: TimeInterval

    /// Where readings come from: the live kernel reader in the app, a fake in tests.
    private let provider: any SystemMetricsProviding
    /// Repeating main-run-loop timer; nil while stopped.
    @ObservationIgnored private var timer: Timer?

    // MARK: - Lifecycle

    public init(
        provider: any SystemMetricsProviding = LiveSystemMetricsProvider(),
        refreshInterval: TimeInterval = MetricsStore.defaultRefreshInterval,
        historyWindow: TimeInterval = MetricsStore.defaultHistoryWindow
    ) {
        self.provider = provider
        self.refreshInterval = refreshInterval
        self.historyWindow = historyWindow
    }

    deinit {
        timer?.invalidate()
    }

    /// Takes a sample immediately, then every `refreshInterval` seconds. Idempotent.
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        refresh()
        let timer = Timer(timeInterval: refreshInterval, repeats: true) { [weak self] _ in
            // Registered only on the main run loop, including menu/tracking modes.
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Stops periodic sampling. Idempotent.
    public func stop() {
        timer?.invalidate()
        timer = nil
        isRunning = false
    }

    // MARK: - Sampling

    /// Takes one sample now (used by the Refresh button and by the timer).
    public func refresh() {
        do {
            let snapshot = try provider.currentSnapshot()
            latest = snapshot
            cpuHistory.append(MetricSample(timestamp: snapshot.timestamp, value: snapshot.cpu.percent))
            memoryHistory.append(MetricSample(timestamp: snapshot.timestamp, value: snapshot.memory.usedPercent))
            // Trim both histories to the last `historyWindow` seconds.
            let cutoff = snapshot.timestamp.addingTimeInterval(-historyWindow)
            cpuHistory.removeAll { $0.timestamp < cutoff }
            memoryHistory.removeAll { $0.timestamp < cutoff }
            lastError = nil
        } catch let error as MetricsError {
            // Keep the previous values on screen and show a short explanation instead.
            switch error {
            case let .kernelCallFailed(call, code):
                lastError = "System metrics unavailable: \(call) failed (code \(code))."
            case let .volumeInfoUnavailable(path):
                lastError = "Disk capacity unavailable for \(path)."
            }
        } catch {
            lastError = error.localizedDescription
        }
    }
}

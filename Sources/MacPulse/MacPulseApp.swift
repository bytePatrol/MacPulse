// MacPulse: app entry point and window/menu wiring.
//
// ============================================================================
// CODEBASE MAP: start here if you are new to the project
// ============================================================================
//
// The app is three Swift modules (declared in Package.swift). Each one only
// depends on the modules listed above it.
//
// MacPulseCore: no UI. Reads macOS kernel data and turns it into answers.
//   Interfaces/Models.swift                 CPU, memory and disk value types, chart samples, errors
//   Interfaces/ProcessModels.swift          per-process readings and the per-app results
//   Interfaces/Providers.swift              protocols for the live readers (tests swap in fakes)
//   Services/LiveProviders.swift            reads system-wide CPU, memory and disk from macOS
//   Services/LiveProcessListProvider.swift  reads every process: CPU time, memory, path
//   Services/ProcessArguments.swift         finds the script name of node/python/... processes
//   Services/UsageAnalyzer.swift            pure logic: groups processes into apps, writes the summary
//   Services/MetricsStore.swift             polls system metrics every 2 s, keeps 60 s of history
//   Services/InsightsStore.swift            polls processes every 2 s, publishes the summary
//
// MacPulseUI: SwiftUI views. They only read from the two stores above.
//   DashboardView.swift      the whole main window, top to bottom
//   MetricCard.swift         shared card styling plus the CPU, Memory and Disk cards
//   HistoryChartView.swift   the 60-second CPU and memory charts
//   UsageSummaryView.swift   the "What's using your Mac" section: headline and insights
//   ConsumerListView.swift   the Top CPU / Top Memory lists with expandable rows
//   Formatting.swift         number-to-text helpers ("23%", "6.1 GB")
//   AboutView.swift          the About window
//
// MacPulse: this file. Creates the two stores and declares the windows.
//
// Data flow, every 2 seconds:
//   LiveSystemMetricsProvider -> MetricsStore  ----------------------------> cards and charts
//   LiveProcessListProvider   -> InsightsStore -> UsageAnalyzer (pure) ----> "What's using your Mac"
//   (InsightsStore also reads MetricsStore to size the "macOS & background services" row.)
//
// Tests live in Tests/: MacPulseCoreTests feeds fake process lists into the
// analyzer and stores; MacPulseUITests checks formatting and renders the views.
// ============================================================================

import SwiftUI
import MacPulseCore
import MacPulseUI

// MARK: - App

/// Owns the two stores for the app's whole lifetime, starts them when the dashboard
/// appears, and declares the dashboard and About windows.
@main
struct MacPulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: MetricsStore
    @State private var insights: InsightsStore

    init() {
        let store = MetricsStore()
        _store = State(initialValue: store)
        _insights = State(initialValue: InsightsStore(metrics: store))
    }

    var body: some Scene {
        WindowGroup(MacPulseInfo.appName, id: "dashboard") {
            DashboardView(store: store, insights: insights)
                .onAppear {
                    store.start()
                    insights.start()
                }
        }
        .defaultSize(width: 1040, height: 940)
        .commands {
            AboutCommands()
        }

        Window("About \(MacPulseInfo.appName)", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .defaultPosition(.center)
    }
}

// MARK: - App delegate

/// A single-window utility: quit when the dashboard closes instead of sampling in the background.
private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

// MARK: - Menu commands

/// Replaces the default "About MacPulse" menu item so it opens our About window.
private struct AboutCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About \(MacPulseInfo.appName)") {
                openWindow(id: "about")
            }
        }
    }
}

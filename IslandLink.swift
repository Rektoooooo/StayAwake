import AppKit
import Combine

// StayAwake ↔ Clawd Island (a menu-bar "island" for Claude Code), protocol v1. Two apps that
// talk, so the sleep hold never depends on the island staying up.
//
// State: `state.json` in the support folder, rewritten whenever it changes, then the distributed
// notification `cz.sebastiankucera.stayawake.stateChanged` (no payload). Dates are Unix seconds.
//
// Commands: the distributed notification `cz.sebastiankucera.stayawake.command` with `action`
// keepAwake | followClaudeCode | openPanel and a Bool `value`. They take the same paths as the
// panel's switches, so the guards and the auto-mode pause rules apply unchanged. Any local
// process could post one, but it grants nothing new: anything running as you can already run
// the pmset commands the sudoers rule allows.

/// What StayAwake publishes. `holdKind`: work (auto mode, including its grace period), hand,
/// resume (the post-limit wake), none.
struct IslandLinkState: Codable, Equatable {
    var version = 1
    var updatedAt: Date
    var sleepDisabled: Bool
    var holding: Bool
    var holdKind: String
    var followClaudeCode: Bool
    var pausedByHand: Bool
    var workLabel: String?
    var releaseAt: Date?
    var batteryGuard: Bool
    var thermalGuard: Bool
    var usageLimitResetAt: Date?
    var resumeAt: Date?
}

@MainActor
final class IslandLink {
    static let stateChanged = Notification.Name("cz.sebastiankucera.stayawake.stateChanged")
    static let command = Notification.Name("cz.sebastiankucera.stayawake.command")
    static let islandBundleID = "local.clawdisland"

    /// Same override as the claim store, so a test can watch a scratch copy.
    static var stateURL: URL {
        if let override = ProcessInfo.processInfo.environment["STAYAWAKE_SUPPORT_DIR"] {
            return URL(fileURLWithPath: override).appendingPathComponent("state.json")
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("StayAwake/state.json")
    }

    private let power: PowerController
    private var sink: AnyCancellable?
    private var lastPublished: IslandLinkState?
    /// Opens the panel (or Settings while the menu bar icon is hidden); set by the app delegate.
    var onOpenPanel: (() -> Void)?

    init(power: PowerController) { self.power = power }

    func start() {
        // objectWillChange fires before the change lands (and every poll, for lastRefresh), so
        // read on the next turn of the main loop and publish only real changes.
        sink = power.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.publish() } }
        }
        DistributedNotificationCenter.default().addObserver(forName: Self.command, object: nil, queue: .main) { [weak self] note in
            let action = note.userInfo?["action"] as? String
            let value = note.userInfo?["value"] as? Bool
            MainActor.assumeIsolated { self?.handle(action: action, value: value) }
        }
        publish()
    }

    func snapshot(now: Date = Date()) -> IslandLinkState {
        var holdKind = "none"
        var releaseAt: Date?
        if power.sleepDisabled {
            if power.resumeHoldActive {
                holdKind = "resume"
            } else if power.autoMode && power.isWorking && !power.autoSnoozed {
                holdKind = "work"
            } else if power.autoMode, let idle = power.idleSince {
                // Auto mode's grace: the work (or a by-hand hold) ended; sleep is handed back then.
                holdKind = "work"
                releaseAt = idle.addingTimeInterval(PowerController.grace)
            } else {
                holdKind = "hand"
            }
        }
        let batteryTripped = power.batteryGuard && power.onBattery && (power.batteryPercent ?? 100) <= power.batteryThreshold
        let limitReset = power.limitNotice == nil ? nil
            : [power.usage?.fiveHourResetsAt, power.usage?.sevenDayResetsAt].compactMap { $0 }.filter { $0 > now }.min()
        return IslandLinkState(updatedAt: now, sleepDisabled: power.sleepDisabled, holding: power.sleepDisabled, holdKind: holdKind,
                         followClaudeCode: power.autoMode, pausedByHand: power.autoSnoozed,
                         workLabel: power.isWorking ? power.workLabel : nil, releaseAt: releaseAt,
                         batteryGuard: batteryTripped, thermalGuard: power.thermalTripped,
                         usageLimitResetAt: limitReset, resumeAt: power.pendingResume?.fireAt)
    }

    func publish() {
        var state = snapshot()
        var comparable = state
        comparable.updatedAt = .distantPast
        guard comparable != lastPublished else { return }
        lastPublished = comparable
        state.updatedAt = Date()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(state) else { return }
        let url = Self.stateURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        DistributedNotificationCenter.default().postNotificationName(Self.stateChanged, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
    }

    private func handle(action: String?, value: Bool?) {
        switch action {
        case "keepAwake": if let value { power.setSleepDisabled(value) }
        case "followClaudeCode": if let value { power.autoMode = value }
        case "openPanel": onOpenPanel?()
        default: break
        }
    }

    /// Not counting an island that's on its way out: macOS can still list it while it quits.
    static var islandRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: islandBundleID).contains { !$0.isTerminated }
    }
}

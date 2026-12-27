import AppKit
import Observation
import ProfileSupport
import ServiceManagement

/// Tracks process lifetimes separately from focus. A manual launch for editing
/// settings can stay open until a watched app actually runs.
struct ProfileSession {
    private var hasRun: Bool

    init(automatic: Bool) { hasRun = automatic }

    mutating func shouldQuit(rules: LaunchRules, running: Set<String>) -> Bool {
        guard !rules.identifiers.isEmpty else { return false }
        if !rules.identifiers.isDisjoint(with: running) {
            hasRun = true
            return false
        }
        return hasRun
    }
}

@MainActor
@Observable
final class ProfileAutomation {
    static let isAutomaticLaunch = CommandLine.arguments.contains(LaunchRules.launchArgument)
    private let helper = SMAppService.loginItem(identifier: LaunchRules.helperID)
    private var rules = LaunchRules([])
    private var session = ProfileSession(automatic: false)
    @ObservationIgnored private var applications: NSKeyValueObservation?
    @ObservationIgnored private var quitTask: Task<Void, Never>?
    private(set) var warning: String?
    private(set) var needsApproval = false

    func start(_ settings: Settings) {
        configure(settings.launchRules, automatic: Self.isAutomaticLaunch)
    }

    func update(_ settings: Settings) {
        guard rules != settings.launchRules else { return }
        configure(settings.launchRules, automatic: false)
    }

    func stop() {
        quitTask?.cancel()
        applications = nil
    }

    func retry() { configure(rules, automatic: false) }

    func reviewLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    func refreshApproval() {
        if !rules.identifiers.isEmpty && helper.status == .enabled {
            needsApproval = false
            warning = nil
        } else if helper.status == .requiresApproval && !rules.identifiers.isEmpty {
            requestApproval()
        }
    }

    private func requestApproval() {
        needsApproval = true
        warning = "Allow CursorConfine in Login Items & Extensions to watch for app launches."
    }

    private func configure(_ next: LaunchRules, automatic: Bool) {
        stop()
        quitTask = nil
        session = ProfileSession(automatic: automatic)
        rules = next
        needsApproval = false
        warning = nil
        do {
            // Clear stale identifiers before stopping the helper. On normal
            // app quit the helper stays registered to catch the next launch.
            try next.write()
            if next.identifiers.isEmpty {
                if helper.status == .enabled || helper.status == .requiresApproval {
                    try helper.unregister()
                }
                return
            }
            if helper.status == .requiresApproval {
                requestApproval()
            } else if helper.status != .enabled {
                try helper.register()
                if helper.status == .requiresApproval { requestApproval() }
            }
        } catch {
            if helper.status == .requiresApproval && !next.identifiers.isEmpty {
                requestApproval()
            } else {
                warning = "Couldn’t update the background helper. Install CursorConfine in Applications and retry. \(error.localizedDescription)"
            }
        }
        guard !next.identifiers.isEmpty else { return }
        applications = NSWorkspace.shared.observe(\.runningApplications, options: [.initial, .new]) {
            [weak self] _, _ in
            Task { @MainActor in self?.checkRunningApps() }
        }
    }

    private var running: Set<String> {
        Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap(\.bundleIdentifier))
    }

    private func checkRunningApps() {
        guard session.shouldQuit(rules: rules, running: running) else {
            quitTask?.cancel()
            quitTask = nil
            return
        }
        guard quitTask == nil else { return }
        // Allow a short process handoff, then check again before quitting.
        quitTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3)) }
            catch { return }
            guard let self else { return }
            self.quitTask = nil
            let snapshot = self.running
            guard self.session.shouldQuit(rules: self.rules, running: snapshot) else { return }
            NSApp.terminate(nil)
        }
    }
}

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
    @ObservationIgnored private var activation: NSObjectProtocol?
    private(set) var helperRunning = false
    private(set) var clientRunning = false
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
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
    }

    func retry() {
        if helper.status == .enabled && !rules.identifiers.isEmpty && !helperRunning {
            do { try helper.unregister() }
            catch {
                warning = "Couldn’t restart the profile helper. \(error.localizedDescription)"
                return
            }
        }
        configure(rules, automatic: false)
    }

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
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.checkRunningApps() }
        }
        applications = NSWorkspace.shared.observe(\.runningApplications, options: [.initial, .new]) {
            [weak self] _, _ in
            Task { @MainActor in self?.checkRunningApps() }
        }
    }

    private var running: Set<String> {
        LaunchRules.runningIdentifiers()
    }

    private func checkRunningApps() {
        let current = running
        helperRunning = current.contains(LaunchRules.helperID)
        clientRunning = !current.isDisjoint(with: LeagueClient.identifiers)
        let activeRules = rules
        guard session.shouldQuit(rules: activeRules, running: current) else {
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

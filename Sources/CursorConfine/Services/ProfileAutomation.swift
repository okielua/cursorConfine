import AppKit
import Observation
import ProfileSupport
import ServiceManagement

/// The League shortcut can run LeagueClient briefly, then leave only the
/// Riot Play screen. That gap is part of startup, not the end of a session.
struct ProfileSession {
    private enum LeaguePhase { case idle, starting, waiting, connected }
    private var phase: LeaguePhase = .idle
    private var hasRun: Bool
    private var firstAutomaticSnapshot: Bool
    private var firstClientTime: TimeInterval?
    private var sawClientUI = false

    init(automatic: Bool) {
        hasRun = automatic
        firstAutomaticSnapshot = automatic
    }

    var waitingForPlay: Bool { phase == .waiting }
    var exitDelay: Duration { phase == .waiting ? .seconds(10) : .seconds(3) }

    /// RiotClientServices may outlive both windows. Only the interactive
    /// launcher can hold an already-started League session open before Play.
    static func isRiotLauncher(executable: String?, bundle: String?) -> Bool {
        let name = executable?.lowercased()
        if name == "riotclientservices" { return false }
        if name == "riot client" || name == "riotclientux" { return true }
        return name == nil && bundle?.lowercased() == "com.riotgames.riotclientux"
    }

    mutating func shouldQuit(rules: LaunchRules, running: Set<String>,
                             riotOpen: Bool = false,
                             now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard !rules.identifiers.isEmpty else { return false }
        let watchedAppRunning = !rules.identifiers.isDisjoint(with: running)
        defer { firstAutomaticSnapshot = false }

        if rules.identifiers.isSuperset(of: LeagueClient.identifiers) {
            let clientPresent = !running.isDisjoint(with: LeagueClient.identifiers)
            if clientPresent {
                if firstClientTime == nil { firstClientTime = now }
                // Don't treat a fleeting UI process during bootstrap as a lobby.
                if running.contains(LeagueClient.ux) { sawClientUI = true }
                if phase == .waiting {
                    phase = .connected
                } else if phase == .idle {
                    phase = .starting
                }
            } else if phase == .starting {
                // A direct launch can skip Riot entirely. Some installations
                // expose only the client binary, so allow longer in that case.
                let elapsed = now - (firstClientTime ?? now)
                phase = elapsed >= (sawClientUI ? 3 : 10) ? .connected : .waiting
            } else if phase == .idle && firstAutomaticSnapshot && !watchedAppRunning {
                // A short-lived bootstrap process can exit before the main
                // app receives its first NSWorkspace snapshot.
                phase = .waiting
            }
        }

        if watchedAppRunning {
            hasRun = true
            return false
        }
        if waitingForPlay && riotOpen { return false }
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
    private(set) var waitingForPlay = false
    var clientStatus: String {
        if clientRunning { return "Detected" }
        return waitingForPlay ? "Waiting for Play in Riot" : "Waiting for client"
    }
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

    private func readyToQuit() -> Bool {
        let current = LaunchRules.runningIdentifiers()
        helperRunning = current.contains(LaunchRules.helperID)
        clientRunning = !current.isDisjoint(with: LeagueClient.identifiers)
        let activeRules = rules
        let riotOpen = !clientRunning && activeRules.identifiers.isSuperset(of: LeagueClient.identifiers)
            && NSWorkspace.shared.runningApplications.contains { app in
                !app.isTerminated && ProfileSession.isRiotLauncher(
                    executable: app.executableURL?.lastPathComponent, bundle: app.bundleIdentifier)
            }
        let quit = session.shouldQuit(rules: activeRules, running: current, riotOpen: riotOpen)
        waitingForPlay = session.waitingForPlay && riotOpen
        return quit
    }

    private func checkRunningApps() {
        guard readyToQuit() else {
            quitTask?.cancel()
            quitTask = nil
            return
        }
        guard quitTask == nil else { return }
        let delay = session.exitDelay
        quitTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.quitTask = nil
            guard self.readyToQuit() else { return }
            NSApp.terminate(nil)
        }
    }
}

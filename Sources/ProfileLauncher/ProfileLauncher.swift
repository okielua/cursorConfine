import AppKit
import ProfileSupport

/// An opt-in login item. Does not install event taps or inspect windows.
@main
@MainActor
final class ProfileLauncher: NSObject, NSApplicationDelegate {
    private var observation: NSKeyValueObservation?
    private var activation: NSObjectProtocol?
    private var previous: Set<String> = []
    private var starting = false

    static func main() {
        let app = NSApplication.shared
        let delegate = ProfileLauncher()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Some apps publish their bundle ID after joining runningApplications.
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.checkApplications() }
        }
        observation = NSWorkspace.shared.observe(\.runningApplications, options: [.initial, .new]) {
            [weak self] _, _ in
            Task { @MainActor in self?.checkApplications() }
        }
    }

    private func checkApplications() {
        let workspace = NSWorkspace.shared
        let current = LaunchRules.runningIdentifiers()
        let old = previous
        previous = current
        guard !starting, !current.contains(LaunchRules.mainID), !current.isSubset(of: old),
              LaunchRules.read().shouldLaunch(previous: old, current: current) else { return }

        // Resolve only the app enclosing this login item, even if an old
        // copy with the same bundle identifier exists in Downloads.
        var parent = Bundle.main.bundleURL
        for _ in 0..<4 { parent.deleteLastPathComponent() }
        guard Bundle(url: parent)?.bundleIdentifier == LaunchRules.mainID else { return }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        config.arguments = [LaunchRules.launchArgument]
        starting = true
        workspace.openApplication(at: parent, configuration: config) { [weak self] _, error in
            if let error { NSLog("CursorConfine launch failed: %@", error.localizedDescription) }
            Task { @MainActor in self?.starting = false }
        }
    }
}

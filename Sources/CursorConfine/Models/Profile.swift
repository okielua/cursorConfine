import Foundation

/// A per-app rule that automatically applies a confinement when that app becomes frontmost.
struct Profile: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: UUID
    var name: String
    var bundleIdentifier: String
    var appName: String
    var mode: ConfinementMode
    /// For .window mode: required substring of window title (e.g. "League of Legends (TM) Client").
    /// Empty = any window of the app.
    var windowTitleHint: String
    /// For .rectangle mode.
    var rectangle: SavedRect?
    /// Whether this rule auto-engages on app focus.
    var autoActivate: Bool
    /// Absent on upgrades. Only explicit opt-in enables the login helper.
    var startAndQuitWithApp: Bool?
    /// Existing opted-in League profiles follow the lobby on upgrade.
    var followLeagueClient: Bool?

    var isLeagueGame: Bool { bundleIdentifier == WindowSelection.leagueGameBundleIdentifier }
    var followsLobby: Bool { isLeagueGame && followLeagueClient != false }
    var startupLabel: String {
        if followsLobby { return "League client" }
        return isLeagueGame ? "League match" : name
    }
    /// Whether overlay/border should apply for this profile.
    var enableOverlay: Bool

    init(id: UUID = UUID(),
         name: String,
         bundleIdentifier: String,
         appName: String,
         mode: ConfinementMode = .focusedWindow,
         windowTitleHint: String = "",
         rectangle: SavedRect? = nil,
         autoActivate: Bool = true,
         enableOverlay: Bool = false) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.mode = mode
        self.windowTitleHint = windowTitleHint
        self.rectangle = rectangle
        self.autoActivate = autoActivate
        self.enableOverlay = enableOverlay
    }

    /// A League game profile must never turn into a global active-window lock.
    /// The app picker defaults new profiles to Active Window, so treat that mode
    /// as the specific game window for this bundle as well.
    var usesLeagueGameWindow: Bool {
        bundleIdentifier == WindowSelection.leagueGameBundleIdentifier &&
            (mode == .window || mode == .focusedWindow)
    }

    /// Resolve within a single focus snapshot. Never turn a missing window
    /// into a global Active Window target, even during launch or teardown.
    func focusedWindow(bundle: String?, pid: pid_t?, front: WindowInfo?,
                       windows: @autoclosure () -> [WindowInfo]) -> WindowInfo? {
        guard autoActivate, !bundleIdentifier.isEmpty, bundle == bundleIdentifier,
              let pid else { return nil }

        func belongsToApp(_ w: WindowInfo) -> Bool {
            w.isOnScreen && w.pid == pid && w.bundleIdentifier == bundleIdentifier
        }

        if usesLeagueGameWindow {
            // GameClient can put an overlay above the game on an in-game click.
            // Keep the game bounds, but never accept the lobby or a previous PID.
            let hint = mode == .window ? windowTitleHint : ""
            return windows().first { belongsToApp($0) && (hint.isEmpty || $0.title.contains(hint)) }
        }

        guard let front, belongsToApp(front) else { return nil }
        if mode == .window && !windowTitleHint.isEmpty && !front.title.contains(windowTitleHint) {
            return nil
        }
        return front
    }
}

/// Ignore stale focus notifications between the switch shortcut and activation.
/// A nil bundle during the handoff does not mean the switch is complete.
struct ProfileSwitch {
    private(set) var source: String?

    mutating func begin(from bundle: String?) { source = bundle }

    mutating func observeFocus(_ bundle: String?) {
        if let bundle, bundle != source { reset() }
    }

    mutating func reset() { source = nil }
}

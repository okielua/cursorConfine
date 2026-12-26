import Foundation

/// A per-app rule that automatically applies a confinement when that app becomes frontmost.
struct Profile: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: UUID
    var name: String
    var bundleIdentifier: String
    var appName: String
    var mode: ConfinementMode
    /// For .window mode: substring of window title to prefer (e.g. "League of Legends (TM) Client").
    /// Empty = any window of the app.
    var windowTitleHint: String
    /// For .rectangle mode.
    var rectangle: SavedRect?
    /// Whether this rule auto-engages on app focus.
    var autoActivate: Bool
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

    func toTarget(matching windows: [WindowInfo]) -> ConfinementTarget {
        switch usesLeagueGameWindow ? ConfinementMode.window : mode {
        case .window:
            // pick the best matching window of this app
            let candidates = windows.filter { $0.bundleIdentifier == bundleIdentifier }
            let picked: WindowInfo? = {
                if !windowTitleHint.isEmpty {
                    return candidates.first(where: { $0.title.contains(windowTitleHint) }) ?? candidates.first
                }
                return candidates.first
            }()
            if let picked {
                return ConfinementTarget(mode: .window, windowSelection: WindowSelection(from: picked))
            }
            // A League game can be frontmost before its match window is
            // enumerated. Wait for that window instead of arming a global
            // active-window target that would follow Chrome after Alt-Tab.
            if bundleIdentifier == WindowSelection.leagueGameBundleIdentifier {
                let selection = WindowSelection(bundleIdentifier: bundleIdentifier,
                                                appName: appName,
                                                windowTitle: windowTitleHint)
                return ConfinementTarget(mode: .window, windowSelection: selection)
            }
            return ConfinementTarget(mode: .focusedWindow)
        case .focusedWindow:
            return ConfinementTarget(mode: .focusedWindow)
        case .rectangle:
            return ConfinementTarget(mode: .rectangle, rectangle: rectangle)
        case .display:
            return ConfinementTarget(mode: .focusedWindow)
        }
    }
}

 
/// Runtime ownership of the automatically applied League window profile.
/// This is intentionally not persisted with the user's manual target.
struct LeagueProfileScope {
    enum Phase: Equatable {
        case inactive, ready, switchingAway, away
    }

    private(set) var phase: Phase = .inactive

    var isActive: Bool { phase != .inactive }
    var isSwitchSuspended: Bool { phase == .switchingAway || phase == .away }

    mutating func activate() {
        if phase == .inactive { phase = .ready }
    }

    mutating func reset() { phase = .inactive }

    mutating func observeFocus(_ bundleID: String?) {
        guard let bundleID else { return }
        let gameFocused = bundleID == WindowSelection.leagueGameBundleIdentifier
        if phase == .switchingAway && !gameFocused {
            phase = .away
        } else if phase == .away && gameFocused {
            phase = .ready
        }
    }

    mutating func beginIntentionalSwitch(frontmostBundleID: String?) {
        guard phase == .ready else { return }
        phase = frontmostBundleID != nil &&
            frontmostBundleID != WindowSelection.leagueGameBundleIdentifier ? .away : .switchingAway
    }

    mutating func recoverCancelledSwitch(frontmostBundleID: String?) {
        if phase == .switchingAway &&
            frontmostBundleID == WindowSelection.leagueGameBundleIdentifier {
            phase = .ready
        }
    }

    func accepts(_ target: ConfinementTarget) -> Bool {
        target.mode == .window &&
            target.windowSelection?.bundleIdentifier == WindowSelection.leagueGameBundleIdentifier
    }

    func canClamp(target: ConfinementTarget, frontmostBundleID: String?) -> Bool {
        phase == .ready && accepts(target) &&
            frontmostBundleID == WindowSelection.leagueGameBundleIdentifier
    }
}

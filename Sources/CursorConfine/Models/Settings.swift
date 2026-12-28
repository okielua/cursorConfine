import Foundation
import SwiftUI
import ProfileSupport

enum IconLocation: String, Codable, CaseIterable, Sendable {
    case menuBar = "Menu bar only"
    case dock = "Dock only"
    case both = "Both"

    var showsMenuBar: Bool { self != .dock }
    var showsDock: Bool { self != .menuBar }
}

/// Codable RGBA color so we can persist user color choices without depending on NSColor archiving.
struct ColorRGBA: Codable, Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    static let defaultBorder = ColorRGBA(red: 0.35, green: 0.78, blue: 1.0, alpha: 0.9)
}

/// The entire persisted user settings document.
struct Settings: Codable, Equatable, Sendable {
    var toggleHotkey: Hotkey
    var pickWindowHotkey: Hotkey
    var panicHotkey: Hotkey

    var holdToReleaseModifier: ModifierKey

    /// Only manual targets are saved here. Older builds didn't store a mode preference.
    var lastTarget: ConfinementTarget
    var profilesMode: Bool?

    var homeMode: HomeMode {
        get {
            let enabled = profilesMode ?? profiles.contains { $0.autoActivate && !$0.bundleIdentifier.isEmpty }
            return enabled ? .profiles : .manual(lastTarget.mode)
        }
        set {
            profilesMode = newValue == .profiles
            if case .manual(let mode) = newValue { lastTarget.mode = mode }
        }
    }

    /// Pixel inset on each edge; positive shrinks the allowed cursor area.
    var edgeInset: Double

    var dimOverlayEnabled: Bool
    var dimOverlayOpacity: Double

    var borderOverlayEnabled: Bool
    var borderColor: ColorRGBA
    var borderWidth: Double

    var soundOnLock: Bool
    var soundOnUnlock: Bool
    var notifyOnLock: Bool
    var notifyOnUnlock: Bool

    var iconLocation: IconLocation?
    var effectiveLocation: IconLocation { iconLocation ?? .menuBar }

    var startupProfiles: [Profile] {
        guard homeMode == .profiles else { return [] }
        return profiles.filter {
            $0.autoActivate && $0.startAndQuitWithApp == true && !$0.bundleIdentifier.isEmpty
        }
    }

    var launchRules: LaunchRules {
        var targets = Set<String>()
        for profile in startupProfiles {
            if profile.followsLobby {
                targets.formUnion(LeagueClient.identifiers)
            } else {
                targets.insert(profile.bundleIdentifier)
            }
        }
        return LaunchRules(targets)
    }

    var startAtLogin: Bool
    var autoStartConfinementOnLaunch: Bool
    var pauseWhenScreenSaverActive: Bool

    var profiles: [Profile]
    var hasCompletedOnboarding: Bool

    static let defaults = Settings(
        toggleHotkey: .defaultToggle,
        pickWindowHotkey: .defaultPickWindow,
        panicHotkey: .defaultPanic,
        holdToReleaseModifier: .command,
        lastTarget: .none,
        profilesMode: false,
        edgeInset: 0,
        dimOverlayEnabled: false,
        dimOverlayOpacity: 0.55,
        borderOverlayEnabled: false,
        borderColor: .defaultBorder,
        borderWidth: 2,
        soundOnLock: false,
        soundOnUnlock: false,
        notifyOnLock: false,
        notifyOnUnlock: false,
        startAtLogin: false,
        autoStartConfinementOnLaunch: false,
        pauseWhenScreenSaverActive: true,
        profiles: [],
        hasCompletedOnboarding: false
    )
}

import XCTest
import CoreGraphics
@testable import CursorConfine

final class ProfileTests: XCTestCase {

    private func makeWindow(bundle: String, app: String, title: String, id: CGWindowID = 1) -> WindowInfo {
        WindowInfo(
            id: id, appName: app, title: title,
            bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
            pid: 100, bundleIdentifier: bundle, layer: 0, isOnScreen: true
        )
    }

    private let gameID = WindowSelection.leagueGameBundleIdentifier
    private let title = "League of Legends (TM) Client"
    private let browserID = "com.google.Chrome"

    private var league: Profile {
        Profile(name: "League", bundleIdentifier: gameID, appName: "League of Legends",
                mode: .window, windowTitleHint: "League of Legends (TM)")
    }

    func testGameSwitchAwayReturnAndMatchEnd() {
        let game = makeWindow(bundle: gameID, app: "League", title: title, id: 8)
        let browser = makeWindow(bundle: browserID, app: "Chrome", title: "Tab", id: 9)
        let lobby = makeWindow(bundle: "com.riotgames.LeagueofLegends.LeagueClientUx",
                               app: "League", title: title, id: 10)
        let next = makeWindow(bundle: gameID, app: "League", title: title, id: 11)
        func target(_ front: WindowInfo?, _ windows: [WindowInfo]) -> CGWindowID? {
            league.focusedWindow(bundle: front?.bundleIdentifier, pid: front?.pid,
                                 front: front, windows: windows)?.id
        }

        XCTAssertNil(target(game, []))
        XCTAssertEqual(target(game, [game, browser]), game.id)
        XCTAssertNil(target(nil, [game]))
        XCTAssertNil(target(browser, [browser, game]))
        XCTAssertEqual(target(game, [game, browser]), game.id)
        XCTAssertNil(target(lobby, [game, lobby]))
        XCTAssertNil(target(game, [lobby]))
        XCTAssertEqual(target(next, [lobby, next]), next.id)
    }

    func testLeagueIgnoresOverlayButRequiresGameTitleAndCurrentProcess() {
        let game = makeWindow(bundle: gameID, app: "League", title: title, id: 1)
        let overlay = makeWindow(bundle: gameID, app: "League", title: "Overlay", id: 2)
        XCTAssertEqual(league.focusedWindow(bundle: gameID, pid: game.pid, front: overlay,
                                             windows: [overlay, game]), game)
        XCTAssertNil(league.focusedWindow(bundle: gameID, pid: game.pid, front: overlay,
                                           windows: [overlay]))
        XCTAssertNil(league.focusedWindow(bundle: gameID, pid: 999, front: nil, windows: [game]))
        let hidden = WindowInfo(id: 3, appName: "League", title: title, bounds: game.bounds,
                                pid: game.pid, bundleIdentifier: gameID, layer: 0, isOnScreen: false)
        XCTAssertNil(league.focusedWindow(bundle: gameID, pid: game.pid, front: nil, windows: [hidden]))
    }

    func testSpecificWindowWithAndWithoutHint() {
        let window = makeWindow(bundle: browserID, app: "Chrome", title: "Tab")
        var profile = Profile(name: "Browser", bundleIdentifier: browserID, appName: "Chrome", mode: .window)
        XCTAssertEqual(profile.focusedWindow(bundle: browserID, pid: 100, front: window, windows: []), window)
        profile.windowTitleHint = "Different"
        XCTAssertNil(profile.focusedWindow(bundle: browserID, pid: 100, front: window, windows: []))
        XCTAssertNil(profile.focusedWindow(bundle: browserID, pid: 100, front: nil, windows: []))
    }

    func testNoProfileModeCanAttachToAnotherAppOrDisabledRule() {
        let game = makeWindow(bundle: gameID, app: "League", title: title)
        let browser = makeWindow(bundle: browserID, app: "Chrome", title: "Tab")
        for mode in ConfinementMode.allCases {
            var profile = league
            profile.mode = mode
            XCTAssertNil(profile.focusedWindow(bundle: browserID, pid: 100, front: browser, windows: [game]))
            XCTAssertNil(profile.focusedWindow(bundle: gameID, pid: 100, front: browser, windows: [browser]))
            profile.autoActivate = false
            XCTAssertNil(profile.focusedWindow(bundle: gameID, pid: 100, front: game, windows: [game]))
        }
    }

    func testLeagueConfinementSurvivesWindowFocusChangesButReleasesForOtherApps() {
        let gameID = WindowSelection.leagueGameBundleIdentifier
        let game = makeWindow(bundle: gameID, app: "League of Legends",
                              title: "League of Legends (TM) Client", id: 7)
        let selection = WindowSelection(from: game)

        XCTAssertTrue(selection.isFocused(target: game, frontmostBundleID: gameID,
                                          frontmostPID: game.pid, frontmostWindowID: 8))
        XCTAssertTrue(selection.isFocused(target: game, frontmostBundleID: gameID,
                                          frontmostPID: game.pid, frontmostWindowID: nil))
        XCTAssertFalse(selection.isFocused(target: game, frontmostBundleID: "com.google.Chrome",
                                           frontmostPID: 456, frontmostWindowID: 8))
        XCTAssertFalse(selection.isFocused(target: game,
                                           frontmostBundleID: "com.riotgames.LeagueofLegends.LeagueClientUx",
                                           frontmostPID: 123, frontmostWindowID: 9))
        XCTAssertFalse(selection.isFocused(target: game, frontmostBundleID: nil,
                                           frontmostPID: nil, frontmostWindowID: nil))
        let lobby = makeWindow(bundle: "com.riotgames.LeagueofLegends.LeagueClientUx",
                               app: "League of Legends", title: "Lobby", id: 9)
        XCTAssertFalse(selection.isFocused(target: lobby, frontmostBundleID: gameID,
                                           frontmostPID: game.pid, frontmostWindowID: 9))
    }

    func testOtherAppsKeepExactWindowFocusGate() {
        let appID = "com.example.editor"
        let window = makeWindow(bundle: appID, app: "Editor", title: "Document", id: 10)
        let selection = WindowSelection(from: window)
        XCTAssertTrue(selection.isFocused(target: window, frontmostBundleID: appID,
                                          frontmostPID: window.pid, frontmostWindowID: 10))
        XCTAssertFalse(selection.isFocused(target: window, frontmostBundleID: appID,
                                           frontmostPID: window.pid, frontmostWindowID: 11))
        XCTAssertFalse(selection.isFocused(target: window, frontmostBundleID: "com.example.other",
                                           frontmostPID: 456, frontmostWindowID: 10))
    }

    func testActiveWindowProfileRequiresMatchingWindowOwner() {
        let profile = Profile(name: "Browser", bundleIdentifier: browserID, appName: "Chrome")
        let browser = makeWindow(bundle: browserID, app: "Chrome", title: "Tab")
        let game = makeWindow(bundle: gameID, app: "League", title: title)
        XCTAssertEqual(profile.focusedWindow(bundle: browserID, pid: 100, front: browser, windows: []), browser)
        XCTAssertNil(profile.focusedWindow(bundle: browserID, pid: 100, front: game, windows: []))
        XCTAssertNil(profile.focusedWindow(bundle: browserID, pid: 999, front: browser, windows: []))
    }

    func testSwitchSuspendsThroughTransientAndStaleFocus() {
        var pending = ProfileSwitch()
        pending.begin(from: gameID)
        pending.observeFocus(nil)
        pending.observeFocus(gameID)
        XCTAssertEqual(pending.source, gameID)
        pending.observeFocus(browserID)
        XCTAssertNil(pending.source)
        pending.observeFocus(gameID)
        XCTAssertNil(pending.source)
    }

    func testCancelledSwitch() {
        var pending = ProfileSwitch()
        pending.begin(from: gameID)
        pending.observeFocus(gameID)
        XCTAssertEqual(pending.source, gameID)
        pending.reset()
        XCTAssertNil(pending.source)
    }

    func testProfileModePreservesManualTargetAcrossRelaunch() throws {
        var settings = Settings.defaults
        settings.profiles = [league]
        let manual = ConfinementTarget(mode: .focusedWindow, rectangle: SavedRect(x: 0, y: 0, width: 800, height: 600))
        settings.lastTarget = manual
        settings.homeMode = .profiles
        let saved = try JSONEncoder().encode(settings)
        var restored = try JSONDecoder().decode(Settings.self, from: saved)
        XCTAssertEqual(restored.homeMode, .profiles)
        XCTAssertEqual(restored.lastTarget, manual)
        restored.homeMode = .manual(.focusedWindow)
        XCTAssertEqual(restored.homeMode, .manual(.focusedWindow))
        XCTAssertEqual(restored.lastTarget, manual)
        XCTAssertEqual(HomeMode.choices.count, ConfinementMode.allCases.count + 1)
    }

    func testLegacySettingsWithEnabledProfilesMigrateWithoutOverridingExplicitManualChoice() throws {
        var settings = Settings.defaults
        settings.profilesMode = nil
        settings.profiles = [league]
        let data = try JSONEncoder().encode(settings)
        var restored = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(restored.homeMode, .profiles)
        restored.profiles[0].autoActivate = false
        XCTAssertEqual(restored.homeMode, .manual(.focusedWindow))
        restored.homeMode = .manual(.window)
        restored.profiles[0].autoActivate = true
        XCTAssertEqual(restored.homeMode, .manual(.window))
    }
}

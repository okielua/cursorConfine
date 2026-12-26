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

    func testProfileMatchesPreferredWindowTitle() {
        let p = Profile(name: "LoL", bundleIdentifier: "com.riotgames.LeagueOfLegends",
                        appName: "League of Legends",
                        mode: .window, windowTitleHint: "League of Legends (TM) Client")
        let windows = [
            makeWindow(bundle: "com.riotgames.LeagueOfLegends", app: "League of Legends", title: "Game Patcher", id: 1),
            makeWindow(bundle: "com.riotgames.LeagueOfLegends", app: "League of Legends", title: "League of Legends (TM) Client", id: 2),
        ]
        let target = p.toTarget(matching: windows)
        XCTAssertEqual(target.mode, .window)
        XCTAssertEqual(target.windowSelection?.windowTitle, "League of Legends (TM) Client")
    }

    func testProfileFallsBackToAnyAppWindow() {
        let p = Profile(name: "LoL", bundleIdentifier: "com.riotgames.LeagueOfLegends",
                        appName: "League of Legends",
                        mode: .window, windowTitleHint: "")
        let windows = [
            makeWindow(bundle: "com.riotgames.LeagueOfLegends", app: "League of Legends", title: "Anything", id: 7)
        ]
        let target = p.toTarget(matching: windows)
        XCTAssertEqual(target.mode, .window)
        XCTAssertEqual(target.windowSelection?.windowTitle, "Anything")
    }

    func testProfileWithNoCandidateFallsBackToFocusedWindow() {
        let p = Profile(name: "Empty", bundleIdentifier: "com.nope", appName: "Nope",
                        mode: .window)
        let target = p.toTarget(matching: [])
        XCTAssertEqual(target.mode, .focusedWindow)
    }

    func testLeagueWaitsForItsOwnGameWindowInsteadOfFollowingOtherApps() {
        let gameID = WindowSelection.leagueGameBundleIdentifier
        let p = Profile(name: "League", bundleIdentifier: gameID,
                        appName: "League of Legends", mode: .window)
        let lobby = makeWindow(bundle: "com.riotgames.LeagueofLegends.LeagueClientUx",
                               app: "League of Legends", title: "League of Legends")
        let target = p.toTarget(matching: [lobby])
        XCTAssertEqual(target.mode, .window)
        XCTAssertEqual(target.windowSelection?.bundleIdentifier, gameID)
        XCTAssertEqual(target.windowSelection?.matchScore(against: lobby), 0)

        let game = makeWindow(bundle: gameID, app: "League of Legends",
                              title: "League of Legends (TM) Client", id: 8)
        XCTAssertTrue((target.windowSelection?.matchScore(against: game) ?? 0) > 0)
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

    func testLeagueActiveWindowProfileNeverBecomesGlobal() {
        let gameID = WindowSelection.leagueGameBundleIdentifier
        let p = Profile(name: "League", bundleIdentifier: gameID,
                        appName: "League of Legends", mode: .focusedWindow)
        let chrome = makeWindow(bundle: "com.google.Chrome", app: "Chrome", title: "Tab")
        let target = p.toTarget(matching: [chrome])
        XCTAssertEqual(target.mode, .window)
        XCTAssertEqual(target.windowSelection?.bundleIdentifier, gameID)
        XCTAssertEqual(target.windowSelection?.matchScore(against: chrome), 0)
    }

    func testLeagueScopeCannotClampUnrelatedWindowEvenIfGlobalModeIsArmed() {
        let gameID = WindowSelection.leagueGameBundleIdentifier
        let p = Profile(name: "League", bundleIdentifier: gameID,
                        appName: "League of Legends", mode: .window)
        let target = p.toTarget(matching: [])
        var scope = LeagueProfileScope()
        scope.activate()
        XCTAssertTrue(scope.canClamp(target: target, frontmostBundleID: gameID))
        XCTAssertFalse(scope.canClamp(target: .none, frontmostBundleID: gameID))
        XCTAssertFalse(scope.canClamp(target: .none, frontmostBundleID: "com.google.Chrome"))
        XCTAssertFalse(scope.canClamp(target: target, frontmostBundleID: "com.google.Chrome"))
        XCTAssertFalse(scope.canClamp(target: target, frontmostBundleID: nil))
    }

    func testLeagueScopeStaysReleasedDuringAltTabAndResumesOnlyOnReturn() {
        let gameID = WindowSelection.leagueGameBundleIdentifier
        let target = Profile(name: "League", bundleIdentifier: gameID,
                             appName: "League of Legends", mode: .window).toTarget(matching: [])
        var scope = LeagueProfileScope()
        scope.activate()
        scope.beginIntentionalSwitch(frontmostBundleID: gameID)
        scope.observeFocus(gameID)
        scope.activate()
        XCTAssertTrue(scope.isSwitchSuspended)
        XCTAssertFalse(scope.canClamp(target: target, frontmostBundleID: gameID))
        scope.observeFocus("com.google.Chrome")
        XCTAssertTrue(scope.isSwitchSuspended)
        XCTAssertFalse(scope.canClamp(target: target, frontmostBundleID: "com.google.Chrome"))
        scope.observeFocus(gameID)
        XCTAssertFalse(scope.isSwitchSuspended)
        XCTAssertTrue(scope.canClamp(target: target, frontmostBundleID: gameID))
        scope.reset()
        XCTAssertFalse(scope.isActive)
    }

    func testCancelledLeagueSwitchCanResumeGameButNotChrome() {
        let gameID = WindowSelection.leagueGameBundleIdentifier
        var scope = LeagueProfileScope()
        scope.activate()
        scope.beginIntentionalSwitch(frontmostBundleID: gameID)
        scope.recoverCancelledSwitch(frontmostBundleID: "com.google.Chrome")
        XCTAssertTrue(scope.isSwitchSuspended)
        scope.recoverCancelledSwitch(frontmostBundleID: gameID)
        XCTAssertFalse(scope.isSwitchSuspended)
    }

    func testRectangleProfileCarriesRectangle() {
        let saved = SavedRect(x: 10, y: 20, width: 800, height: 600)
        let p = Profile(name: "Rect", bundleIdentifier: "com.x", appName: "X",
                        mode: .rectangle, rectangle: saved)
        let target = p.toTarget(matching: [])
        XCTAssertEqual(target.mode, .rectangle)
        XCTAssertEqual(target.rectangle, saved)
    }
}

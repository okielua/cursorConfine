import XCTest
import ProfileSupport
@testable import CursorConfine

final class AutomationTests: XCTestCase {
    private let game = WindowSelection.leagueGameBundleIdentifier
    private let other = "com.example.other"

    func testUpgradesDefaultToMenuBarWithoutEnablingBackgroundWork() throws {
        var old = Settings.defaults
        old.profiles = [Profile(name: "League", bundleIdentifier: game, appName: "League")]
        old.homeMode = .profiles
        let data = try JSONEncoder().encode(old)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains("iconLocation"))
        XCTAssertFalse(json.contains("startAndQuitWithApp"))
        let settings = try JSONDecoder().decode(Settings.self, from: data)
        XCTAssertEqual(settings.effectiveLocation, .menuBar)
        XCTAssertEqual(settings.profiles.first?.bundleIdentifier, game)
        XCTAssertTrue(settings.launchRules.identifiers.isEmpty)
    }

    func testLocationsAlwaysHaveAnEntryPointAndPersist() throws {
        for location in IconLocation.allCases {
            var settings = Settings.defaults
            settings.iconLocation = location
            let data = try JSONEncoder().encode(settings)
            let restored = try JSONDecoder().decode(Settings.self, from: data)
            XCTAssertEqual(restored.effectiveLocation, location)
            XCTAssertEqual(location.showsMenuBar, location == .menuBar || location == .both)
            XCTAssertEqual(location.showsDock, location == .dock || location == .both)
        }
    }

    func testOnlyEnabledOptedInProfilesInProfilesModeAreWatched() throws {
        var s = Settings.defaults
        s.profiles = [Profile(name: "Game", bundleIdentifier: game, appName: "Game"),
                      Profile(name: "Other", bundleIdentifier: other, appName: "Other")]
        s.profiles[0].startAndQuitWithApp = true
        XCTAssertTrue(s.launchRules.identifiers.isEmpty)
        s.homeMode = .profiles
        s = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(s.launchRules.identifiers, [game])
        s.profiles[0].autoActivate = false
        XCTAssertTrue(s.launchRules.identifiers.isEmpty)
        s.profiles.removeAll()
        XCTAssertTrue(s.launchRules.identifiers.isEmpty)
    }

    func testHelperNeverLaunchesItselfOrDuplicatesMainApp() {
        let rules = LaunchRules([game, "", LaunchRules.mainID, LaunchRules.helperID])
        XCTAssertEqual(rules.identifiers, [game])
        XCTAssertFalse(rules.shouldLaunch(previous: [], current: [other]))
        XCTAssertTrue(rules.shouldLaunch(previous: [other], current: [game, other]))
        XCTAssertFalse(rules.shouldLaunch(previous: [], current: [game, LaunchRules.mainID]))
        XCTAssertFalse(rules.shouldLaunch(previous: [game, LaunchRules.mainID], current: [game]))
        XCTAssertFalse(rules.shouldLaunch(previous: [game], current: [game, other]))
        XCTAssertTrue(rules.shouldLaunch(previous: [], current: [game]))
    }

    func testLaunchAndQuitTrackLifetimeNotFrontmostApp() {
        let rules = LaunchRules([game, other])
        var session = ProfileSession(automatic: false)
        XCTAssertFalse(session.shouldQuit(rules: rules, running: ["com.apple.finder"]))
        XCTAssertFalse(session.shouldQuit(rules: rules, running: [game]))
        XCTAssertFalse(session.shouldQuit(rules: rules, running: [game, "com.google.Chrome"]))
        XCTAssertFalse(session.shouldQuit(rules: rules, running: [game, other]))
        XCTAssertFalse(session.shouldQuit(rules: rules, running: [other]))
        XCTAssertTrue(session.shouldQuit(rules: rules, running: ["com.apple.finder"]))
        XCTAssertFalse(session.shouldQuit(rules: rules, running: [game]))
        XCTAssertFalse(session.shouldQuit(rules: LaunchRules([]), running: []))
    }

    func testGameCanQuitBeforeAutomaticStartupCompletes() {
        var session = ProfileSession(automatic: true)
        XCTAssertTrue(session.shouldQuit(rules: LaunchRules([game]), running: []))
    }
}

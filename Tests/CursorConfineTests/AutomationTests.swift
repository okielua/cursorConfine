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
        XCTAssertEqual(s.launchRules.identifiers, LeagueClient.identifiers)
        XCTAssertEqual(s.profiles[0].bundleIdentifier, game)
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

    private var clientSettings: Settings {
        var settings = Settings.defaults
        settings.homeMode = .profiles
        var profile = Profile(name: "League", bundleIdentifier: game, appName: "League", mode: .window)
        profile.startAndQuitWithApp = true
        settings.profiles = [profile]
        return settings
    }

    func testLeagueClientStartsAndStopsWithoutDependingOnGameWindow() {
        let rules = clientSettings.launchRules
        let client = LeagueClient.client
        let ux = LeagueClient.ux
        let riot = "com.riotgames.RiotClientServices"
        XCTAssertTrue(rules.shouldLaunch(previous: [riot], current: [riot, client]))
        XCTAssertTrue(rules.shouldLaunch(previous: [], current: [ux]))
        XCTAssertFalse(rules.shouldLaunch(previous: [], current: [riot]))
        XCTAssertFalse(rules.shouldLaunch(previous: [], current: [game]))
        XCTAssertFalse(rules.shouldLaunch(previous: [client], current: [client, ux, game]))
        var session = ProfileSession(automatic: true)
        XCTAssertFalse(session.shouldQuit(rules: rules, running: [client, ux]))
        XCTAssertFalse(session.shouldQuit(rules: rules, running: [client, game]))
        XCTAssertFalse(session.shouldQuit(rules: rules, running: [client]))
        XCTAssertFalse(session.shouldQuit(rules: rules, running: [ux]))
        XCTAssertTrue(session.shouldQuit(rules: rules, running: [riot, game]))
        XCTAssertTrue(session.shouldQuit(rules: rules, running: [riot]))
    }

    func testClientCannotAcquireConfinementThroughStartupAliases() {
        let profile = clientSettings.profiles[0]
        for id in LeagueClient.identifiers {
            let client = WindowInfo(id: 7, appName: "League", title: "League of Legends (TM) Client",
                                    bounds: CGRect(x: 0, y: 0, width: 800, height: 600), pid: 123,
                                    bundleIdentifier: id, layer: 0, isOnScreen: true)
            XCTAssertNil(profile.focusedWindow(bundle: id, pid: client.pid, front: client, windows: [client]))
        }
    }

    func testClientIdentificationExcludesGenericRiotAndRendererHelpers() {
        XCTAssertTrue(LeagueClient.matches(bundle: LeagueClient.client.lowercased(), executable: nil))
        XCTAssertTrue(LeagueClient.matches(bundle: LeagueClient.ux, executable: nil))
        XCTAssertTrue(LeagueClient.matches(bundle: nil, executable: "LeagueClientUx"))
        XCTAssertTrue(LeagueClient.matches(bundle: "com.riotgames.LeagueofLegends", executable: "LeagueClient"))
        XCTAssertFalse(LeagueClient.matches(bundle: game, executable: "LeagueofLegends"))
        XCTAssertFalse(LeagueClient.matches(bundle: "com.riotgames.RiotClient", executable: "RiotClientServices"))
        XCTAssertFalse(LeagueClient.matches(bundle: LeagueClient.ux + ".Helper", executable: "LeagueClientUx Helper"))
        XCTAssertFalse(LeagueClient.matches(bundle: other, executable: "LeagueClient"))
    }

    func testOptingBackIntoMatchOnlySurvivesRelaunch() throws {
        var s = clientSettings
        s.profiles[0].followLeagueClient = false
        let restored = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(restored.launchRules.identifiers, [game])
        XCTAssertFalse(restored.launchRules.shouldLaunch(previous: [], current: [LeagueClient.client]))
        XCTAssertTrue(restored.launchRules.shouldLaunch(previous: [], current: [game]))
    }

    func testOtherAppsKeepTheirOwnIndependentRules() {
        var s = clientSettings
        var second = Profile(name: "Other", bundleIdentifier: other, appName: "Other")
        second.startAndQuitWithApp = true
        s.profiles.append(second)
        let rules = s.launchRules
        var session = ProfileSession(automatic: true)
        XCTAssertFalse(session.shouldQuit(rules: rules, running: [other]))
        XCTAssertTrue(session.shouldQuit(rules: rules, running: [game]))
        XCTAssertTrue(rules.shouldLaunch(previous: [LeagueClient.client], current: [LeagueClient.client, other]))
    }
}

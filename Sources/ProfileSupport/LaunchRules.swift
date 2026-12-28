import Foundation

/// Shared with the login item. Only app identifiers cross this boundary.
public struct LaunchRules: Codable, Equatable, Sendable {
    public static let mainID = "com.cursorconfine.app"
    public static let helperID = mainID + ".ProfileLauncher"
    public static let launchArgument = "--profile-launch"
    public let identifiers: Set<String>

    public init(_ identifiers: Set<String>) {
        self.identifiers = identifiers.subtracting(["", Self.mainID, Self.helperID])
    }

    private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "CursorConfine/LaunchRules.json")
    }

    public func write() throws {
        let path = Self.file
        if identifiers.isEmpty {
            if FileManager.default.fileExists(atPath: path.path) {
                try FileManager.default.removeItem(at: path)
            }
            return
        }
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: path, options: .atomic)
    }

    public static func read() -> Self {
        guard let data = try? Data(contentsOf: file),
              let rules = try? JSONDecoder().decode(Self.self, from: data) else { return Self([]) }
        return Self(rules.identifiers)
    }

    /// Only react to a new watched app. Quitting CursorConfine manually must
    /// not instantly reopen it while the game is still running.
    public func shouldLaunch(previous: Set<String>, current: Set<String>) -> Bool {
        guard !current.contains(Self.mainID) else { return false }
        var started = current.subtracting(previous)
        // The client can recreate its UI after a match. If its other process
        // stayed alive, respect a manual Quit for the rest of that session.
        if identifiers.isSuperset(of: LeagueClient.identifiers),
           !previous.isDisjoint(with: LeagueClient.identifiers) {
            started.subtract(LeagueClient.identifiers)
        }
        return !identifiers.isDisjoint(with: started)
    }
}

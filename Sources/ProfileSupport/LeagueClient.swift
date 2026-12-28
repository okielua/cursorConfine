import AppKit

/// Used only for process lifetime. Never feed these aliases to window selection.
public enum LeagueClient {
    public static let client = "com.riotgames.LeagueofLegends.LeagueClient"
    public static let ux = "com.riotgames.LeagueofLegends.LeagueClientUx"
    public static let identifiers: Set<String> = [client, ux]

    public static func matches(bundle: String?, executable: String?) -> Bool {
        let id = bundle?.lowercased()
        if id == client.lowercased() || id == ux.lowercased() { return true }
        // Some installations expose the outer League bundle or omit the ID
        // during startup. Exclude RiotClientServices, renderers and GameClient.
        guard id == nil || id == "" || id?.hasPrefix("com.riotgames.") == true else { return false }
        switch executable?.lowercased() {
        case "leagueclient", "leagueclientux": return true
        default: return false
        }
    }
}

public extension LaunchRules {
    /// Both processes use the same snapshot. Preserve actual bundle IDs for
    /// unrelated user profiles, and add an alias for the League lobby only.
    @MainActor
    static func runningIdentifiers() -> Set<String> {
        var ids = Set<String>()
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            let bundle = app.bundleIdentifier
            if let bundle { ids.insert(bundle) }
            let executable = app.executableURL?.lastPathComponent
            if LeagueClient.matches(bundle: bundle, executable: executable) {
                ids.insert(LeagueClient.client)
                if executable?.lowercased() == "leagueclientux" || bundle?.lowercased() == LeagueClient.ux.lowercased() {
                    ids.insert(LeagueClient.ux)
                }
            }
        }
        return ids
    }
}

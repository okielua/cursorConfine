import SwiftUI

struct GeneralView: View {
    @Environment(AppState.self) private var appState
    @State private var launchAtLoginError: String?

    var body: some View {
        @Bindable var settings = appState.settingsStore

        Form {
            Section("Show CursorConfine in") {
                Picker("Icon location", selection: Binding(
                    get: { appState.iconLocation },
                    set: { appState.iconLocation = $0 }
                )) {
                    ForEach(IconLocation.allCases, id: \.self) { location in
                        Text(location.rawValue).tag(location)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                if appState.iconLocation == .menuBar {
                    Text("Use the menu bar icon to reopen settings. CursorConfine stays out of the Dock and Command-Tab.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            Section("Startup") {
                Toggle("Launch CursorConfine at login", isOn: Binding(
                    get: { settings.settings.startAtLogin },
                    set: { enabled in
                        do {
                            try appState.launchAtLogin.setEnabled(enabled)
                            settings.settings.startAtLogin = enabled
                            launchAtLoginError = nil
                        } catch {
                            launchAtLoginError = error.localizedDescription
                        }
                    }
                ))
                if let err = launchAtLoginError {
                    Text(err).foregroundStyle(.red).font(.caption)
                }
                Toggle("Automatically arm manual modes on launch",
                       isOn: $settings.settings.autoStartConfinementOnLaunch)
                let names = settings.settings.startupProfiles.map(\.startupLabel)
                if names.isEmpty {
                    Text("To run only with a game, enable “Start and quit with this app” in its profile.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    LabeledContent("Start and quit with", value: names.joined(separator: ", "))
                    LabeledContent("Profile helper") {
                        if appState.automation.helperRunning {
                            Label("Running", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if appState.automation.warning == nil {
                            HStack {
                                Text("Not running").foregroundStyle(.orange)
                                Button("Restart helper") { appState.automation.retry() }
                            }
                        } else {
                            Text("Not running")
                        }
                    }
                    if settings.settings.startupProfiles.contains(where: { $0.followsLobby }) {
                        LabeledContent("League client", value: appState.automation.clientRunning ? "Detected" : "Waiting for client")
                    }
                    Text("Leave Launch at login off to run CursorConfine only with these apps. The profile helper starts at login separately.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let warning = appState.automation.warning {
                    AutomationWarning(message: warning)
                }
            }

            Section("System events") {
                Toggle("Pause confinement when screen locks or screen saver runs",
                       isOn: $settings.settings.pauseWhenScreenSaverActive)
            }
        }
        .formStyle(.grouped)
    }
}

struct AutomationWarning: View {
    @Environment(AppState.self) private var appState
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            if appState.automation.needsApproval {
                Button("Open Login Items…") { appState.automation.reviewLoginItems() }
            } else {
                Button("Retry") { appState.automation.retry() }
            }
        }
    }
}

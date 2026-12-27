import SwiftUI

/// The dropdown content shown when the user clicks the menu-bar icon.
struct MenuBarContent: View {

    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let status = appState.engagementStatus

        Text(status)
            .font(.system(.body, weight: .semibold))

        Divider()

        Button(appState.toggleTitle) {
            appState.toggleArmed()
        }
        .keyboardShortcut(.defaultAction)

        Button("Panic release") {
            appState.panicRelease()
        }

        Divider()

        Menu("Mode") {
            ForEach(HomeMode.choices, id: \.self) { mode in
                Button {
                    appState.homeMode = mode
                } label: {
                    Label(mode.displayName, systemImage: mode.symbolName)
                }
                .disabled(appState.homeMode == mode)
            }
        }

        Button("Pick window…") {
            appState.openWindowPicker()
        }

        Button("Draw region…") {
            NotificationCenter.default.post(name: .cursorConfineStartRegionPicker, object: nil)
        }

        Divider()

        if appState.profileStore.profiles.isEmpty {
            Text("No profiles")
                .foregroundStyle(.secondary)
        } else {
            Menu("Enabled profiles") {
                ForEach(appState.profileStore.profiles) { profile in
                    Toggle(profile.name, isOn: Binding(
                        get: { profile.autoActivate },
                        set: { enabled in
                            var updated = profile
                            updated.autoActivate = enabled
                            appState.profileStore.update(updated)
                        }
                    ))
                }
            }
        }

        Divider()

        Button("Open CursorConfine…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }

        Button("Quit CursorConfine") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

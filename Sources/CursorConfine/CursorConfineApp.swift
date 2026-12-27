import SwiftUI
import AppKit

@main
struct CursorConfineApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let state = delegate.appState
        let action = openWindow
        let _ = delegate.showMainWindow = {
            NSApp.activate(ignoringOtherApps: true)
            action(id: "main")
        }

        MenuBarExtra(isInserted: Binding(
            get: { state.iconLocation.showsMenuBar },
            set: { inserted in
                // Dragging the status item away must leave a Dock entry.
                if !inserted { state.iconLocation = .dock }
            }
        )) {
            MenuBarContent().environment(state)
        } label: {
            MenuBarLabel(appState: state)
        }
        .menuBarExtraStyle(.menu)

        Window("CursorConfine", id: "main") {
            MainWindowView()
                .environment(state)
                .frame(minWidth: 720, minHeight: 520)
        }
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(ProfileAutomation.isAutomaticLaunch ? .suppressed : .presented)
        .restorationBehavior(.disabled)
    }
}

/// The menu-bar icon: reflects engine state (locked / standby / off / panic).
struct MenuBarLabel: View {
    let appState: AppState

    var body: some View {
        Image(systemName: symbolName)
            .accessibilityLabel(label)
    }

    private var symbolName: String {
        if !appState.engine.isTapInstalled { return "exclamationmark.triangle.fill" }
        if appState.isPanicReleased        { return "exclamationmark.lock" }
        if appState.engine.isConfining     { return "lock.fill" }
        if appState.isArmed                { return "lock.open" }
        return "lock.slash"
    }

    private var label: String {
        if !appState.engine.isTapInstalled { return "CursorConfine: Accessibility not granted" }
        if appState.isPanicReleased        { return "CursorConfine: panic-released" }
        if appState.engine.isConfining     { return "CursorConfine: locked" }
        if appState.isArmed                { return "CursorConfine: armed (standby)" }
        return "CursorConfine: off"
    }
}

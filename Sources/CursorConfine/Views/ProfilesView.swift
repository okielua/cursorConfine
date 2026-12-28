import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ProfilesView: View {

    @Environment(AppState.self) private var appState
    @State private var selectedID: UUID?

    var body: some View {
        let profiles = appState.profileStore.profiles
        let selected = profiles.first(where: { $0.id == selectedID })

        VStack(alignment: .leading, spacing: 10) {
            if appState.homeMode != .profiles {
                HStack {
                    Text("Select Profiles on Home to use these rules.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Use profiles") { appState.homeMode = .profiles }
                }
            }

            GeometryReader { area in
                if area.size.width >= 610 {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            profileList(profiles)
                            actions
                        }
                        .frame(width: min(265, area.size.width * 0.33))
                        Divider()
                        detail(selected)
                    }
                } else {
                    VStack(spacing: 0) {
                        if !profiles.isEmpty {
                            Picker("Profile", selection: $selectedID) {
                                ForEach(profiles) { profile in
                                    Text(profile.name).lineLimit(1).tag(Optional(profile.id))
                                }
                            }
                            .padding(.horizontal, 8)
                        }
                        actions
                        Divider()
                        detail(selected)
                    }
                }
            }
        }
        .onChange(of: profiles.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selectedID }) { selectedID = ids.first }
        }
    }

    private func profileList(_ profiles: [Profile]) -> some View {
        List(selection: $selectedID) {
            ForEach(profiles) { p in
                HStack {
                    Image(systemName: p.mode.symbolName).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.name).lineLimit(1)
                        Text(p.bundleIdentifier)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 2)
                    if p.autoActivate {
                        Image(systemName: "bolt.fill").foregroundStyle(.yellow)
                    }
                }
                .help(p.bundleIdentifier)
                .tag(p.id)
            }
        }
        .listStyle(.inset)
    }

    private var actions: some View {
        HStack {
            Button(action: addProfile) { Image(systemName: "plus") }
                .help("Add profile")
            Button(action: removeSelected) { Image(systemName: "minus") }
                .help("Remove profile")
                .disabled(selectedID == nil)
            Spacer()
            Button("Pick app…", action: pickApp)
        }
        .buttonStyle(.borderless)
        .padding(8)
        .background(.bar)
    }

    @ViewBuilder
    private func detail(_ selected: Profile?) -> some View {
        if let selected {
            ProfileDetailView(profile: Binding(
                get: { appState.profileStore.profiles.first { $0.id == selected.id } ?? selected },
                set: { appState.profileStore.update($0) }
            ))
            .id(selected.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "Choose a profile",
                systemImage: "person.crop.rectangle.stack",
                description: Text("Select a profile or use Pick app… to add one.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func addProfile() {
        let p = Profile(name: "New profile", bundleIdentifier: "", appName: "Unknown")
        appState.profileStore.add(p)
        selectedID = p.id
    }

    private func removeSelected() {
        if let id = selectedID {
            appState.profileStore.remove(id: id)
            selectedID = nil
        }
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Pick an .app to create a profile for"
        if panel.runModal() == .OK, let url = panel.url {
            let bundle = Bundle(url: url)
            let bid = bundle?.bundleIdentifier ?? ""
            let name = (bundle?.infoDictionary?["CFBundleName"] as? String) ??
                       url.deletingPathExtension().lastPathComponent
            let p = Profile(name: name, bundleIdentifier: bid, appName: name, mode: .focusedWindow)
            appState.profileStore.add(p)
            selectedID = p.id
        }
    }
}

struct ProfileDetailView: View {

    @Environment(AppState.self) private var appState
    @Binding var profile: Profile

    var body: some View {
        Form {
            Section("Identity") {
                TextField("Name", text: $profile.name)
                TextField("App name", text: $profile.appName)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Bundle identifier")
                    TextField("Bundle identifier", text: $profile.bundleIdentifier)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .help(profile.bundleIdentifier)
                }
            }
            Section("Behavior") {
                Picker("Mode", selection: $profile.mode) {
                    ForEach(ConfinementMode.allCases) { mode in
                        Label(mode.displayName, systemImage: mode.symbolName).tag(mode)
                    }
                }
                if profile.mode == .window {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Window title contains")
                        TextField("Window title", text: $profile.windowTitleHint, prompt: Text("Any window"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                }
                Toggle("Auto-activate on focus", isOn: $profile.autoActivate)
                Toggle("Enable overlay for this profile", isOn: $profile.enableOverlay)
            }

            Section {
                Toggle("Start and quit with this app", isOn: Binding(
                    get: { profile.startAndQuitWithApp == true },
                    set: { profile.startAndQuitWithApp = $0 }
                ))
                .disabled(profile.startAndQuitWithApp != true &&
                          (!profile.autoActivate || profile.bundleIdentifier.isEmpty || appState.homeMode != .profiles))
                if profile.isLeagueGame && profile.startAndQuitWithApp == true {
                    Picker("Start and quit with", selection: Binding(
                        get: { profile.followsLobby },
                        set: { profile.followLeagueClient = $0 }
                    )) {
                        Text("League client").tag(true)
                        Text("Match only").tag(false)
                    }
                    .pickerStyle(.menu)
                }
                if let warning = appState.automation.warning {
                    AutomationWarning(message: warning)
                }
            } header: {
                Text("CursorConfine")
            } footer: {
                if appState.homeMode != .profiles || !profile.autoActivate || profile.bundleIdentifier.isEmpty {
                    Text("Choose Profiles on Home, enter the app identifier and enable Auto-activate on focus.")
                } else if profile.followsLobby && profile.startAndQuitWithApp == true {
                    Text("CursorConfine stays open while you press Play in Riot and quits when you exit the League client. The cursor only locks in a focused match.")
                } else {
                    Text("A background helper opens CursorConfine silently. CursorConfine quits three seconds after the last watched app closes. Switching apps only releases the cursor.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

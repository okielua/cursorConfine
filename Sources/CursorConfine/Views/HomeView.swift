import SwiftUI

struct HomeView: View {

    @Environment(AppState.self) private var appState

    let openProfiles: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            statusHeader

            if !appState.engine.isTapInstalled {
                accessibilityWarningBanner
            }

            GroupBox("Confinement mode") {
                modeSelector
                    .padding(.vertical, 6)
            }

            GroupBox(appState.homeMode == .profiles ? "Automatic profiles" : "Target") {
                Group {
                    if appState.homeMode == .profiles {
                        profileSummary
                    } else {
                        targetEditor
                    }
                }
                .padding(.vertical, 6)
            }

            GroupBox("Edge inset") {
                edgeInset
                    .padding(.vertical, 6)
            }

            Spacer()
        }
    }

    private var statusHeader: some View {
        HStack(alignment: .center, spacing: 16) {
            ZStack {
                Circle()
                    .fill(appState.engine.isConfining ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.18))
                    .frame(width: 72, height: 72)
                Image(systemName: appState.engine.isConfining ? "lock.fill" : (appState.isArmed ? "lock.open" : "lock.slash"))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                    .foregroundStyle(appState.engine.isConfining ? Color.accentColor : Color.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(appState.engagementStatus)
                    .font(.title3.weight(.semibold))
                Text(appState.homeMode == .profiles
                     ? "The cursor is free outside matching apps."
                     : appState.currentTarget.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(spacing: 8) {
                Button(appState.toggleTitle) {
                    appState.toggleArmed()
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(appState.isArmed ? .red : .accentColor)
                .keyboardShortcut(.defaultAction)

                Button("Panic release") {
                    appState.panicRelease()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(.bottom, 4)
    }

    private var modeSelector: some View {
        ViewThatFits(in: .horizontal) {
            modePicker.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
            modePicker.pickerStyle(.menu)
        }
    }

    private var modePicker: some View {
        Picker("Mode", selection: Binding(
            get: { appState.homeMode },
            set: { appState.homeMode = $0 }
        )) {
            ForEach(HomeMode.choices, id: \.self) { mode in
                Text(mode.displayName).tag(mode)
            }
        }
        .labelsHidden()
    }

    private var profileSummary: some View {
        let enabled = appState.profileStore.profiles.filter { $0.autoActivate && !$0.bundleIdentifier.isEmpty }
        return HStack {
            Image(systemName: "bolt.fill").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(enabled.isEmpty ? "No enabled profiles" : enabled.map(\.name).joined(separator: ", "))
                    .font(.headline)
                    .lineLimit(2)
                Text("Switch away or close the game to release the cursor. Return to lock it again.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Manage profiles…", action: openProfiles)
        }
    }

    private var accessibilityWarningBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Cursor clamping is OFF — Accessibility not granted to this build.")
                    .font(.headline)
                Text("The border + status above is a UI preview only. Without an installed event tap the cursor can leave the rect at any time. Grant Accessibility to CursorConfine; the engine starts within ~1 second of the toggle going on, no relaunch needed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Open Privacy & Security") {
                        appState.permissions.openAccessibilityPane()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Prompt me") {
                        appState.permissions.promptForAccessibility()
                    }
                    Button("Re-check now") {
                        appState.permissions.refresh()
                    }
                }
            }
            Spacer()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.orange.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.orange.opacity(0.4), lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private var targetEditor: some View {
        switch appState.currentTarget.mode {
        case .window:
            HStack {
                if let sel = appState.currentTarget.windowSelection {
                    VStack(alignment: .leading) {
                        Text(sel.appName).font(.headline)
                        Text(sel.windowTitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    Text("No window chosen").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Pick window…") {
                    appState.openWindowPicker()
                }
                .buttonStyle(.borderedProminent)
            }
        case .focusedWindow:
            HStack {
                Image(systemName: "rectangle.on.rectangle")
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading) {
                    Text("Follow active window").font(.headline)
                    Text("CursorConfine will lock the cursor to whichever window currently has focus.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        case .rectangle:
            HStack {
                if let rect = appState.currentTarget.rectangle {
                    VStack(alignment: .leading) {
                        Text("Custom region").font(.headline)
                        Text("\(Int(rect.width))×\(Int(rect.height)) at (\(Int(rect.x)), \(Int(rect.y)))")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } else {
                    Text("No region drawn yet").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Draw region…") {
                    NotificationCenter.default.post(name: .cursorConfineStartRegionPicker, object: nil)
                }
                .buttonStyle(.borderedProminent)
            }
        case .display:
            displayPicker
        }
    }

    private var displayPicker: some View {
        let displays = appState.displayService.enumerate()
        return Picker("Display", selection: Binding<String>(
            get: { appState.currentTarget.displayUUID ?? "" },
            set: { uuid in
                var t = appState.currentTarget
                t.displayUUID = uuid.isEmpty ? nil : uuid
                appState.currentTarget = t
            }
        )) {
            Text("None").tag("")
            ForEach(displays) { display in
                Text("\(display.name) (\(Int(display.boundsCG.width))×\(Int(display.boundsCG.height)))")
                    .tag(display.uuid)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
    }

    @ViewBuilder
    private var edgeInset: some View {
        @Bindable var settings = appState.settingsStore
        HStack {
            Text("Inset")
            Slider(value: Binding(
                get: { settings.settings.edgeInset },
                set: {
                    settings.settings.edgeInset = $0
                    appState.recomputeEngagement(reason: "inset")
                }
            ), in: 0...50, step: 1)
            Text("\(Int(settings.settings.edgeInset)) pt")
                .frame(width: 60, alignment: .trailing)
                .monospacedDigit()
        }
    }
}

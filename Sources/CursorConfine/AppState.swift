import Foundation
import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Observation

/// Top-level coordinator wired up to every service. Owns lifecycle and
/// translates UI intent + system events into engine actions.
@MainActor
@Observable
final class AppState {

    // MARK: - Services

    let settingsStore: SettingsStore
    let permissions: PermissionsService
    let windowService: WindowService
    let displayService: DisplayService
    let thumbnailService: WindowThumbnailService
    let focusMonitor: FocusMonitor
    let hotkeyManager: HotkeyManager
    let profileStore: ProfileStore
    let engine: ConfinementEngine
    let launchAtLogin: LaunchAtLoginService
    let automation = ProfileAutomation()

    var iconLocation: IconLocation {
        get { settingsStore.settings.effectiveLocation }
        set {
            guard newValue != iconLocation else { return }
            let wasActive = NSApp.isActive
            guard NSApp.setActivationPolicy(newValue.showsDock ? .regular : .accessory) else { return }
            settingsStore.settings.iconLocation = newValue
            if wasActive { NSApp.activate(ignoringOtherApps: true) }
        }
    }
    let soundNotification: SoundNotificationService
    let screenSaverMonitor: ScreenSaverMonitor
    let appIconAppearance: AppIconAppearance

    // MARK: - Observable state

    /// User has either explicitly armed confinement (via hotkey / menu / button)
    /// or a profile/auto-start armed it. While armed, the engine engages whenever
    /// focus + target conditions are satisfied.
    private(set) var isArmed: Bool = false

    /// True when a panic-release is in effect; overrides isArmed until cleared.
    private(set) var isPanicReleased: Bool = false

    var homeMode: HomeMode {
        get { settingsStore.settings.homeMode }
        set {
            guard newValue != homeMode else { return }
            let changesStrategy = homeMode == .profiles || newValue == .profiles
            settingsStore.settings.homeMode = newValue
            if changesStrategy { modeChanged() }
            else { recomputeEngagement(reason: "manual mode changed") }
        }
    }

    /// Picking a window or region is an explicit manual action. Automatic
    /// profiles never write to this property.
    var currentTarget: ConfinementTarget {
        get { settingsStore.settings.lastTarget }
        set {
            let leavingProfiles = homeMode == .profiles
            settingsStore.settings.profilesMode = false
            settingsStore.settings.lastTarget = newValue
            if leavingProfiles { modeChanged() }
            else { recomputeEngagement(reason: "target changed") }
        }
    }

    private func modeChanged() {
        updateAutomation()
        cancelProfileSwitch()
        clickShieldSuspendedUntilTargetFocus = false
        // Never carry an automatic lock into a global manual mode.
        isArmed = homeMode == .profiles && !isPanicReleased
        recomputeEngagement(reason: "mode changed")
    }

    private func updateAutomation() {
        settingsStore.saveNow()
        automation.update(settingsStore.settings)
    }

    var toggleTitle: String {
        if homeMode == .profiles { return isArmed ? "Pause profiles" : "Resume profiles" }
        return isArmed ? "Release cursor" : "Lock cursor"
    }

    /// Last resolved windowID for the .window mode target (for stable tracking).
    private(set) var trackedWindowID: CGWindowID?

    /// Last resolved windowID for .focusedWindow mode.
    private(set) var focusedTrackedWindowID: CGWindowID?

    /// Bound observable for visual overlays shown only while actively locked.
    private(set) var overlayRect: CGRect?

    /// Manual windows may keep a shield through incidental focus loss.
    /// Profiles always drop it together with the clamp on a mismatch.
    private(set) var clickShieldRect: CGRect?

    private var clickShieldSuspendedUntilTargetFocus = false
    private var profileSwitch = ProfileSwitch()
    private var switchRecoveryTask: Task<Void, Never>?

    /// Bound to the UI to show why we're not engaging right now.
    private(set) var engagementStatus: String = "Idle"

    // MARK: - Init

    init() {
        let settings = SettingsStore()
        let perms = PermissionsService()
        let windows = WindowService()
        let displays = DisplayService()
        let thumbs = WindowThumbnailService()
        let focus = FocusMonitor(windowService: windows)
        let hk = HotkeyManager()
        let profiles = ProfileStore(settingsStore: settings)
        let engine = ConfinementEngine()
        let lal = LaunchAtLoginService()
        let sound = SoundNotificationService()
        let screensaver = ScreenSaverMonitor()
        let appIcon = AppIconAppearance()

        self.settingsStore = settings
        self.permissions = perms
        self.windowService = windows
        self.displayService = displays
        self.thumbnailService = thumbs
        self.focusMonitor = focus
        self.hotkeyManager = hk
        self.profileStore = profiles
        self.engine = engine
        self.launchAtLogin = lal
        self.soundNotification = sound
        self.screenSaverMonitor = screensaver
        self.appIconAppearance = appIcon
    }

    // MARK: - Bootstrap

    func bootstrap() {
        Log.engine.info("CursorConfine 1.0.5")
        automation.start(settingsStore.settings)
        appIconAppearance.start()

        permissions.startMonitoring()
        permissions.refresh()
        // When the user grants Accessibility after launch (typical first-run
        // flow, or after an ad-hoc-signed rebuild that broke the existing
        // TCC trust), retry tap installation immediately. Without this the
        // app would silently stay in "no clamp" mode until the user quit
        // and relaunched.
        permissions.onAccessibilityGranted = { [weak self] in
            guard let self else { return }
            Log.engine.info("Accessibility granted — retrying event-tap install")
            let installed = self.engine.installTap()
            Log.engine.info("Event tap install retry: \(installed ? "success" : "failed", privacy: .public)")
            self.recomputeEngagement(reason: "accessibility granted")
        }
        permissions.onScreenRecordingGranted = { [weak self] in
            // Bust the thumbnail cache so the picker re-renders with real images.
            self?.thumbnailService.clearCache()
            self?.recomputeEngagement(reason: "window titles available")
        }

        engine.inset = CGFloat(settingsStore.settings.edgeInset)
        engine.holdToReleaseMask = settingsStore.settings.holdToReleaseModifier.cgFlag
        engine.onIntentionalAppSwitch = { [weak self] in
            self?.suspendClickShieldForIntentionalSwitch()
        }

        // Install the event tap eagerly. If Accessibility hasn't been granted
        // yet, the tap won't install — we surface that via permissions UI and
        // auto-retry above when permission flips on.
        _ = engine.installTap()

        profileStore.onChange = { [weak self] in
            guard let self, self.homeMode == .profiles else { return }
            self.updateAutomation()
            self.recomputeEngagement(reason: "profiles changed")
        }
        focusMonitor.onChange = { [weak self] in
            guard let self else { return }
            self.profileSwitch.observeFocus(self.focusMonitor.frontmostBundleID)
            self.recomputeEngagement(reason: "focus changed")
        }
        focusMonitor.start()

        screenSaverMonitor.onChange = { [weak self] in
            self?.recomputeEngagement(reason: "screensaver changed")
        }
        screenSaverMonitor.start()

        wireHotkeys()

        if homeMode == .profiles || (!ProfileAutomation.isAutomaticLaunch && settingsStore.settings.autoStartConfinementOnLaunch) {
            arm()
        }

        soundNotification.requestNotificationAuthorizationIfNeeded()
    }

    func shutdown() {
        automation.stop()
        disarm()
        engine.uninstallTap()
        focusMonitor.stop()
        screenSaverMonitor.stop()
        hotkeyManager.unregisterAll()
        settingsStore.saveNow()
    }

    // MARK: - Hotkeys

    func wireHotkeys() {
        hotkeyManager.unregisterAll()
        hotkeyManager.register(.toggle, hotkey: settingsStore.settings.toggleHotkey)
        hotkeyManager.register(.pickWindow, hotkey: settingsStore.settings.pickWindowHotkey)
        hotkeyManager.register(.panic, hotkey: settingsStore.settings.panicHotkey)

        hotkeyManager.setHandler(.toggle) { [weak self] in
            self?.toggleArmed()
        }
        hotkeyManager.setHandler(.pickWindow) { [weak self] in
            self?.openWindowPicker()
        }
        hotkeyManager.setHandler(.panic) { [weak self] in
            self?.panicRelease()
        }
    }

    // MARK: - Arm / disarm / panic

    func arm() {
        isPanicReleased = false
        isArmed = true
        recomputeEngagement(reason: "armed")
    }

    func disarm() {
        cancelProfileSwitch()
        isArmed = false
        engine.disengage()
        overlayRect = nil
        clearClickShield()
        clickShieldSuspendedUntilTargetFocus = false
        engagementStatus = homeMode == .profiles ? "Profiles paused" : "Off"
        if settingsStore.settings.soundOnUnlock { soundNotification.playUnlockSound() }
        if settingsStore.settings.notifyOnUnlock {
            soundNotification.notify(title: "CursorConfine", body: "Cursor released")
        }
    }

    func toggleArmed() {
        if isArmed { disarm() } else { arm() }
    }

    /// Emergency release — always frees the cursor regardless of state. Stays
    /// released until the user re-arms. Distinct from disarm so a future "hold
    /// to re-arm" feature can be layered on top.
    func panicRelease() {
        cancelProfileSwitch()
        isPanicReleased = true
        isArmed = false
        engine.disengage()
        overlayRect = nil
        clearClickShield()
        clickShieldSuspendedUntilTargetFocus = false
        engagementStatus = "Released (panic key)"
        if settingsStore.settings.notifyOnUnlock {
            soundNotification.notify(title: "CursorConfine", body: "Panic-released")
        }
    }

    // MARK: - Picking

    /// Set the target to a specific window enumerated from the picker.
    func selectWindow(_ w: WindowInfo) {
        var t = currentTarget
        t.mode = .window
        t.windowSelection = WindowSelection(from: w)
        currentTarget = t
        trackedWindowID = w.id
    }

    func setRectangleTarget(_ rect: CGRect) {
        let screen = Geometry.screenContainingCGRect(rect)
        let uuid: String? = {
            guard let screen,
                  let sid = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            else { return nil }
            return DisplayService.uuid(for: sid)
        }()
        var t = currentTarget
        t.mode = .rectangle
        t.rectangle = SavedRect(rect: rect, displayUUID: uuid)
        currentTarget = t
    }

    func setDisplayTarget(_ display: DisplayInfo) {
        var t = currentTarget
        t.mode = .display
        t.displayUUID = display.uuid
        currentTarget = t
    }

    func setFocusedWindowMode() {
        var t = currentTarget
        t.mode = .focusedWindow
        currentTarget = t
    }

    // Surfaces a UI intent; wired to the SwiftUI layer through a NotificationCenter post.
    func openWindowPicker() {
        NotificationCenter.default.post(name: .cursorConfineOpenWindowPicker, object: nil)
    }

    // MARK: - Focus / profile reactions

    private func releaseForStandby(_ status: String) {
        engine.disengage()
        overlayRect = nil
        clearClickShield()
        clickShieldSuspendedUntilTargetFocus = false
        engagementStatus = status
    }

    private func applyProfiles() {
        let bundle = focusMonitor.frontmostBundleID
        guard profileSwitch.source == nil,
              let profile = profileStore.profile(for: bundle) else {
            releaseForStandby("Profiles · Waiting for a matching app")
            return
        }
        guard let window = profile.focusedWindow(bundle: bundle, pid: focusMonitor.frontmostPID,
                                                 front: focusMonitor.frontmostWindow,
                                                 windows: windowService.enumerate()) else {
            releaseForStandby("Profiles · Waiting for \(profile.name)")
            return
        }

        let rect: CGRect?
        switch profile.mode {
        case .window, .focusedWindow:
            rect = window.bounds
        case .rectangle:
            rect = profile.rectangle?.cgRect
        case .display:
            rect = displayService.enumerate().filter { $0.boundsCG.intersects(window.bounds) }.max {
                let a = $0.boundsCG.intersection(window.bounds)
                let b = $1.boundsCG.intersection(window.bounds)
                return a.width * a.height < b.width * b.height
            }?.boundsCG
        }
        guard let rect, !rect.isEmpty else {
            releaseForStandby("Profiles · No target for \(profile.name)")
            return
        }
        setClickShieldRect(rect)
        engage(rect, summary: profile.name)
    }

    /// Decide whether the engine should currently be engaged, and to what rect.
    /// Idempotent — safe to call from many places (focus changes, target changes,
    /// screensaver changes, settings changes, etc.).
    func recomputeEngagement(reason: String) {
        defer { Log.engine.debug("recompute(\(reason, privacy: .public)) -> \(self.engagementStatus, privacy: .public)") }

        // Re-apply runtime config
        engine.inset = CGFloat(settingsStore.settings.edgeInset)
        engine.holdToReleaseMask = settingsStore.settings.holdToReleaseModifier.cgFlag

        // Tap-not-installed is the dominant state — without it no clamping
        // can possibly happen, regardless of armed/target/focus. Surface that
        // BEFORE anything else so the UI stops claiming "Locked" while the
        // cursor can still walk off the rect.
        if !engine.isTapInstalled {
            releaseForStandby("Engine not running — Accessibility required")
            return
        }
        if isPanicReleased {
            releaseForStandby("Released (panic key)")
            return
        }
        if !isArmed {
            releaseForStandby(homeMode == .profiles ? "Profiles paused" : "Off")
            return
        }
        if settingsStore.settings.pauseWhenScreenSaverActive,
           (screenSaverMonitor.isScreenSaverActive || screenSaverMonitor.isScreenLocked) {
            releaseForStandby("Paused (screen locked / saver)")
            return
        }
        if homeMode == .profiles {
            applyProfiles()
            return
        }

        guard let resolvedRect = resolveTargetRect() else {
            engine.disengage()
            overlayRect = nil
            clearClickShield()
            clickShieldSuspendedUntilTargetFocus = false
            engagementStatus = "Waiting on target…"
            return
        }

        let isFocusOnTargetNow = !requiresFocusGate || focusIsOnTarget()
        let shouldResumeShield = isFocusOnTargetNow || targetAppIsFrontmost()
        if shouldResumeShield {
            clickShieldSuspendedUntilTargetFocus = false
            setClickShieldRect(resolvedRect)
        } else if clickShieldSuspendedUntilTargetFocus {
            clearClickShield()
        } else {
            setClickShieldRect(resolvedRect)
        }

        // Focus gate: for window/focusedWindow modes, only engage when the target
        // window is frontmost.
        if requiresFocusGate && !isFocusOnTargetNow {
            engine.disengage()
            overlayRect = nil
            engagementStatus = "Standby (target not focused)"
            return
        }

        engage(resolvedRect, summary: currentTarget.summary)
    }

    private func engage(_ resolvedRect: CGRect, summary: String) {
        let wasConfining = engine.isConfining
        engine.engage(rect: resolvedRect)
        overlayRect = resolvedRect
        engagementStatus = "Locked: \(summary)"

        if !wasConfining {
            if settingsStore.settings.soundOnLock { soundNotification.playLockSound() }
            if settingsStore.settings.notifyOnLock {
                soundNotification.notify(title: "CursorConfine",
                                         body: "Cursor locked to \(summary)")
            }
        }
    }

    private func setClickShieldRect(_ rect: CGRect) {
        clickShieldRect = rect
    }

    private func clearClickShield() {
        clickShieldRect = nil
    }

    private func suspendClickShieldForIntentionalSwitch() {
        clickShieldSuspendedUntilTargetFocus = true
        clearClickShield()
        guard homeMode == .profiles, isArmed, !isPanicReleased,
              profileStore.profile(for: focusMonitor.frontmostBundleID) != nil else { return }

        cancelProfileSwitch()
        profileSwitch.begin(from: focusMonitor.frontmostBundleID)
        releaseForStandby("Profiles · Switching apps")
        // A cancelled switch has no new activation event. Recheck real focus
        // after the modifier is up, without rearming a paused or panic release.
        switchRecoveryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(350)) }
                catch { return }
                guard let self, self.profileSwitch.source != nil else { return }
                let flags = CGEventSource.flagsState(.combinedSessionState)
                if flags.contains(.maskCommand) || flags.contains(.maskAlternate) { continue }
                self.focusMonitor.refresh()
                self.profileSwitch.reset()
                self.recomputeEngagement(reason: "app switch settled")
                return
            }
        }
    }

    private func cancelProfileSwitch() {
        switchRecoveryTask?.cancel()
        switchRecoveryTask = nil
        profileSwitch.reset()
    }

    private var requiresFocusGate: Bool {
        switch currentTarget.mode {
        case .window, .focusedWindow: return true
        case .rectangle, .display:    return false
        }
    }

    private func focusIsOnTarget() -> Bool {
        switch currentTarget.mode {
        case .window:
            guard let sel = currentTarget.windowSelection else { return false }
            let windows = windowService.enumerate()
            guard let target = windowService.resolve(selection: sel, in: windows) else {
                return false
            }
            trackedWindowID = target.id
            return sel.isFocused(target: target,
                                 frontmostBundleID: focusMonitor.frontmostBundleID,
                                 frontmostPID: focusMonitor.frontmostPID,
                                 frontmostWindowID: focusMonitor.frontmostWindowID)
        case .focusedWindow:
            return focusMonitor.frontmostWindowID != nil
        default:
            return true
        }
    }

    private func targetAppIsFrontmost() -> Bool {
        switch currentTarget.mode {
        case .window:
            guard let sel = currentTarget.windowSelection else { return false }

            let windows = windowService.enumerate()
            guard let target = windowService.resolve(selection: sel, in: windows) else {
                return false
            }

            if focusMonitor.frontmostPID == target.pid {
                return true
            }
            if let selectedBundle = sel.bundleIdentifier,
               focusMonitor.frontmostBundleID == selectedBundle {
                return true
            }
            return false

        case .focusedWindow:
            return focusMonitor.frontmostWindowID != nil

        case .rectangle, .display:
            return true
        }
    }

    private func resolveTargetRect() -> CGRect? {
        switch currentTarget.mode {
        case .window:
            guard let sel = currentTarget.windowSelection else { return nil }
            let windows = windowService.enumerate()
            guard let target = windowService.resolve(selection: sel, in: windows) else {
                return nil
            }
            trackedWindowID = target.id
            return windowService.currentBounds(forWindowID: target.id) ?? target.bounds

        case .focusedWindow:
            guard let id = focusMonitor.frontmostWindowID else { return nil }
            focusedTrackedWindowID = id
            return windowService.currentBounds(forWindowID: id)

        case .rectangle:
            return currentTarget.rectangle?.cgRect

        case .display:
            guard let uuid = currentTarget.displayUUID,
                  let display = displayService.resolve(uuid: uuid)
            else { return nil }
            return display.boundsCG
        }
    }
}

extension Notification.Name {
    static let cursorConfineOpenWindowPicker = Notification.Name("cursorConfineOpenWindowPicker")
    static let cursorConfineStartRegionPicker = Notification.Name("cursorConfineStartRegionPicker")
}

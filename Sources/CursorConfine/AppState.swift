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

    /// The current target, defaulted from settings.lastTarget.
    var currentTarget: ConfinementTarget {
        didSet {
            settingsStore.settings.lastTarget = currentTarget
            recomputeEngagement(reason: "target changed")
        }
    }

    /// Last resolved windowID for the .window mode target (for stable tracking).
    private(set) var trackedWindowID: CGWindowID?

    /// Last resolved windowID for .focusedWindow mode.
    private(set) var focusedTrackedWindowID: CGWindowID?

    /// Bound observable for visual overlays shown only while actively locked.
    private(set) var overlayRect: CGRect?

    /// Bound observable for the outside-click shield. Unlike `overlayRect`,
    /// this stays populated while armed even if the target briefly loses focus,
    /// so one leaked click cannot remove the shield for the next one.
    private(set) var clickShieldRect: CGRect?

    private var clickShieldSuspendedUntilTargetFocus = false
    private var leagueProfileScope = LeagueProfileScope()
    private var leagueSwitchRecoveryTask: Task<Void, Never>?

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

        self.currentTarget = settings.settings.lastTarget
    }

    // MARK: - Bootstrap

    func bootstrap() {
        Log.engine.info("League profile scope fix v2")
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

        focusMonitor.onChange = { [weak self] in
            self?.handleFocusChange()
        }
        focusMonitor.start()

        screenSaverMonitor.onChange = { [weak self] in
            self?.recomputeEngagement(reason: "screensaver changed")
        }
        screenSaverMonitor.start()

        wireHotkeys()

        if settingsStore.settings.autoStartConfinementOnLaunch {
            arm()
        }

        soundNotification.requestNotificationAuthorizationIfNeeded()
    }

    func shutdown() {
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
        leagueProfileScope.reset()
        leagueSwitchRecoveryTask?.cancel()
        isArmed = false
        engine.disengage()
        overlayRect = nil
        clearClickShield()
        clickShieldSuspendedUntilTargetFocus = false
        engagementStatus = "Off"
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
        leagueProfileScope.reset()
        leagueSwitchRecoveryTask?.cancel()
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

    private func handleFocusChange() {
        // Profile autoactivation: when the frontmost app changes, see if a
        // profile for that bundle ID is armed.
        leagueProfileScope.observeFocus(focusMonitor.frontmostBundleID)
        if let bundle = focusMonitor.frontmostBundleID,
           let profile = profileStore.profile(for: bundle) {
            if profile.usesLeagueGameWindow {
                leagueProfileScope.activate()
                // A window-list notification can arrive before the app switch
                // completes; do not re-arm while the switch is in progress.
                if leagueProfileScope.isSwitchSuspended {
                    recomputeEngagement(reason: "League app switch in progress")
                    return
                }
            } else {
                leagueProfileScope.reset()
                leagueSwitchRecoveryTask?.cancel()
            }
            let windows = windowService.enumerate()
            let target = profile.toTarget(matching: windows)
            if target != currentTarget {
                currentTarget = target
                Log.profiles.info("Auto-applied profile '\(profile.name, privacy: .public)' for \(bundle, privacy: .public)")
            }
            // Profiles imply arming for that app.
            isArmed = true
            isPanicReleased = false
        }
        recomputeEngagement(reason: "focus changed")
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
            engine.disengage()
            overlayRect = nil
            clearClickShield()
            clickShieldSuspendedUntilTargetFocus = false
            engagementStatus = "Engine not running — Accessibility required"
            return
        }

        if isPanicReleased {
            engine.disengage()
            overlayRect = nil
            clearClickShield()
            clickShieldSuspendedUntilTargetFocus = false
            engagementStatus = "Released (panic key)"
            return
        }
        if !isArmed {
            engine.disengage()
            overlayRect = nil
            clearClickShield()
            clickShieldSuspendedUntilTargetFocus = false
            engagementStatus = "Off"
            return
        }
        if settingsStore.settings.pauseWhenScreenSaverActive,
           (screenSaverMonitor.isScreenSaverActive || screenSaverMonitor.isScreenLocked) {
            engine.disengage()
            overlayRect = nil
            clearClickShield()
            clickShieldSuspendedUntilTargetFocus = false
            engagementStatus = "Paused (screen locked / saver)"
            return
        }

        // An automatic League profile owns its confinement independently of
        // the general Home mode. Never clamp (or shield) a fallback window.
        if leagueProfileScope.isActive &&
            (leagueProfileScope.isSwitchSuspended || !leagueProfileScope.accepts(currentTarget)) {
            engine.disengage()
            overlayRect = nil
            clearClickShield()
            engagementStatus = "Standby (League profile)"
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

        let wasConfining = engine.isConfining
        engine.engage(rect: resolvedRect)
        overlayRect = resolvedRect
        engagementStatus = "Locked: \(currentTarget.summary)"

        if !wasConfining {
            if settingsStore.settings.soundOnLock { soundNotification.playLockSound() }
            if settingsStore.settings.notifyOnLock {
                soundNotification.notify(title: "CursorConfine",
                                         body: "Cursor locked to \(currentTarget.summary)")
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
        guard leagueProfileScope.isActive else { return }

        leagueProfileScope.beginIntentionalSwitch(frontmostBundleID: focusMonitor.frontmostBundleID)
        engine.disengage()
        overlayRect = nil
        engagementStatus = "Standby (League app switch)"
        // If a switch is cancelled without leaving League, recover once the
        // switch modifier has been released and focus is still on the game.
        leagueSwitchRecoveryTask?.cancel()
        leagueSwitchRecoveryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(700)) }
                catch { return }
                guard let self, self.leagueProfileScope.phase == .switchingAway else { return }
                let flags = CGEventSource.flagsState(.combinedSessionState)
                if flags.contains(.maskCommand) || flags.contains(.maskAlternate) { continue }
                let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                self.leagueProfileScope.observeFocus(bundle)
                self.leagueProfileScope.recoverCancelledSwitch(frontmostBundleID: bundle)
                self.recomputeEngagement(reason: "League app switch settled")
                return
            }
        }
    }

    private var requiresFocusGate: Bool {
        switch currentTarget.mode {
        case .window, .focusedWindow: return true
        case .rectangle, .display:    return false
        }
    }

    private func focusIsOnTarget() -> Bool {
        if leagueProfileScope.isActive &&
            !leagueProfileScope.canClamp(target: currentTarget, frontmostBundleID: focusMonitor.frontmostBundleID) {
            return false
        }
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
    static let cursorConfineOpenMain = Notification.Name("cursorConfineOpenMain")
    static let cursorConfineStartRegionPicker = Notification.Name("cursorConfineStartRegionPicker")
}

import AppKit
import Combine
import CoreVideo
import Foundation
import ImageIO

/// App-wide state and the glue that wires the detection pipeline together.
///
/// Owns the camera (behind the ``FrameSource`` seam), detector, alert manager, and the
/// ``PowerCoordinator``, and exposes a single `isWatching` switch that the menu-bar UI
/// toggles. The app runs on one instance, ``shared``.
@MainActor
final class AppState: ObservableObject {
    /// The app's single instance, shared by the SwiftUI scenes (``ShooApp``) and the app
    /// delegate (``ShooAppDelegate``) so it exists at launch, before any menu content has
    /// appeared. Tests create their own instances.
    static let shared = AppState()

    /// How long the overlay's "Snooze" button quiets watching for.
    static let overlaySnoozeMinutes = 5

    /// Whether Shoo is actively watching the webcam (user intent).
    @Published var isWatching: Bool = false

    /// Single source of truth for capture lifecycle, mirrored from the ``FrameSource``.
    @Published private(set) var sessionState: CameraSessionState = .idle

    /// User-facing camera authorization status, derived from `sessionState`/permission.
    @Published private(set) var cameraStatus: CameraPermission.Status = CameraPermission.current

    /// When set (and in the future), watching is snoozed until this instant; the menu shows
    /// a "snoozed" state and a "Resume now" affordance. Distinct from a session pause.
    @Published private(set) var snoozeUntil: Date?

    /// In-memory mirror of how many reminders fired today (persisted daily; resets at the
    /// date rollover). Surfaced in the menu as "N reminders today".
    @Published private(set) var triggersToday: Int = 0

    /// When the user overrides the active-hours schedule from the menu ("Watch anyway"), the
    /// schedule is ignored until this instant: its next boundary, so the override doesn't bleed
    /// into future active/inactive windows.
    @Published private(set) var scheduleOverrideUntil: Date?

    /// Reminders per day for the last week, oldest first. Drawn as a small chart in the menu.
    @Published private(set) var lastSevenDays: [CatchStatsStore.Day] = []

    let settings: AppSettings

    /// Captures SwiftUI's `openSettings` action (set from the menu's `.onAppear`) so the menu
    /// can present the Settings window with the activation-policy dance an `LSUIElement` app
    /// needs to actually show & focus it.
    var openSettingsAction: (() -> Void)?

    /// The onboarding window while it's open (see ``OnboardingWindow``). A new window for each
    /// presentation, so the steps always start from the beginning.
    private var onboardingWindow: NSWindow?

    /// Injectable wall clock — defaults to `Date()`. Tests inject a controlled clock so snooze,
    /// schedule, and daily-stats logic is deterministic.
    let now: () -> Date

    private let camera: FrameSource
    private let detector: HandFaceDetector
    private let stats: CatchStatsStore
    private let presenter: AlertPresenter
    private let alerts: AlertManager
    private let power: PowerCoordinator
    /// The most recent processed camera frame, captured on the main actor just before a
    /// detection is handled. Read by ``presenter``'s snapshot provider to put a photo in the
    /// reminder overlay. In-memory only — never persisted.
    private var latestFrame: (buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation)?
    private var cancellables = Set<AnyCancellable>()
    private var foregroundWindowObserver: NSObjectProtocol?
    /// Notifications that mean "what time is it?" may have a new answer: a new day, waking from
    /// sleep, a clock change.
    private var timeObservers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var scheduleTimer: Timer?
    private var snoozeTimer: Timer?
    /// Windows we intentionally brought to the foreground (Settings / onboarding). Activation
    /// policy reverts to `.accessory` only when none of these remain visible — tracked by
    /// identity, not by (localized) window title. Weak, so closed windows drop out.
    private let trackedForegroundWindows = NSHashTable<NSWindow>.weakObjects()

    /// Override hooks so tests can drive the permission gate without real hardware or
    /// triggering the system prompt.
    var permissionProvider: () -> CameraPermission.Status = { CameraPermission.current }
    var permissionRequester: () async -> CameraPermission.Status = { await CameraPermission.request() }

    init(frameSource: FrameSource = CameraController(),
         detector: HandFaceDetector = HandFaceDetector(),
         settings: AppSettings? = nil,
         now: @escaping () -> Date = { Date() }) {
        self.now = now
        let settings = settings ?? AppSettings()
        self.settings = settings
        self.camera = frameSource
        self.detector = detector
        self.power = PowerCoordinator(frameSource: frameSource)
        // Alerting layer: shared clock keeps the state machine and stats in lock-step.
        let stats = CatchStatsStore(clock: now)
        let presenter = AlertPresenter(settings: settings)
        self.stats = stats
        self.presenter = presenter
        self.alerts = AlertManager(presenter: presenter, stats: stats, clock: now)
        self.alerts.escalationEnabled = settings.escalationEnabled
        wirePipeline()
        // Overlay dismiss/snooze affordances loop back through AppState so the menu's snooze
        // state + auto-resume timer stay consistent (not just the alert-only quiet).
        presenter.bindOverlay(
            onDismiss: { [weak self] in self?.alerts.dismiss() },
            onSnooze: { [weak self] in self?.snooze(for: AppState.overlaySnoozeMinutes) }
        )
        // Put a small camera photo in the overlay (when enabled). Evaluated at present-time so
        // it reflects the frame current when the reminder fires.
        presenter.snapshotProvider = { [weak self] in
            guard let self, self.settings.snapshotInReminderEnabled,
                  let frame = self.latestFrame else { return nil }
            return CameraSnapshot.image(from: frame.buffer, orientation: frame.orientation)
        }
        // Push the initial sensitivity + watched-gesture config and keep it in sync.
        detector.updateConfig(currentDetectorConfig())
        observeSensitivity()
        observeWatchedGestures()
        observeAlertSettings()
        observePreferredCamera()
        // Keep the menu's "reminders today" counter fresh.
        self.alerts.onFire = { [weak self] in self?.refreshTriggersToday() }
        refreshTriggersToday()
        // Reflect the real login-item state (it can desync from settings via System Settings).
        syncLaunchAtLogin()
        installForegroundWindowObserver()
        installTimeObservers()
        observeSchedule()
        scheduleBoundaryTimer()
        syncCaptureGates()
        // Honor a notification permission granted in a previous session without re-toggling.
        Task { await presenter.refreshNotificationAuthorization() }
    }

    // MARK: - Control

    func startWatching() {
        isWatching = true
        Task { await ensurePermissionThenStart() }
    }

    func stopWatching() {
        isWatching = false
        camera.stop()
        forgetFrames()
    }

    /// Start capture with the current snooze and schedule applied. ``FrameSource/stop()`` clears
    /// every pause reason, so they have to be re-applied before each start.
    private func startCamera() {
        syncCaptureGates()
        camera.start()
    }

    /// Keep the camera off while snoozed or outside active hours: there is nothing to watch for,
    /// so there is no reason for its light to be on.
    private func syncCaptureGates() {
        setPaused(isSnoozed, .snoozed)
        setPaused(!isWithinActiveHours, .outsideSchedule)
    }

    private func setPaused(_ paused: Bool, _ reason: CameraSessionState.PauseReason) {
        if paused { camera.pause(reason) } else { camera.resume(reason) }
    }

    /// Drop everything derived from past frames, so we neither hold on to a camera image while
    /// the camera is off nor resume mid-gesture.
    private func forgetFrames() {
        detector.reset()
        latestFrame = nil
        alerts.handleDetection(.none, cooldown: settings.cooldownSeconds)
    }

    func toggleWatching() {
        if isWatching { stopWatching() } else { startWatching() }
    }

    // MARK: - Windows

    /// Open the Settings window. As an accessory (menu-bar-only) app we must flip to `.regular`
    /// and activate so the window is focused and frontmost; the close observer restores
    /// `.accessory` once no tracked foreground window remains.
    func presentSettings() {
        enterForegroundWindow { [weak self] in
            if let openSettings = self?.openSettingsAction {
                openSettings()
            } else {
                Self.performSettingsMenuItem()
            }
        }
    }

    /// Flip to `.regular`, run `open`, activate, then track the window that became key so the
    /// revert logic keys off window *identity* rather than a localized title.
    private func enterForegroundWindow(_ open: () -> Void) {
        NSApp.setActivationPolicy(.regular)
        open()
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if let window = NSApp.keyWindow { self?.trackedForegroundWindows.add(window) }
            }
        }
    }

    /// Revert to a pure menu-bar agent (`.accessory`) once none of the tracked foreground
    /// windows (Settings / onboarding) remain visible. The overlay panel is never tracked, so
    /// it can't keep us in `.regular`. Idempotent — safe to call from multiple close paths.
    func revertActivationIfNoForegroundWindows() {
        guard NSApp.activationPolicy() == .regular else { return }
        let anyVisible = trackedForegroundWindows.allObjects.contains { $0.isVisible }
        if !anyVisible { NSApp.setActivationPolicy(.accessory) }
    }

    private func installForegroundWindowObserver() {
        foregroundWindowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            let closing = (note.object as? NSWindow).map { ObjectIdentifier($0) }
            // willClose fires before the window hides; defer a tick, then re-evaluate.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let onboarding = self.onboardingWindow, closing == ObjectIdentifier(onboarding) {
                        self.onboardingDidClose()
                    }
                    self.revertActivationIfNoForegroundWindows()
                }
            }
        }
    }

    deinit {
        if let observer = foregroundWindowObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        for (center, token) in timeObservers { center.removeObserver(token) }
        scheduleTimer?.invalidate()
        snoozeTimer?.invalidate()
    }

    // MARK: - Alert controls (consumed by plan 04's menu)

    /// Quiet reminders for `minutes` (overlay/sound/notification suppressed).
    func snoozeAlerts(minutes: Int) { alerts.snooze(minutes: minutes) }

    /// Turn reminders off until ``resumeAlerts()`` — distinct from stopping the camera.
    func pauseAlerts() { alerts.pause() }

    /// Re-enable reminders after a pause/snooze.
    func resumeAlerts() { alerts.resume() }

    /// Show a reminder now through every enabled channel (Settings' "Preview Reminder"). Goes
    /// straight to the presenter: no camera needed, and it doesn't count toward today's stats.
    func previewReminder() { presenter.present(level: .first) }

    /// Whether reminders are currently suppressed (paused or snoozed).
    var alertsSuppressed: Bool { alerts.isSuppressed }

    /// When the current snooze expires, if any.
    var snoozedUntil: Date? { alerts.snoozedUntil }

    /// Request notification authorization for the banner mode (plan 04 Settings).
    func requestNotificationAuthorization() async -> Bool {
        await presenter.requestNotificationAuthorization()
    }

    /// Resolve authorization, then start the camera (or surface why we can't).
    /// Internal (not private) so tests can await the gating directly.
    func ensurePermissionThenStart() async {
        sessionState = .starting
        switch permissionProvider() {
        case .authorized:
            cameraStatus = .authorized
            startCamera()
        case .notDetermined:
            let result = await permissionRequester()
            cameraStatus = result
            if result == .authorized {
                startCamera()
            } else {
                sessionState = .noPermission(result)
                isWatching = false
            }
        case .denied:
            cameraStatus = .denied
            sessionState = .noPermission(.denied)
            isWatching = false
        case .restricted:
            cameraStatus = .restricted
            sessionState = .noPermission(.restricted)
            isWatching = false
        }
    }

    /// Re-read permission (e.g. on menu appear / app activation): the user may have
    /// flipped the setting in System Settings while we ran. Auto-starts if appropriate.
    func refreshPermission() {
        let current = permissionProvider()
        cameraStatus = current
        switch current {
        case .authorized:
            // If the user wants to watch but we weren't running, (re)start.
            if isWatching, !isRunning {
                startCamera()
            }
        case .denied, .restricted, .notDetermined:
            // Permission revoked mid-session: actually stop capture (releases the camera +
            // resets the detector) rather than just flipping flags. `cameraStatus` (set above)
            // already drives `effectiveState` to the right permission state.
            if isWatching || isRunning {
                stopWatching()
            }
        }
    }

    /// Whether the capture session is currently delivering frames.
    private var isRunning: Bool {
        if case .running = sessionState { return true }
        return false
    }

    // MARK: - Plan 04: camera-status refresh & request

    /// Re-read the (non-prompting) camera authorization status into `cameraStatus`.
    /// Call on menu/app activation so a change made in System Settings is reflected, fixing
    /// the never-updated-status bug. Also re-syncs the login-item toggle.
    func refreshCameraStatus() {
        refreshTimedState()
        refreshPermission()
        syncLaunchAtLogin()
    }

    /// Request camera access at an explicit user action (onboarding's camera step). Only
    /// resolves permission; onboarding's Done button decides whether to start watching (see
    /// ``completeOnboarding()``). Never called on app launch.
    func requestCameraAccess() async {
        let result = await permissionRequester()
        cameraStatus = result
        if result != .authorized {
            sessionState = .noPermission(result)
        }
    }

    // MARK: - Plan 04: watch-level snooze

    /// Snooze *watching* for `minutes`: the camera goes off and reminders are quiet. Surfaced in
    /// the menu as a "snoozed" state with auto-resume.
    func snooze(for minutes: Int) {
        let until = now().addingTimeInterval(TimeInterval(minutes) * 60)
        snoozeUntil = until
        snoozeAlerts(minutes: minutes)
        scheduleSnoozeTimer(until: until)
        syncCaptureGates()
    }

    var isSnoozed: Bool {
        snoozeUntil.map { $0 > now() } ?? false
    }

    /// Snooze until tomorrow at the active-hours start (or 9am if no schedule), capped so the
    /// menu's "until HH:mm" reads naturally.
    func snoozeUntilTomorrowMorning() {
        let calendar = Calendar.current
        let startMinutes = settings.scheduleEnabled ? settings.activeStartMinutes : 540
        guard
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: now()),
            let target = calendar.date(
                bySettingHour: startMinutes / 60,
                minute: startMinutes % 60,
                second: 0,
                of: tomorrow
            )
        else { return }
        snoozeUntil = target
        let minutes = max(1, Int(target.timeIntervalSince(now()) / 60))
        snoozeAlerts(minutes: minutes)
        scheduleSnoozeTimer(until: target)
        syncCaptureGates()
    }

    /// Resume watching/reminders immediately, cancelling any active snooze.
    func resume() {
        snoozeUntil = nil
        snoozeTimer?.invalidate()
        snoozeTimer = nil
        resumeAlerts()
        syncCaptureGates()
    }

    private func scheduleSnoozeTimer(until: Date) {
        snoozeTimer?.invalidate()
        let interval = max(1, until.timeIntervalSince(now()))
        snoozeTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.handleSnoozeExpiry() }
        }
    }

    /// Internal (not private) so tests can drive expiry through the injected clock.
    func handleSnoozeExpiry() {
        guard let until = snoozeUntil else { return }
        if until <= now() {
            resume()
        } else {
            // The one-shot timer fired marginally early — re-arm to the real deadline
            // instead of bailing and leaving snoozeUntil/snoozeTimer stale forever.
            scheduleSnoozeTimer(until: until)
        }
    }

    // MARK: - Plan 04: scheduling

    /// Whether watching is permitted by the active-hours schedule right now. Outside active hours
    /// the camera is off (see ``syncCaptureGates()``) and the menu shows `.outsideSchedule`.
    var isWithinActiveHours: Bool {
        if let until = scheduleOverrideUntil, now() < until { return true }
        return settings.activeSchedule.isActive(at: now())
    }

    /// Watch now although it's outside active hours, until the next schedule boundary (menu
    /// "Watch anyway").
    func overrideSchedule() {
        scheduleOverrideUntil = nextBoundaryDate() ?? .distantFuture
        syncCaptureGates()
        if !isWatching { startWatching() }
    }

    /// Recompute schedule-derived state when active-hours settings change.
    private func observeSchedule() {
        Publishers.Merge4(
            settings.$scheduleEnabled.dropFirst().map { _ in () },
            settings.$activeStartMinutes.dropFirst().map { _ in () },
            settings.$activeEndMinutes.dropFirst().map { _ in () },
            settings.$activeWeekdays.dropFirst().map { _ in () }
        )
        // `@Published` publishes just *before* the value changes. Hopping through the main queue
        // makes the sink read the new schedule rather than the old one.
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in
            self?.scheduleOverrideUntil = nil  // it was about the schedule as it was
            self?.refreshTimedState()
        }
        .store(in: &cancellables)
    }

    /// The next instant the active-hours schedule opens or closes, or nil when it never does.
    func nextBoundaryDate() -> Date? {
        settings.activeSchedule.nextChange(after: now())
    }

    /// Arm a one-shot timer to the next schedule boundary, to turn the camera on or off and
    /// re-render the menu (a computed `effectiveState` won't update on its own).
    private func scheduleBoundaryTimer() {
        scheduleTimer?.invalidate()
        scheduleTimer = nil
        guard let next = nextBoundaryDate() else { return }
        let interval = max(1, next.timeIntervalSince(now()))
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.refreshTimedState() }
        }
    }

    /// Bring everything that depends on the time of day up to date: snooze, active hours, the
    /// daily counts. Called when a timer says so, and also whenever a timer can't be relied on:
    /// timers stand still while the Mac sleeps, so after a night's sleep they're hours late.
    func refreshTimedState() {
        handleSnoozeExpiry()
        if let until = scheduleOverrideUntil, until <= now() { scheduleOverrideUntil = nil }
        syncCaptureGates()
        scheduleBoundaryTimer()
        refreshTriggersToday()
        objectWillChange.send()  // re-render the menu's computed effectiveState
    }

    private func installTimeObservers() {
        let sources: [(NotificationCenter, Notification.Name)] = [
            (.default, .NSCalendarDayChanged),
            (.default, .NSSystemClockDidChange),
            (.default, .NSSystemTimeZoneDidChange),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)
        ]
        timeObservers = sources.map { center, name in
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshTimedState() }
            }
            return (center, token)
        }
    }

    // MARK: - Plan 04: daily stats

    /// Refresh the reminder counts from the catch-stats store (called on each fire and on appear).
    func refreshTriggersToday() {
        triggersToday = stats.count(on: now())
        lastSevenDays = stats.last7Days()
    }

    // MARK: - Plan 04: launch-at-login sync

    /// Authoritatively re-read the login-item state from `SMAppService` and mirror it into
    /// settings, so a user toggling the item in System Settings is reflected in the UI.
    func syncLaunchAtLogin() {
        let enabled = (LaunchAtLogin.state == .enabled)
        if settings.launchAtLogin != enabled {
            settings.launchAtLogin = enabled
        }
    }

    // MARK: - Wiring

    private func wirePipeline() {
        // Mirror camera state into our published source of truth.
        camera.onStateChange = { [weak self] state in
            // `onStateChange` is documented to arrive on the main actor.
            MainActor.assumeIsolated {
                self?.apply(state)
            }
        }

        // Camera frames → detector. Detector ``DetectionResult`` → alerts.
        camera.onFrame = { [weak self] pixelBuffer, orientation in
            guard let self else { return }
            self.detector.process(pixelBuffer, orientation: orientation) { result in
                Task { @MainActor in
                    // A frame that was still being analyzed when capture stopped or paused.
                    guard self.isWatching, self.isRunning else { return }
                    // Stash the current frame before handling so a synchronous fire can put it
                    // in the overlay (the pooled buffer is safe to cross queues).
                    self.latestFrame = (pixelBuffer, orientation)
                    self.alerts.handleDetection(result, cooldown: self.settings.cooldownSeconds)
                }
            }
        }
    }

    /// The detector config derived from both the sensitivity slider and the watched-gesture
    /// selection (disabled gestures are gated out by region).
    private func currentDetectorConfig() -> DetectorConfig {
        DetectorConfig.from(sensitivity: settings.sensitivity)
            .applying(gestures: settings.watchedGestures)
    }

    /// Rebuild the detector config whenever the sensitivity slider changes and push it onto
    /// the detection queue (the detector handles the cross-thread hop). Debounced: a slider
    /// drag emits many values per second and each rebuild is a queue hop + analyzer swap.
    private func observeSensitivity() {
        settings.$sensitivity
            .removeDuplicates()
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.detector.updateConfig(self.currentDetectorConfig())
            }
            .store(in: &cancellables)
    }

    /// Rebuild the detector config when the watched-gesture selection changes, so disabling a
    /// gesture stops it firing live.
    private func observeWatchedGestures() {
        settings.$watchedGestures
            .removeDuplicates()
            .receive(on: DispatchQueue.main)  // read the new value, not the old (see observeSchedule)
            .sink { [weak self] _ in
                guard let self else { return }
                self.detector.updateConfig(self.currentDetectorConfig())
            }
            .store(in: &cancellables)
    }

    /// Keep the alert manager's escalation toggle in sync with settings. The presenter reads
    /// the other alert-mode settings live on each fire, so they need no observer here.
    private func observeAlertSettings() {
        settings.$escalationEnabled
            .removeDuplicates()
            .sink { [weak self] enabled in self?.alerts.escalationEnabled = enabled }
            .store(in: &cancellables)
    }

    /// Hand the camera picked in Settings to the capture layer, now and whenever it changes.
    private func observePreferredCamera() {
        settings.$preferredCameraID
            .removeDuplicates()
            .sink { [weak self] id in self?.camera.selectCamera(id: id) }
            .store(in: &cancellables)
    }

    /// Apply a state transition reported by the camera, keeping `cameraStatus` consistent.
    private func apply(_ state: CameraSessionState) {
        let wasRunning = isRunning
        sessionState = state
        if wasRunning, !isRunning { forgetFrames() }
        switch state {
        case .noPermission(let status):
            cameraStatus = status
        case .running:
            cameraStatus = .authorized
        default:
            break
        }
    }
}

// MARK: - Launch, relaunch & onboarding

extension AppState {
    /// Launch-time entry point, called by ``ShooAppDelegate``. The first run opens onboarding,
    /// because a menu-bar app otherwise shows no window at all; later launches resume watching
    /// if the user opted in.
    func handleLaunch() {
        if settings.hasOnboarded {
            startWatchingOnLaunchIfNeeded()
        } else {
            presentOnboarding()
        }
    }

    /// Honors "Start watching on launch": only once onboarding is done, and only when camera
    /// access is already granted, so a launch (e.g. at login) never shows the camera prompt.
    func startWatchingOnLaunchIfNeeded() {
        guard settings.hasOnboarded, settings.startWatchingOnLaunch, !isWatching,
              permissionProvider() == .authorized
        else { return }
        startWatching()
    }

    /// Shoo was launched again while already running (Finder, Spotlight, Launchpad). Bring an
    /// open Shoo window forward; otherwise show onboarding if it's unfinished, or Settings.
    func handleReopen() {
        if let window = trackedForegroundWindows.allObjects.first(where: { $0.isVisible }) {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else if !settings.hasOnboarded {
            presentOnboarding()
        } else {
            presentSettings()
        }
    }

    /// Open (or bring forward) the onboarding window, with the same activation dance and
    /// identity tracking as Settings.
    func presentOnboarding() {
        let window = onboardingWindow ?? OnboardingWindow.make(appState: self)
        onboardingWindow = window
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        trackedForegroundWindows.add(window)
    }

    /// Onboarding's Done button: start watching if the user chose to, then close the window.
    /// Closing is what marks onboarding complete (see ``onboardingDidClose()``).
    func completeOnboarding() {
        if settings.startWatchingOnLaunch, cameraStatus == .authorized, !isWatching {
            startWatching()
        }
        onboardingWindow?.close()
    }

    /// Runs after the onboarding window has closed, via Done or the close button. Closing early
    /// still counts as onboarded, so the window doesn't come back at every launch.
    private func onboardingDidClose() {
        settings.hasOnboarded = true
        onboardingWindow = nil
    }

    /// Trigger the "Settings…" (⌘,) item SwiftUI adds to the app menu for the `Settings` scene.
    /// This opens Settings before the menu has handed over its `openSettings` action, e.g. on a
    /// relaunch when the menu was never opened.
    fileprivate static func performSettingsMenuItem() {
        let items = (NSApp.mainMenu?.items ?? []).compactMap(\.submenu).flatMap(\.items)
        let isSettingsItem = { (item: NSMenuItem) in
            item.keyEquivalent == "," && item.keyEquivalentModifierMask == .command
        }
        guard let item = items.first(where: isSettingsItem), let menu = item.menu else { return }
        menu.performActionForItem(at: menu.index(of: item))
    }
}

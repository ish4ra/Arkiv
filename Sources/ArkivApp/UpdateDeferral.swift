import AppKit

/// Decides when an update found by a scheduled check may appear.
///
/// Sparkle has already verified the signed feed and prepared its own update
/// window by the time an update is held here. Holding only delays showing that
/// window: until no archive work is running, first-run Finder setup is closed,
/// and the user has just come to Arkiv rather than being in the middle of using
/// it. **Check for Updates…** never waits; it brings a held update forward.
///
/// Vetoing the check instead would use up Sparkle's 24-hour interval, so a
/// user who always launches Arkiv by opening an archive might never be told.
final class UpdateDeferral: NSObject {
    static let pollInterval: TimeInterval = 1

    var isWorkInProgress: () -> Bool = { false }
    var isOnboardingVisible: () -> Bool = { false }
    var isAppActive: () -> Bool = { NSApp.isActive }
    var automaticChecksEnabled: () -> Bool = { true }
    /// Brings Sparkle's prepared update window forward.
    var showHeldUpdate: () -> Void = {}

    private(set) var isHoldingUpdate = false
    private var waitsForActivation = false
    private var foundAtOpportuneTime = false
    private var relaunch: (() -> Void)?
    private let usesTimer: Bool
    private var timer: Timer?

    /// Tests pass `usesTimer: false` and call `reevaluate()` themselves.
    init(usesTimer: Bool = true) {
        self.usesTimer = usesTimer
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(applicationDidBecomeActive(_:)),
            name: NSApplication.didBecomeActiveNotification, object: nil)
    }
    deinit { timer?.invalidate() }

    /// Whether something still has to change before the held work can proceed
    /// without the user returning to Arkiv first. The timer runs only then.
    var needsPolling: Bool { relaunch != nil || (isHoldingUpdate && !waitsForActivation) }

    private var canPresent: Bool { automaticChecksEnabled() && !isWorkInProgress() && !isOnboardingVisible() }

    /// `opportune` is Sparkle's judgement that Arkiv was just launched or
    /// activated, or that the Mac has been idle.
    func shouldPresentImmediately(opportune: Bool) -> Bool {
        foundAtOpportuneTime = opportune
        return opportune && canPresent
    }

    /// Sparkle left a scheduled update for Arkiv to show later.
    func hold() {
        isHoldingUpdate = true
        waitsForActivation = !foundAtOpportuneTime
        updateTimer()
    }

    /// The user saw or answered the update, or Sparkle ended the session.
    func release() {
        isHoldingUpdate = false
        updateTimer()
    }

    /// The user chose Install and Relaunch. Returns true if that has to wait
    /// for running archive work; `install` then runs once the work has ended.
    func postponeRelaunch(_ install: @escaping () -> Void) -> Bool {
        guard isWorkInProgress() else { return false }
        relaunch = install
        updateTimer()
        return true
    }

    func reevaluate() {
        if let install = relaunch, !isWorkInProgress() {
            relaunch = nil
            updateTimer()
            install()
            return
        }
        if isHoldingUpdate, !waitsForActivation {
            if !automaticChecksEnabled() {
                isHoldingUpdate = false // Turned off meanwhile; only a manual check shows it now.
            } else if !isAppActive() {
                waitsForActivation = true // Showing it now would pull Arkiv in front of another app.
            } else if canPresent {
                isHoldingUpdate = false
                updateTimer()
                showHeldUpdate()
                return
            }
        }
        updateTimer()
    }

    /// Waits for the next poll rather than showing at once: activation often
    /// comes just before the archive the user opened starts loading.
    @objc func applicationDidBecomeActive(_ notification: Notification) {
        waitsForActivation = false
        updateTimer()
    }

    private func updateTimer() {
        guard needsPolling else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard usesTimer, timer == nil else { return }
        // Default run loop mode: never fires during modal panels or menu tracking.
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            self?.reevaluate()
        }
        timer?.tolerance = Self.pollInterval / 2
    }
}

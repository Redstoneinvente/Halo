import SwiftUI
import AppKit
import ApplicationServices
import CoreGraphics
import IOKit
import Combine
import AppIntents

/// Readiness gate for Halo's normal surface runtime.
/// HaloFeatureAccess is the authoritative source of truth for the active Lite/Full edition.
/// The surface runtime is ready in both Lite and Full, but remains unavailable while access
/// verification/selection is still in progress. Premium services are controlled separately.
@MainActor
final class HaloRuntimeGate: ObservableObject {
    static let shared = HaloRuntimeGate()

    @Published private(set) var isReady = false

    private init() {}

    func setReady(_ ready: Bool) {
        guard isReady != ready else { return }
        isReady = ready
    }
}

@main
struct HaloApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        Settings { SettingsView(store: delegate.store).frame(width: 800, height: 640) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private enum StartupAccessState: Equatable {
        case launching
        case verifyingAccess
        case accessSelection
        case lite
        case full
    }

    let store = AppStore()
    private var engine: WindowManager?
    private var hudController: HaloHUDController?
    private var status: NSStatusItem?
    private var settings: NSWindow?
    private var hudSettings: NSWindow?
    private var setupWindow: NSWindow?
    private var accessWindow: NSWindow?
    private var commercialBag = Set<AnyCancellable>()
    private var licenseClipboardTimer: Timer?
    private var licenseClipboardChangeCount = NSPasteboard.general.changeCount
    private var runtimeServicesStarted = false
    private var setupShownThisLaunch = false
    private var startupAccessState: StartupAccessState = .launching
    private var initialAccessVerificationCompleted = false
    private let updater = HaloUpdateController.shared
    private let appStoreLicensing: any AppStoreLicensing = AppStoreLicensingProvider.shared
    private let featureAccess = HaloFeatureAccess.shared
    private let whatsNew = HaloWhatsNewCoordinator.shared
    private let setupCompletedKey = "HaloSetupCompletedV1"
    // Development switch: keep this true while we iterate on onboarding.
    private let forceSetupEveryLaunch = false

    private var fullEntitlementAvailable: Bool {
        if HaloDistribution.current.supportsAppStoreLicensing {
            return appStoreLicensing.state.grantsAccess
        }
        guard HaloDistribution.current.supportsExternalLicensing else { return true }
        let account = HaloAccountManager.shared
        return account.isSignedIn && HaloLicenseManager.shared.accessValid(for: account.userID)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        HaloShortcutsRouter.workspace = store.workspace
        HaloFeedbackService.shared.start()
        HaloReviewPromptCoordinator.shared.start()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(metricKitCrashDetected),
            name: .init("HaloMetricKitCrashDetected"),
            object: nil
        )
        NSApp.setActivationPolicy(.accessory)
        NotificationCenter.default.addObserver(self, selector: #selector(openSettings), name: Notification.Name("HaloOpenSettings"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(toggle), name: Notification.Name("HaloToggle"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(presentUpgrade), name: .haloPresentUpgrade, object: nil)
        let touchpad = TouchpadNotchService.shared
        touchpad.notchIsOpen = { [weak self] in self?.engine?.touchpadNotchIsOpen ?? false }
        touchpad.toggleNotch = { [weak self] in self?.engine?.toggleTouchpadNotch() }
        touchpad.performQuickAction = { [weak self] action in
            guard let workspace = self?.store.workspace else { return "Halo is not ready." }
            if let command = action.mediaCommand {
                guard !workspace.media.busy else { return "Player is busy. Lift your finger and try again." }
                // A previous asynchronous error must not reject a newly requested action.
                workspace.media.error = nil
                if let app = workspace.media.connectedApp, !app.isEmpty {
                    workspace.media.perform(command, app: app)
                } else {
                    workspace.media.performSystem(command)
                }
                return workspace.media.error
            }
            workspace.audio.refresh()
            guard workspace.audio.canSetVolume else { return "This audio output does not support volume control." }
            workspace.audio.error = nil
            switch action {
            case .mute: workspace.audio.toggleMute()
            case .volumeDown: workspace.audio.setVolume(workspace.audio.volume - 1.0 / 16)
            case .volumeUp: workspace.audio.setVolume(workspace.audio.volume + 1.0 / 16)
            default: return "Unsupported touchpad action."
            }
            return workspace.audio.error
        }
        touchpad.start()
        configureCommercialAccessGate()

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let menuBarIcon = NSApplication.shared.applicationIconImage.copy() as? NSImage {
            menuBarIcon.size = NSSize(width: 18, height: 18)
            menuBarIcon.isTemplate = false
            status?.button?.image = menuBarIcon
            status?.button?.imageScaling = .scaleProportionallyDown
            status?.button?.toolTip = "Halo"
        }
        let menu = NSMenu()

        let toggleItem = NSMenuItem(title: "Toggle Halo", action: #selector(toggle), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let feedbackItem = NSMenuItem(title: "Send Feedback…", action: #selector(openFeedback), keyEquivalent: "")
        feedbackItem.target = self
        menu.addItem(feedbackItem)

        let reviewItem = NSMenuItem(title: "Review Halo…", action: #selector(openReviews), keyEquivalent: "")
        reviewItem.target = self
        menu.addItem(reviewItem)

        if HaloDistribution.current.supportsSparkle {
            let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
            updateItem.target = self
            menu.addItem(updateItem)
        }

        let hudRoot = NSMenuItem(title: "HUD", action: nil, keyEquivalent: "")
        let hudMenu = NSMenu(title: "HUD")
        let hudSettingsItem = NSMenuItem(title: "HUD Settings…", action: #selector(openHUDSettings), keyEquivalent: "")
        hudSettingsItem.target = self
        hudMenu.addItem(hudSettingsItem)
        hudMenu.addItem(.separator())
        let previewVolume = NSMenuItem(title: "Preview Volume HUD", action: #selector(previewVolumeHUD), keyEquivalent: "")
        previewVolume.target = self
        hudMenu.addItem(previewVolume)
        let previewBrightness = NSMenuItem(title: "Preview Screen Brightness HUD", action: #selector(previewBrightnessHUD), keyEquivalent: "")
        previewBrightness.target = self
        hudMenu.addItem(previewBrightness)
        let previewKeyboard = NSMenuItem(title: "Preview Keyboard Brightness HUD", action: #selector(previewKeyboardHUD), keyEquivalent: "")
        previewKeyboard.target = self
        hudMenu.addItem(previewKeyboard)
        hudRoot.submenu = hudMenu
        menu.addItem(hudRoot)

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Halo", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        status?.menu = menu

        if HaloFeedbackService.shared.crashedDuringPreviousExecution {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.presentPreviousCrashPromptIfNeeded()
            }
        }
    }

    private func configureCommercialAccessGate() {
        startupAccessState = .verifyingAccess
        HaloRuntimeGate.shared.setReady(false)
        featureAccess.setFullAccess(false)
        initialAccessVerificationCompleted = false

        if HaloDistribution.current.supportsAppStoreLicensing {
            // App Store entitlement remains entirely Apple-managed. Restore the optional
            // Halo account separately so features such as owned customer reviews can work
            // without coupling Firebase identity to StoreKit licensing.
            Task { @MainActor in
                await HaloAccountManager.shared.restore()
            }

            appStoreLicensing.statePublisher
                .removeDuplicates()
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    guard let self, self.initialAccessVerificationCompleted else { return }
                    self.refreshAccessState()
                }
                .store(in: &commercialBag)

            appStoreLicensing.start()

            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.appStoreLicensing.refresh()
                self.initialAccessVerificationCompleted = true
                self.refreshAccessState()
            }
            return
        }

        guard HaloDistribution.current.supportsExternalLicensing else {
            initialAccessVerificationCompleted = true
            refreshAccessState()
            return
        }

        // Ignore the managers' initial values until account + license restoration finishes.
        // After that, entitlement changes can upgrade/downgrade the running edition live.
        Publishers.CombineLatest3(
            HaloAccountManager.shared.$isSignedIn.removeDuplicates(),
            HaloAccountManager.shared.$userID.removeDuplicates(),
            HaloLicenseManager.shared.$state.removeDuplicates()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
            guard let self, self.initialAccessVerificationCompleted else { return }
            self.refreshAccessState()
        }
        .store(in: &commercialBag)

        Task { @MainActor [weak self] in
            guard let self else { return }
            await HaloAccountManager.shared.restore()
            await HaloLicenseManager.shared.restoreAndValidate()
            self.initialAccessVerificationCompleted = true
            self.refreshAccessState()
        }
    }

    private func startSurfaceEngine() {
        if let engine {
            engine.setSurfaceRuntimeEnabled(true)
            return
        }

        let activationContext = ActivationSequenceCoordinator.shared.classifyStartup()
        let manager = WindowManager(store: store, startupActivationContext: activationContext)
        manager.setSurfaceRuntimeEnabled(true)
        engine = manager

        // Give AppKit one complete main-run-loop turn after access resolution before
        // resolving NSScreen/safe-area geometry.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.engine === manager else { return }
            manager.start()
        }
    }

    private func refreshAccessState() {
        guard initialAccessVerificationCompleted else {
            transitionStartupAccess(to: .verifyingAccess)
            return
        }

        if fullEntitlementAvailable {
            transitionStartupAccess(to: .full)
        } else if featureAccess.shouldAutomaticallyStartLite {
            transitionStartupAccess(to: .lite)
        } else {
            transitionStartupAccess(to: .accessSelection)
        }
    }

    private func startLite() {
        if fullEntitlementAvailable {
            transitionStartupAccess(to: .full)
            return
        }
        featureAccess.chooseLite()
        transitionStartupAccess(to: .lite)
    }

    private func transitionStartupAccess(to nextState: StartupAccessState) {
        // Edition and runtime readiness are deliberately separate: both Lite and Full
        // can run Halo's normal surface, while premium service startup remains Full-only.
        let surfaceRuntimeReady = nextState == .lite || nextState == .full
        HaloRuntimeGate.shared.setReady(surfaceRuntimeReady)
        featureAccess.setFullAccess(nextState == .full)

        if startupAccessState == nextState {
            switch nextState {
            case .full:
                engine?.setSurfaceRuntimeEnabled(true)
                startRuntimeServices(premiumServicesEnabled: true)
            case .lite:
                engine?.setSurfaceRuntimeEnabled(true)
                startRuntimeServices(premiumServicesEnabled: false)
            case .accessSelection:
                // The existing access view observes account/licensing state directly.
                // Do not rebuild it on every entitlement publisher tick.
                break
            case .launching, .verifyingAccess:
                break
            }
            return
        }

        startupAccessState = nextState

        switch nextState {
        case .launching, .verifyingAccess:
            stopLicenseClipboardWatcher()
            stopRuntimeServices()
            engine?.stop()
            engine = nil
            dismissAccessScreen()

        case .accessSelection:
            stopRuntimeServices()
            engine?.stop()
            engine = nil
            setupWindow?.orderOut(nil)
            setupWindow = nil
            setupShownThisLaunch = false
            settings?.orderOut(nil)
            hudSettings?.orderOut(nil)
            presentAccessScreen(allowsLiteEntry: true)
            if HaloDistribution.current.supportsExternalLicensing {
                startLicenseClipboardWatcher()
            }

        case .lite:
            stopLicenseClipboardWatcher()
            dismissAccessScreen()
            startSurfaceEngine()
            startRuntimeServices(premiumServicesEnabled: false)
            presentPostAccessOnboardingIfNeeded()

        case .full:
            stopLicenseClipboardWatcher()
            dismissAccessScreen()
            startSurfaceEngine()
            startRuntimeServices(premiumServicesEnabled: true)
            presentPostAccessOnboardingIfNeeded()
        }
    }

    private func presentPostAccessOnboardingIfNeeded() {
        let defaults = UserDefaults.standard
        let setupCompleted = defaults.bool(forKey: setupCompletedKey) || defaults.bool(forKey: "onboarded")
        if setupCompleted {
            whatsNew.presentIfNeeded()
        } else {
            presentSetupIfNeeded()
        }
    }

    private func presentAccessScreen(allowsLiteEntry: Bool) {
        if accessWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 620),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.titlebarAppearsTransparent = true
            window.contentMinSize = NSSize(width: 580, height: 520)
            window.isReleasedWhenClosed = false
            accessWindow = window
        }

        accessWindow?.title = allowsLiteEntry ? "Halo" : "Halo · Upgrade to Full"
        // First-run access selection must end with an explicit choice. Upgrade windows,
        // however, are optional and should remain dismissible while Halo Lite keeps running.
        accessWindow?.standardWindowButton(.closeButton)?.isEnabled = !allowsLiteEntry
        accessWindow?.contentView = NSHostingView(
            rootView: HaloAccessView(
                allowsLiteEntry: allowsLiteEntry,
                onStartLite: { [weak self] in self?.startLite() }
            )
        )
        accessWindow?.center()
        NSApp.activate(ignoringOtherApps: true)
        accessWindow?.makeKeyAndOrderFront(nil)
    }

    private func dismissAccessScreen() {
        accessWindow?.orderOut(nil)
    }

    private func startLicenseClipboardWatcher() {
        guard HaloDistribution.current.supportsExternalLicensing,
              licenseClipboardTimer == nil else { return }

        // Start from the current change count so a key that happened to already be on the
        // clipboard before Halo became locked does not unexpectedly open the notch.
        licenseClipboardChangeCount = NSPasteboard.general.changeCount

        let timer = Timer(timeInterval: 0.30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollClipboardForLicenseKey()
            }
        }
        timer.tolerance = 0.06
        licenseClipboardTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopLicenseClipboardWatcher() {
        licenseClipboardTimer?.invalidate()
        licenseClipboardTimer = nil
        licenseClipboardChangeCount = NSPasteboard.general.changeCount
    }

    private func pollClipboardForLicenseKey() {
        guard HaloDistribution.current.supportsExternalLicensing else {
            stopLicenseClipboardWatcher()
            return
        }
        guard !fullEntitlementAvailable else {
            stopLicenseClipboardWatcher()
            return
        }

        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != licenseClipboardChangeCount else { return }
        licenseClipboardChangeCount = pasteboard.changeCount

        guard let raw = pasteboard.string(forType: .string) else { return }
        let candidate = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        guard Self.looksLikeHaloLicenseKey(candidate) else { return }

        // Preserve the existing clipboard affordance without exposing clipboard contents.
        // Licensing now lives in the access window rather than replacing the Halo surface.
        presentAccessScreen(allowsLiteEntry: startupAccessState == .accessSelection)
        NotificationCenter.default.post(
            name: .init("HaloLicenseClipboardDetected"),
            object: nil
        )
    }

    private static func looksLikeHaloLicenseKey(_ value: String) -> Bool {
        // LicenseSeat-style paid key, e.g. NYFDB-S5FFL-R4CFZ-4VH7U
        let paidPattern = #"^[A-Z0-9]{5}(?:-[A-Z0-9]{5}){3}$"#

        // Halo press key, e.g. PK_HALO_4XW2_S9TQ_64SK
        let pressPattern = #"^PK_HALO_[A-Z0-9]{4}_[A-Z0-9]{4}_[A-Z0-9]{4}$"#

        return value.range(of: paidPattern, options: .regularExpression) != nil ||
            value.range(of: pressPattern, options: .regularExpression) != nil
    }

    private func presentSetupIfNeeded() {
        guard !setupShownThisLaunch else { return }
        let completed = UserDefaults.standard.bool(forKey: setupCompletedKey)
        guard forceSetupEveryLaunch || !completed else { return }
        setupShownThisLaunch = true

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Halo"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.contentMinSize = NSSize(width: 900, height: 640)
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(rootView: HaloFirstRunSetupView(store: store) { [weak self, weak window] in
            guard let self else { return }
            UserDefaults.standard.set(true, forKey: self.setupCompletedKey)
            window?.close()
            self.setupWindow = nil
        })
        setupWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func startRuntimeServices(premiumServicesEnabled: Bool) {
        if runtimeServicesStarted {
            store.workspace.setPremiumServicesEnabled(premiumServicesEnabled)
            return
        }

        runtimeServicesStarted = true
        store.workspace.start(premiumServicesEnabled: premiumServicesEnabled)
        let hud = HaloHUDController(audio: store.workspace.audio)
        hudController = hud
        hud.start()
    }

    private func stopRuntimeServices() {
        guard runtimeServicesStarted else { return }
        runtimeServicesStarted = false
        hudController?.stop()
        hudController = nil
        store.workspace.stop()
    }

    @objc private func toggle() {
        engine?.toggleAll()
    }

    @objc private func presentUpgrade() {
        presentAccessScreen(allowsLiteEntry: false)
    }
    @objc private func metricKitCrashDetected() {
        guard HaloFeedbackService.shared.crashedDuringPreviousExecution else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.presentPreviousCrashPromptIfNeeded()
        }
    }
    @objc private func openFeedback() {
        HaloFeedbackService.shared.select(.bug)
        openSettings()
        NotificationCenter.default.post(name: .init("HaloOpenFeedback"), object: nil)
    }
    @objc private func openReviews() {
        openSettings()
        NotificationCenter.default.post(name: .init("HaloOpenReviews"), object: nil)
    }
    @objc private func checkForUpdates() {
        guard HaloDistribution.current.supportsSparkle else { return }
        updater.checkForUpdates()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func previewVolumeHUD() { postHUDPreview("volume") }
    @objc private func previewBrightnessHUD() { postHUDPreview("brightness") }
    @objc private func previewKeyboardHUD() { postHUDPreview("keyboard") }
    private func postHUDPreview(_ kind: String) {
        NotificationCenter.default.post(name: .init("HaloHUDPreview"), object: nil, userInfo: ["kind": kind])
    }

    private func presentPreviousCrashPromptIfNeeded() {
        guard HaloFeedbackService.shared.crashedDuringPreviousExecution else { return }

        let alert = NSAlert()
        alert.messageText = "Halo unexpectedly closed last time"
        alert.informativeText = "If you remember what you were doing, a short description can make the crash much easier to diagnose."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Tell Us What Happened")
        alert.addButton(withTitle: "Not Now")

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        HaloFeedbackService.shared.select(.crash)
        openSettings()
        NotificationCenter.default.post(name: .init("HaloOpenFeedback"), object: nil)
    }

    @objc func openSettings() {
        if settings == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Halo · Settings"
            window.titlebarAppearsTransparent = false
            window.contentMinSize = NSSize(width: 700, height: 560)
            window.contentView = NSHostingView(rootView: SettingsView(store: store))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              window === settings else { return }
        NotificationCenter.default.post(
            name: .init("HaloSettingsSurfacePreview"),
            object: nil,
            userInfo: ["active": false]
        )
        endDirectGeometryEditing()
    }

    private func endDirectGeometryEditing() {
        let session = SurfaceGeometryEditingSession.shared
        guard session.isEnabled else { return }

        let expanded = session.target.expanded
        let display = session.displayID.flatMap { id in
            NSScreen.screens.first(where: { WindowManager.displayID($0) == id })
        }

        session.cancelTransaction()
        session.previewSnapshot = nil
        session.isEnabled = false
        GeometryPreview.update(expanded: expanded, editing: false, display: display)
        session.displayID = nil
    }

    @objc func openHUDSettings() {
        if hudSettings == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 790), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Halo · HUD"
            window.contentMinSize = NSSize(width: 520, height: 650)
            window.contentView = NSHostingView(rootView: HaloHUDSettingsView())
            window.isReleasedWhenClosed = false
            window.center()
            hudSettings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        hudSettings?.makeKeyAndOrderFront(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        TouchpadNotchService.shared.stop()
        HaloRuntimeGate.shared.setReady(false)
        ActivationSequenceCoordinator.shared.markQuit()
        appStoreLicensing.stop()
        stopRuntimeServices()
        engine?.stop()
        engine = nil
        store.flushConfiguration()
    }
}


// MARK: - First-run setup

private enum HaloSetupPage: Int, CaseIterable {
    case welcome, method, manual, guided, displayMode, displays, review
}

private enum HaloSetupMethod: String {
    case manual, guided
}

private enum HaloSetupDisplayMode: String {
    case shared, independent
}

private enum HaloSetupUseCase: String, CaseIterable, Identifiable {
    case everyday, developer, productivity, creative, student
    var id: String { rawValue }
    var title: String {
        switch self {
        case .everyday: return "Everyday Mac"
        case .developer: return "Build & Code"
        case .productivity: return "Work & Organize"
        case .creative: return "Create & Media"
        case .student: return "Study & Focus"
        }
    }
    var detail: String {
        switch self {
        case .everyday: return "A balanced Halo for daily use."
        case .developer: return "System info, notes, files and quick tools."
        case .productivity: return "Calendar, focus tools, notes and files."
        case .creative: return "Media controls, audio, capture and files."
        case .student: return "Timers, calendar, notes and less distraction."
        }
    }
    var symbol: String {
        switch self {
        case .everyday: return "sparkles"
        case .developer: return "chevron.left.forwardslash.chevron.right"
        case .productivity: return "checkmark.circle"
        case .creative: return "wand.and.stars"
        case .student: return "graduationcap"
        }
    }
}

private enum HaloSetupPriority: String, CaseIterable, Identifiable {
    case balanced, focus, files, media, system
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var detail: String {
        switch self {
        case .balanced: return "A little of everything."
        case .focus: return "Timers, calendar and notes first."
        case .files: return "Shelf and quick-launch tools first."
        case .media: return "Music, audio and playback first."
        case .system: return "Battery and system information first."
        }
    }
    var symbol: String {
        switch self {
        case .balanced: return "circle.grid.2x2"
        case .focus: return "scope"
        case .files: return "tray.full"
        case .media: return "music.note"
        case .system: return "gauge.with.dots.needle.67percent"
        }
    }
}

private enum HaloSetupDensity: String, CaseIterable, Identifiable {
    case minimal, balanced, rich
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var detail: String {
        switch self {
        case .minimal: return "Only the essentials. Quiet and compact."
        case .balanced: return "Useful without feeling crowded."
        case .rich: return "More modules and a larger workspace."
        }
    }
    var symbol: String {
        switch self {
        case .minimal: return "rectangle.compress.vertical"
        case .balanced: return "rectangle.split.3x1"
        case .rich: return "square.grid.3x3"
        }
    }
}

private enum HaloSetupMotion: String, CaseIterable, Identifiable {
    case calm, fluid, fast
    var id: String { rawValue }
    var title: String {
        switch self {
        case .calm: return "Calm"
        case .fluid: return "Fluid"
        case .fast: return "Fast"
        }
    }
    var detail: String {
        switch self {
        case .calm: return "Subtle movement with minimal flourish."
        case .fluid: return "Smooth, polished motion — the Halo default."
        case .fast: return "Short, responsive transitions."
        }
    }
    var symbol: String {
        switch self {
        case .calm: return "leaf"
        case .fluid: return "water.waves"
        case .fast: return "bolt"
        }
    }
}

private struct HaloSetupDisplayDraft: Identifiable {
    let id: String
    let name: String
    let isNotched: Bool
    let isMain: Bool
    var enabled: Bool
    var theme: Theme
    var layout: WorkspaceLayout
}

@MainActor
private struct HaloFirstRunSetupView: View {
    @ObservedObject var store: AppStore
    let onComplete: () -> Void

    @State private var page: HaloSetupPage = .welcome
    @State private var method: HaloSetupMethod?
    @State private var displayMode: HaloSetupDisplayMode?
    @State private var guidedQuestion = 0
    @State private var useCase: HaloSetupUseCase = .everyday
    @State private var priority: HaloSetupPriority = .balanced
    @State private var density: HaloSetupDensity = .balanced
    @State private var motion: HaloSetupMotion = .fluid
    @State private var manualHover: Bool
    @State private var displayDrafts: [HaloSetupDisplayDraft]
    @State private var selectedDisplay = 0
    @State private var generatedProfile: Profile?
    @State private var didFinish = false

    private let initialTheme: Theme
    private let initialLayout: WorkspaceLayout
    private let initialDisplays: [DisplayOverride]
    private let initialHover: Bool
    private let initialAllDisplays: Bool

    private let moduleChoices: [ModuleID] = [.clock, .timer, .shelf, .media, .audio, .calendar, .notes, .system, .launcher, .capture]
    private let surfaceChoices: [SurfaceStyle] = [.notch, .pill, .island, .shelf, .menuBar, .simulated]

    init(store: AppStore, onComplete: @escaping () -> Void) {
        self.store = store
        self.onComplete = onComplete
        initialTheme = store.configuration.theme
        initialLayout = store.workspace.settings.layout
        initialDisplays = store.workspace.settings.displays
        initialHover = store.configuration.hoverToExpand
        initialAllDisplays = store.configuration.allDisplays
        _manualHover = State(initialValue: store.configuration.hoverToExpand)

        let screens = NSScreen.screens
        let mainID = (NSScreen.main ?? screens.first).map(WindowManager.displayID)
        let drafts = screens.map { screen -> HaloSetupDisplayDraft in
            let id = WindowManager.displayID(screen)
            let saved = store.workspace.settings.displays.first { $0.id == id }
            let linkedProfile = saved?.profileID.flatMap { profileID in
                store.workspace.settings.profiles.first { $0.id == profileID }
            }
            var theme = linkedProfile?.theme ?? saved?.theme ?? store.configuration.theme
            if saved == nil, screen.safeAreaInsets.top <= 0, theme.style == .notch { theme.style = .pill }
            return HaloSetupDisplayDraft(
                id: id,
                name: screen.localizedName,
                isNotched: screen.safeAreaInsets.top > 0,
                isMain: id == mainID,
                enabled: saved?.enabled ?? true,
                theme: theme,
                layout: linkedProfile?.layout ?? saved?.layout ?? store.workspace.settings.layout
            )
        }.sorted { lhs, rhs in
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        _displayDrafts = State(initialValue: drafts)
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.025, green: 0.03, blue: 0.06), Color(red: 0.08, green: 0.045, blue: 0.15), Color(red: 0.025, green: 0.07, blue: 0.12)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            Circle()
                .fill(Color.purple.opacity(0.18))
                .frame(width: 420, height: 420)
                .blur(radius: 90)
                .offset(x: -360, y: -260)
            Circle()
                .fill(Color.cyan.opacity(0.12))
                .frame(width: 360, height: 360)
                .blur(radius: 100)
                .offset(x: 390, y: 260)

            VStack(spacing: 0) {
                setupHeader
                Divider().opacity(0.15)
                pageContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider().opacity(0.15)
                navigationBar
            }
        }
        .foregroundStyle(.white)
        .frame(minWidth: 900, minHeight: 640)
        .onDisappear {
            if !didFinish { restoreInitialState() }
        }
    }

    private var setupHeader: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 38, height: 38)
                .shadow(color: .black.opacity(0.35), radius: 12, y: 5)

            VStack(alignment: .leading, spacing: 1) {
                Text("Halo Setup")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Text("Make the notch yours")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.52))
            }

            Spacer()

            Text("DEVELOPMENT · SHOWN EVERY LAUNCH")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(0.7)
                .foregroundStyle(.white.opacity(0.62))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.07), in: Capsule())

            HStack(spacing: 5) {
                ForEach(0..<5, id: \.self) { index in
                    Capsule()
                        .fill(index <= progressIndex ? Color.white.opacity(0.9) : Color.white.opacity(0.15))
                        .frame(width: index == progressIndex ? 22 : 7, height: 7)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 16)
    }

    private var progressIndex: Int {
        switch page {
        case .welcome: return 0
        case .method: return 1
        case .manual, .guided: return 2
        case .displayMode, .displays: return 3
        case .review: return 4
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .welcome: welcomePage
        case .method: methodPage
        case .manual: manualPage
        case .guided: guidedPage
        case .displayMode: displayModePage
        case .displays: guidedDisplaysPage
        case .review: reviewPage
        }
    }

    private var welcomePage: some View {
        HStack(spacing: 46) {
            VStack(alignment: .leading, spacing: 18) {
                Text("Your notch can do\nso much more.")
                    .font(.system(size: 46, weight: .bold, design: .rounded))
                    .tracking(-1.2)
                Text("Halo turns the space around your Mac’s camera into a living, contextual surface — files, focus tools, media, system status, HUDs and more, right where your eyes already are.")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(.white.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 470, alignment: .leading)

                HStack(spacing: 10) {
                    Label("Hover or click to open", systemImage: "cursorarrow.rays")
                    Label("Profiles adapt to you", systemImage: "slider.horizontal.3")
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 12) {
                featureCard("One surface. Many jobs.", "Drop files, control music, run timers, glance at your Mac, launch tools and surface live activity.", "rectangle.3.group")
                featureCard("Context, not clutter.", "Halo can change what it shows based on what you are doing instead of filling your screen all the time.", "sparkles.rectangle.stack")
                featureCard("Built around your Mac.", "Shape, size, modules, motion and each connected display can be tuned independently.", "macbook.and.iphone")
            }
            .frame(width: 360)
        }
        .padding(.horizontal, 54)
        .padding(.vertical, 42)
    }

    private func featureCard(_ title: String, _ detail: String, _ symbol: String) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 38, height: 38)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var methodPage: some View {
        VStack(spacing: 26) {
            VStack(spacing: 7) {
                Text("How do you want to set up Halo?")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                Text("You can change absolutely everything later in Settings.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.58))
            }

            HStack(spacing: 18) {
                methodCard(
                    .manual,
                    title: "I’ll tune it myself",
                    detail: "Choose the basics now — surface style, size, modules, hover behavior and each display.",
                    symbol: "slider.horizontal.3",
                    badge: "Hands-on"
                )
                methodCard(
                    .guided,
                    title: "Build my Halo",
                    detail: "Answer four quick questions and Halo will create a profile around how you use your Mac.",
                    symbol: "wand.and.stars",
                    badge: "Recommended"
                )
            }
            .frame(maxWidth: 820)
        }
        .padding(46)
    }

    private func methodCard(_ value: HaloSetupMethod, title: String, detail: String, symbol: String, badge: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { method = value }
        } label: {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Image(systemName: symbol)
                        .font(.system(size: 28, weight: .semibold))
                    Spacer()
                    Text(badge.uppercased())
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(0.6)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
                Spacer()
                Text(title)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(value == .manual ? "Customize the essentials" : "4 questions · about a minute")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    Image(systemName: method == value ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17, weight: .semibold))
                }
            }
            .padding(22)
            .frame(width: 380, height: 255, alignment: .leading)
            .background(method == value ? Color.white.opacity(0.12) : Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(method == value ? Color.white.opacity(0.42) : Color.white.opacity(0.08), lineWidth: method == value ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }

    private var displayModePage: some View {
        VStack(spacing: 26) {
            VStack(spacing: 7) {
                Text("How should your displays work together?")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                Text("Your main display is always the global Halo. Secondary displays can mirror it or become their own profiles.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.58))
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 18) {
                displayModeCard(
                    .shared,
                    title: "Same profile everywhere",
                    detail: "One global Halo across every display. Change the global profile later and every display follows automatically.",
                    symbol: "rectangle.on.rectangle",
                    badge: "Simple"
                )
                displayModeCard(
                    .independent,
                    title: "Customize secondary displays",
                    detail: "The main display keeps the global profile. Every secondary display gets its own saved profile and can look or behave differently.",
                    symbol: "display.2",
                    badge: "Independent"
                )
            }
            .frame(maxWidth: 820)
        }
        .padding(46)
    }

    private func displayModeCard(_ value: HaloSetupDisplayMode, title: String, detail: String, symbol: String, badge: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                displayMode = value
                prepareDisplayMode()
            }
        } label: {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Image(systemName: symbol).font(.system(size: 28, weight: .semibold))
                    Spacer()
                    Text(badge.uppercased())
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .tracking(0.6)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
                Spacer()
                Text(title).font(.system(size: 21, weight: .bold, design: .rounded))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(value == .shared ? "Global profile on all displays" : "Global main · own secondary profiles")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    Image(systemName: displayMode == value ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17, weight: .semibold))
                }
            }
            .padding(22)
            .frame(width: 380, height: 255, alignment: .leading)
            .background(displayMode == value ? Color.white.opacity(0.12) : Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(displayMode == value ? Color.white.opacity(0.42) : Color.white.opacity(0.08), lineWidth: displayMode == value ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }

    private var manualPage: some View {
        VStack(spacing: 18) {
            pageHeading(
                displayMode == .independent ? "Tune each Halo" : "Tune your global Halo",
                displayMode == .independent
                    ? "The main display edits the global profile. Secondary displays are independent and update live as you change them."
                    : "These changes are live and every connected display follows the same global profile."
            )
            if displayMode == .independent { displaySelector }
            if displayDrafts.indices.contains(activeDisplayIndex) {
                manualEditor(index: activeDisplayIndex)
            }
        }
        .padding(.horizontal, 38)
        .padding(.vertical, 24)
    }

    private var displaySelector: some View {
        HStack(spacing: 8) {
            ForEach(displayDrafts.indices, id: \.self) { index in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { selectedDisplay = index }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: displayDrafts[index].isNotched ? "laptopcomputer" : "display")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(displayDrafts[index].name)
                            Text(displayDrafts[index].isMain ? "Global profile" : "Own profile")
                                .font(.system(size: 8, weight: .medium))
                                .foregroundStyle(.white.opacity(0.48))
                        }
                        if !displayDrafts[index].enabled { Image(systemName: "minus.circle.fill").opacity(0.55) }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(selectedDisplay == index ? Color.white.opacity(0.16) : Color.white.opacity(0.055), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(selectedDisplay == index ? 0.28 : 0.07), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func manualEditor(index: Int) -> some View {
        HStack(alignment: .top, spacing: 18) {
            setupPanel {
                VStack(alignment: .leading, spacing: 15) {
                    sectionLabel("Surface", "rectangle.roundedtop")
                    if displayDrafts[index].isMain {
                        Label(displayMode == .shared ? "Global profile · shared across all displays" : "Main display · global profile", systemImage: "globe")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.62))
                    } else {
                        Toggle("Use Halo on this display", isOn: displayBinding(index, \.enabled))
                    }
                    Picker("Style", selection: themeBinding(index, \.style)) {
                        ForEach(surfaceChoices) { style in Text(style.rawValue).tag(style) }
                    }
                    Slider(value: themeBinding(index, \.width), in: 340...640, step: 10) {
                        Text("Open width")
                    }
                    Slider(value: appearanceBinding(index, \.expandedHeight), in: 280...720, step: 10) {
                        Text("Open height")
                    }
                    Toggle("Expand when I hover", isOn: liveHoverBinding)
                }
            }
            .frame(width: 330)

            setupPanel {
                VStack(alignment: .leading, spacing: 14) {
                    sectionLabel("What lives in Halo", "square.grid.2x2")
                    Text("Pick the modules you want available when Halo opens on this display.")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.52))
                    moduleGrid(index: index)
                }
            }
        }
    }

    private func moduleGrid(index: Int) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 8)], spacing: 8) {
            ForEach(moduleChoices, id: \.self) { module in
                let enabled = displayDrafts[index].layout.enabled.contains(module)
                Button {
                    if enabled { displayDrafts[index].layout.enabled.remove(module) }
                    else { displayDrafts[index].layout.enabled.insert(module) }
                    applyLivePreview()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: module.symbol)
                        Text(module.title)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 9)
                    .background(enabled ? Color.white.opacity(0.15) : Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(enabled ? 0.24 : 0.06), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var guidedPage: some View {
        VStack(spacing: 24) {
            VStack(spacing: 5) {
                Text("Question \(guidedQuestion + 1) of 4")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.48))
                Text(guidedQuestionTitle)
                    .font(.system(size: 29, weight: .bold, design: .rounded))
                Text(guidedQuestionDetail)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.56))
            }

            guidedChoices
                .frame(maxWidth: 820)
        }
        .padding(.horizontal, 44)
        .padding(.vertical, 34)
    }

    private var guidedQuestionTitle: String {
        switch guidedQuestion {
        case 0: return "What do you mostly do on this Mac?"
        case 1: return "What should Halo keep closest?"
        case 2: return "How much information feels right?"
        default: return "How should Halo feel?"
        }
    }

    private var guidedQuestionDetail: String {
        switch guidedQuestion {
        case 0: return "This gives us the foundation for your first profile."
        case 1: return "We’ll prioritize these modules and interactions."
        case 2: return "This controls the workspace size and how many tools are enabled."
        default: return "This tunes the animation and responsiveness preset."
        }
    }

    @ViewBuilder
    private var guidedChoices: some View {
        if guidedQuestion == 0 {
            choiceGrid {
                ForEach(HaloSetupUseCase.allCases) { option in
                    guidedChoice(option.title, option.detail, option.symbol, selected: useCase == option) { useCase = option; refreshGuidedPreview() }
                }
            }
        } else if guidedQuestion == 1 {
            choiceGrid {
                ForEach(HaloSetupPriority.allCases) { option in
                    guidedChoice(option.title, option.detail, option.symbol, selected: priority == option) { priority = option; refreshGuidedPreview() }
                }
            }
        } else if guidedQuestion == 2 {
            choiceGrid {
                ForEach(HaloSetupDensity.allCases) { option in
                    guidedChoice(option.title, option.detail, option.symbol, selected: density == option) { density = option; refreshGuidedPreview() }
                }
            }
        } else {
            choiceGrid {
                ForEach(HaloSetupMotion.allCases) { option in
                    guidedChoice(option.title, option.detail, option.symbol, selected: motion == option) { motion = option; refreshGuidedPreview() }
                }
            }
        }
    }

    private func choiceGrid<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 235), spacing: 12)], spacing: 12) { content() }
    }

    private func guidedChoice(_ title: String, _ detail: String, _ symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 35, height: 35)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(title).font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(.white.opacity(selected ? 0.95 : 0.28))
                    }
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.52))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .background(selected ? Color.white.opacity(0.14) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 17).stroke(Color.white.opacity(selected ? 0.30 : 0.07), lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }

    private var guidedDisplaysPage: some View {
        VStack(spacing: 18) {
            pageHeading(
                displayMode == .independent ? "Fine-tune each display" : "Fine-tune the shared profile",
                displayMode == .independent
                    ? "Your main display stays global. Secondary display profiles can now diverge, and every change previews live."
                    : "Every connected display follows this same global profile. Changes preview immediately."
            )
            if displayMode == .independent { displaySelector }
            if displayDrafts.indices.contains(activeDisplayIndex) {
                let index = activeDisplayIndex
                setupPanel {
                    VStack(alignment: .leading, spacing: 16) {
                        if displayDrafts[index].isMain {
                            Label(displayMode == .shared ? "Global profile · all displays" : "Main display · global profile", systemImage: "globe")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.62))
                        } else {
                            Toggle("Use Halo on \(displayDrafts[index].name)", isOn: displayBinding(index, \.enabled))
                        }
                        Picker("Surface", selection: themeBinding(index, \.style)) {
                            ForEach(surfaceChoices) { style in Text(style.rawValue).tag(style) }
                        }
                        Slider(value: themeBinding(index, \.width), in: 340...640, step: 10) { Text("Open width") }
                        Slider(value: appearanceBinding(index, \.expandedHeight), in: 280...720, step: 10) { Text("Open height") }
                        HStack(spacing: 8) {
                            Image(systemName: displayDrafts[index].isNotched ? "camera.metering.center.weighted" : "display")
                            Text(displayDrafts[index].isNotched ? "Halo detected a physical notch on this display." : "This display has no physical notch; choose the surface that feels best here.")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                    }
                }
                .frame(maxWidth: 650)
            }
        }
        .padding(.horizontal, 42)
        .padding(.vertical, 26)
    }

    private var reviewPage: some View {
        VStack(spacing: 22) {
            pageHeading("Your Halo is ready", "This is only the starting point. Every choice here remains editable later.")

            HStack(spacing: 14) {
                reviewCard("Setup", method == .guided ? "Personalized profile" : "Manual essentials", method == .guided ? "wand.and.stars" : "slider.horizontal.3")
                reviewCard("Displays", displayMode == .independent ? "Independent profiles" : "Shared global profile", "display.2")
                reviewCard("Interaction", manualHover ? "Hover to expand" : "Click to expand", "cursorarrow.rays")
            }
            .frame(maxWidth: 760)

            if let primary = displayDrafts.first(where: { $0.enabled }) {
                setupPanel {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(method == .guided ? (generatedProfile?.name ?? "My Halo") : "My Halo")
                                .font(.system(size: 17, weight: .bold, design: .rounded))
                            Spacer()
                            Text(primary.theme.style.rawValue)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                        Text(primary.layout.enabled.map(\.title).sorted().joined(separator: " · "))
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.56))
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Tip: Profiles can later switch automatically by app, time, battery state or display count.")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.42))
                    }
                }
                .frame(maxWidth: 760)
            }
        }
        .padding(42)
    }

    private func reviewCard(_ title: String, _ value: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.48))
            Text(value).font(.system(size: 13, weight: .bold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.07), lineWidth: 1))
    }

    private func pageHeading(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 27, weight: .bold, design: .rounded))
            Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).multilineTextAlignment(.center)
        }
    }

    private func sectionLabel(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 12, weight: .bold, design: .rounded))
    }

    private func setupPanel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.white.opacity(0.075), lineWidth: 1))
    }

    private var navigationBar: some View {
        HStack(spacing: 12) {
            if page != .welcome {
                Button("Back", action: goBack)
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.horizontal, 14).padding(.vertical, 9)
            }

            Spacer()

            if !hasEnabledDisplay && (page == .manual || page == .displays || page == .review) {
                Label("Enable at least one display", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange.opacity(0.9))
            }

            Button(action: advance) {
                HStack(spacing: 7) {
                    Text(nextTitle)
                    Image(systemName: page == .review ? "checkmark" : "arrow.right")
                }
                .font(.system(size: 12, weight: .bold))
                .padding(.horizontal, 17).padding(.vertical, 10)
                .background(Color.white, in: Capsule())
                .foregroundStyle(.black)
            }
            .buttonStyle(.plain)
            .disabled(!canAdvance)
            .opacity(canAdvance ? 1 : 0.35)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
    }

    private var nextTitle: String {
        if page == .review { return "Finish setup" }
        if page == .guided && guidedQuestion < 3 { return "Next question" }
        return "Continue"
    }

    private var hasEnabledDisplay: Bool { displayDrafts.contains(where: { $0.enabled }) }

    private var canAdvance: Bool {
        switch page {
        case .method: return method != nil
        case .displayMode: return displayMode != nil
        case .manual, .displays, .review: return hasEnabledDisplay
        default: return true
        }
    }

    private func advance() {
        withAnimation(.easeInOut(duration: 0.2)) {
            switch page {
            case .welcome:
                page = .method
            case .method:
                if method == .guided {
                    refreshGuidedPreview()
                    page = .guided
                } else if displayDrafts.count > 1 {
                    page = .displayMode
                } else {
                    displayMode = .shared
                    prepareDisplayMode()
                    page = .manual
                }
            case .manual:
                generatedProfile = nil
                page = .review
            case .guided:
                if guidedQuestion < 3 {
                    guidedQuestion += 1
                } else {
                    buildGuidedDrafts()
                    if displayDrafts.count > 1 { page = .displayMode }
                    else { displayMode = .shared; prepareDisplayMode(); page = .displays }
                }
            case .displayMode:
                prepareDisplayMode()
                page = method == .guided ? .displays : .manual
            case .displays:
                page = .review
            case .review:
                commitSetup()
            }
        }
    }

    private func goBack() {
        withAnimation(.easeInOut(duration: 0.2)) {
            switch page {
            case .welcome: break
            case .method: page = .welcome
            case .manual: page = displayDrafts.count > 1 ? .displayMode : .method
            case .guided:
                if guidedQuestion > 0 { guidedQuestion -= 1 }
                else { page = .method }
            case .displayMode:
                if method == .guided { guidedQuestion = 3; page = .guided }
                else { page = .method }
            case .displays:
                if displayDrafts.count > 1 { page = .displayMode }
                else { guidedQuestion = 3; page = .guided }
            case .review:
                page = method == .guided ? .displays : .manual
            }
        }
    }

    private func buildGuidedDrafts() {
        refreshGuidedPreview()
        if displayMode == .independent { prepareDisplayMode() }
    }

    private func refreshGuidedPreview() {
        let profile = makeGuidedProfile()
        generatedProfile = profile
        manualHover = true
        guard displayDrafts.indices.contains(mainDraftIndex) else { return }
        displayDrafts[mainDraftIndex].layout = profile.layout
        displayDrafts[mainDraftIndex].theme = profile.theme
        if displayMode != .independent {
            for index in displayDrafts.indices where index != mainDraftIndex {
                displayDrafts[index].layout = profile.layout
                displayDrafts[index].theme = profile.theme
            }
        }
        applyLivePreview()
    }

    private func prepareDisplayMode() {
        guard let displayMode, displayDrafts.indices.contains(mainDraftIndex) else { return }
        let globalTheme = displayDrafts[mainDraftIndex].theme
        let globalLayout = displayDrafts[mainDraftIndex].layout
        for index in displayDrafts.indices where index != mainDraftIndex {
            displayDrafts[index].enabled = true
            displayDrafts[index].theme = globalTheme
            displayDrafts[index].layout = globalLayout
            if displayMode == .independent, !displayDrafts[index].isNotched, displayDrafts[index].theme.style == .notch {
                displayDrafts[index].theme.style = .pill
            }
        }
        selectedDisplay = mainDraftIndex
        applyLivePreview()
    }

    private func makeGuidedProfile() -> Profile {
        var base: [ModuleID]
        switch useCase {
        case .everyday: base = [.clock, .timer, .shelf, .system, .launcher]
        case .developer: base = [.timer, .shelf, .system, .notes, .capture, .launcher]
        case .productivity: base = [.clock, .timer, .calendar, .notes, .shelf, .activities]
        case .creative: base = [.media, .audio, .shelf, .capture, .system]
        case .student: base = [.clock, .timer, .calendar, .notes, .shelf]
        }

        let priorityModules: [ModuleID]
        switch priority {
        case .balanced: priorityModules = [.clock, .timer, .shelf, .system, .launcher]
        case .focus: priorityModules = [.timer, .calendar, .notes]
        case .files: priorityModules = [.shelf, .launcher, .notes]
        case .media: priorityModules = [.media, .audio]
        case .system: priorityModules = [.system, .activities]
        }

        var ordered: [ModuleID] = []
        for module in priorityModules + base where !ordered.contains(module) { ordered.append(module) }
        if density == .rich {
            for module in [ModuleID.clock, .timer, .shelf, .media, .audio, .calendar, .notes, .system, .launcher, .capture, .activities] where !ordered.contains(module) {
                ordered.append(module)
            }
        }

        let count: Int
        switch density { case .minimal: count = 3; case .balanced: count = 6; case .rich: count = 10 }
        let enabled = Set(ordered.prefix(count))

        var layout = WorkspaceLayout()
        layout.enabled = enabled
        layout.order = ordered + ModuleID.allCases.filter { !ordered.contains($0) }

        switch density {
        case .minimal:
            layout.appearance.expandedHeight = 360
            layout.appearance.spacing = 8
        case .balanced:
            layout.appearance.expandedHeight = 500
            layout.appearance.spacing = 12
        case .rich:
            layout.appearance.expandedHeight = 620
            layout.appearance.spacing = 14
        }

        switch motion {
        case .calm: layout.appearance.animation = .minimal
        case .fluid: layout.appearance.animation = .smooth
        case .fast: layout.appearance.animation = .snappy
        }

        if enabled.contains(.media) || priority == .media || useCase == .creative {
            var music = ContextMusicOptions()
            music.enabled = true
            music.showVisualizer = density == .rich
            music.layoutMode = density == .minimal ? .compact : .hero
            layout.contextMusic = music
        }

        var theme = Theme()
        theme.name = "Halo Setup"
        theme.width = density == .minimal ? 380 : (density == .balanced ? 440 : 520)
        theme.cornerRadius = density == .minimal ? 20 : 24
        theme.opacity = 0.95
        theme.animations = true
        theme.style = .notch

        var profile = Profile(name: profileName, theme: theme, layout: layout)
        profile.description = "Halo Setup Profile"
        profile.icon = useCase.symbol
        return profile
    }

    private var profileName: String {
        switch useCase {
        case .everyday: return "My Halo"
        case .developer: return "Developer Halo"
        case .productivity: return "Productivity Halo"
        case .creative: return "Creative Halo"
        case .student: return "Study Halo"
        }
    }

    private var mainDraftIndex: Int {
        displayDrafts.firstIndex(where: { $0.isMain }) ?? 0
    }

    private var activeDisplayIndex: Int {
        displayMode == .independent ? selectedDisplay : mainDraftIndex
    }

    private var liveHoverBinding: Binding<Bool> {
        Binding(get: { manualHover }, set: { value in
            manualHover = value
            applyLivePreview()
        })
    }

    private func applyLivePreview() {
        guard displayDrafts.indices.contains(mainDraftIndex) else { return }
        let main = displayDrafts[mainDraftIndex]
        store.configuration.hoverToExpand = manualHover
        store.configuration.allDisplays = displayDrafts.count > 1
        store.configuration.theme = main.theme
        store.workspace.settings.layout = main.layout

        let currentIDs = Set(displayDrafts.map(\.id))
        let preserved = initialDisplays.filter { !currentIDs.contains($0.id) }
        if displayMode == .independent {
            var overrides = displayDrafts.filter { !$0.isMain }.map { draft in
                DisplayOverride(id: draft.id, enabled: draft.enabled, theme: draft.theme, layout: draft.layout, profileID: nil)
            }
            if !main.enabled {
                overrides.append(DisplayOverride(id: main.id, enabled: false, theme: main.theme, layout: nil, profileID: nil))
            }
            store.workspace.settings.displays = preserved + overrides
        } else {
            store.workspace.settings.displays = preserved
        }
    }

    private func restoreInitialState() {
        store.configuration.hoverToExpand = initialHover
        store.configuration.allDisplays = initialAllDisplays
        store.configuration.theme = initialTheme
        store.workspace.settings.layout = initialLayout
        store.workspace.settings.displays = initialDisplays
    }

    private func upsertOnboardingProfile(_ value: Profile, marker: String) -> UUID {
        var profile = value
        profile.description = marker
        if let index = store.workspace.settings.profiles.firstIndex(where: { $0.description == marker }) {
            profile.id = store.workspace.settings.profiles[index].id
            store.workspace.settings.profiles[index] = profile
            return profile.id
        }
        store.workspace.settings.profiles.append(profile)
        return profile.id
    }

    private func commitSetup() {
        guard displayDrafts.indices.contains(mainDraftIndex) else { return }
        let main = displayDrafts[mainDraftIndex]
        applyLivePreview()

        var globalProfile: Profile
        if method == .guided {
            globalProfile = generatedProfile ?? makeGuidedProfile()
            globalProfile.theme = main.theme
            globalProfile.layout = main.layout
        } else {
            globalProfile = Profile(name: "My Halo", theme: main.theme, layout: main.layout)
            globalProfile.icon = "slider.horizontal.3"
        }
        _ = upsertOnboardingProfile(globalProfile, marker: "Halo Setup Profile")

        let currentIDs = Set(displayDrafts.map(\.id))
        let preserved = initialDisplays.filter { !currentIDs.contains($0.id) }
        if displayMode == .independent {
            var overrides: [DisplayOverride] = []
            for draft in displayDrafts where !draft.isMain {
                var profile = Profile(name: "\(draft.name) Halo", theme: draft.theme, layout: draft.layout)
                profile.icon = draft.isNotched ? "laptopcomputer" : "display"
                let marker = "Halo Display Profile:\(draft.id)"
                let profileID = upsertOnboardingProfile(profile, marker: marker)
                overrides.append(DisplayOverride(id: draft.id, enabled: draft.enabled, theme: draft.theme, layout: nil, profileID: profileID))
            }
            if !main.enabled {
                overrides.append(DisplayOverride(id: main.id, enabled: false, theme: main.theme, layout: nil, profileID: nil))
            }
            store.workspace.settings.displays = preserved + overrides
        } else {
            store.workspace.settings.displays = preserved
        }

        didFinish = true
        store.flushConfiguration()
        onComplete()
    }

    private func displayBinding<T>(_ index: Int, _ keyPath: WritableKeyPath<HaloSetupDisplayDraft, T>) -> Binding<T> {
        Binding(
            get: { displayDrafts[index][keyPath: keyPath] },
            set: { value in
                displayDrafts[index][keyPath: keyPath] = value
                applyLivePreview()
            }
        )
    }

    private func themeBinding<T>(_ index: Int, _ keyPath: WritableKeyPath<Theme, T>) -> Binding<T> {
        Binding(
            get: { displayDrafts[index].theme[keyPath: keyPath] },
            set: { value in
                displayDrafts[index].theme[keyPath: keyPath] = value
                if displayMode == .shared, index == mainDraftIndex {
                    for other in displayDrafts.indices where other != mainDraftIndex { displayDrafts[other].theme[keyPath: keyPath] = value }
                }
                applyLivePreview()
            }
        )
    }

    private func appearanceBinding<T>(_ index: Int, _ keyPath: WritableKeyPath<Appearance, T>) -> Binding<T> {
        Binding(
            get: { displayDrafts[index].layout.appearance[keyPath: keyPath] },
            set: { value in
                displayDrafts[index].layout.appearance[keyPath: keyPath] = value
                if displayMode == .shared, index == mainDraftIndex {
                    for other in displayDrafts.indices where other != mainDraftIndex { displayDrafts[other].layout.appearance[keyPath: keyPath] = value }
                }
                applyLivePreview()
            }
        )
    }
}


enum HaloHUDKeys {
    static let enabled = "HaloHUDEnabled"
    static let replaceVolume = "HaloHUDReplaceVolume"
    static let replaceBrightness = "HaloHUDReplaceBrightness"
    static let replaceKeyboardBrightness = "HaloHUDReplaceKeyboardBrightness"
    static let volumeHUD = "HaloHUDVolumeEnabled"
    static let muteHUD = "HaloHUDMuteEnabled"
    static let brightnessHUD = "HaloHUDBrightnessEnabled"
    static let keyboardBrightnessHUD = "HaloHUDKeyboardBrightnessEnabled"
    static let layout = "HaloHUDLayout"
    static let position = "HaloHUDPosition"
    static let progress = "HaloHUDProgressStyle"
    static let background = "HaloHUDBackgroundStyle"
    static let width = "HaloHUDWidth"
    static let height = "HaloHUDHeight"
    static let padding = "HaloHUDPadding"
    static let corner = "HaloHUDCornerRadius"
    static let iconSize = "HaloHUDIconSize"
    static let valueSize = "HaloHUDValueSize"
    static let opacity = "HaloHUDBackgroundOpacity"
    static let accentHue = "HaloHUDAccentHue"
    static let saturation = "HaloHUDAccentSaturation"
    static let brightness = "HaloHUDAccentBrightness"
    static let dynamicAccent = "HaloHUDDynamicAccent"
    static let showIcon = "HaloHUDShowIcon"
    static let showLabel = "HaloHUDShowLabel"
    static let showValue = "HaloHUDShowValue"
    static let showProgress = "HaloHUDShowProgress"
    static let segments = "HaloHUDSegments"
    static let timeout = "HaloHUDTimeout"
    static let shadow = "HaloHUDShadow"
    static let offsetX = "HaloHUDOffsetX"
    static let offsetY = "HaloHUDOffsetY"
    static let volumeStep = "HaloHUDVolumeStep"
    static let brightnessStep = "HaloHUDBrightnessStep"
    static let keyboardStep = "HaloHUDKeyboardBrightnessStep"
}

private enum HaloHUDKind { case volume, mute, brightness, keyboardBrightness }

@MainActor
private final class HaloHUDState: ObservableObject {
    @Published var kind: HaloHUDKind = .volume
    @Published var value = 0.5
    @Published var label = "Volume"
    @Published var symbol = "speaker.wave.2.fill"
    @Published var sequence = 0
}

private final class HaloDisplayBrightnessService {
    private let parameter = kIODisplayBrightnessKey as CFString

    func current() -> Double? {
        withService { service in
            var value: Float = 0
            guard IODisplayGetFloatParameter(service, 0, parameter, &value) == kIOReturnSuccess else { return nil }
            return Double(min(1, max(0, value)))
        }
    }

    @discardableResult func set(_ value: Double) -> Bool {
        let target = Float(min(1, max(0, value)))
        return withService { service in
            IODisplaySetFloatParameter(service, 0, parameter, target) == kIOReturnSuccess
        } ?? false
    }

    func canSet() -> Bool {
        guard let value = current() else { return false }
        return set(value)
    }

    private func withService<T>(_ body: (io_service_t) -> T?) -> T? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IODisplayConnect"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            if let value = body(service) {
                IOObjectRelease(service)
                return value
            }
            IOObjectRelease(service)
        }
        return nil
    }
}

private final class HaloKeyboardBrightnessService {
    private let classes = ["AppleHIDKeyboardEventDriverV2", "AppleHIDKeyboardEventDriver", "AppleUserHIDEventDriver"]
    private let keys = ["KeyboardBacklightBrightness", "KeyboardBacklightLevel"]

    func current() -> Double? {
        for className in classes {
            if let value = withEntries(className: className, body: { entry in self.read(entry: entry) }) { return value }
        }
        return nil
    }

    @discardableResult func set(_ value: Double) -> Bool {
        let target = min(1, max(0, value))
        for className in classes {
            if withEntries(className: className, body: { entry in self.write(entry: entry, normalized: target) ? true : nil }) == true { return true }
        }
        return false
    }

    func canSet() -> Bool {
        guard let value = current() else { return false }
        return set(value)
    }

    private func read(entry: io_service_t) -> Double? {
        for keyName in keys {
            let key = keyName as CFString
            if let value = IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key, kCFAllocatorDefault,
                                                            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)),
               let number = value as? NSNumber {
                let raw = number.doubleValue
                if raw <= 1.0001 { return min(1, max(0, raw)) }
                if raw <= 255 { return min(1, max(0, raw / 255.0)) }
                return min(1, max(0, raw / 4095.0))
            }
        }
        return nil
    }

    private func write(entry: io_service_t, normalized: Double) -> Bool {
        for keyName in keys {
            let key = keyName as CFString
            guard let value = IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key, kCFAllocatorDefault,
                                                               IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)),
                  let existing = value as? NSNumber else { continue }
            let raw = existing.doubleValue
            let scale: Double = raw <= 1.0001 ? 1 : (raw <= 255 ? 255 : 4095)
            let valueToWrite: NSNumber = scale == 1 ? NSNumber(value: normalized) : NSNumber(value: Int((normalized * scale).rounded()))
            if IORegistryEntrySetCFProperty(entry, key, valueToWrite) == KERN_SUCCESS { return true }
        }
        return false
    }

    private func withEntries<T>(className: String, body: (io_service_t) -> T?) -> T? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            if let result = body(entry) {
                IOObjectRelease(entry)
                return result
            }
            IOObjectRelease(entry)
        }
        return nil
    }
}

@MainActor
private final class HaloHUDController {
    private let audio: AudioService
    private let displayBrightness = HaloDisplayBrightnessService()
    private let keyboardBrightness = HaloKeyboardBrightnessService()
    private let model = HaloHUDState()
    private var panel: NSPanel?
    private var eventTap: CFMachPort?
    private var eventSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var defaultsObserver: NSObjectProtocol?
    private var previewObserver: NSObjectProtocol?
    private var hideWork: DispatchWorkItem?
    private var lastNonZeroVolume: Float32 = 0.5
    private var lastDisplayBrightness = 0.5
    private var lastKeyboardBrightness = 0.5
    private var activeReplacementKeys = Set<Int>()

    init(audio: AudioService) { self.audio = audio }

    func start() {
        registerDefaults()
        createPanel()
        configureInput()
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.configureInput() }
        }
        previewObserver = NotificationCenter.default.addObserver(forName: .init("HaloHUDPreview"), object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self else { return }
                switch note.userInfo?["kind"] as? String {
                case "brightness": self.show(kind: .brightness, value: 0.68, label: "Screen Brightness", symbol: "sun.max.fill")
                case "keyboard": self.show(kind: .keyboardBrightness, value: 0.58, label: "Keyboard Brightness", symbol: "keyboard")
                default: self.show(kind: .volume, value: 0.68, label: "Volume", symbol: "speaker.wave.2.fill")
                }
            }
        }
    }

    func stop() {
        tearDownInput()
        hideWork?.cancel()
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        if let previewObserver { NotificationCenter.default.removeObserver(previewObserver) }
        panel?.close(); panel = nil
    }

    private func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            HaloHUDKeys.enabled: true,
            HaloHUDKeys.replaceVolume: false,
            HaloHUDKeys.replaceBrightness: false,
            HaloHUDKeys.replaceKeyboardBrightness: false,
            HaloHUDKeys.volumeHUD: true,
            HaloHUDKeys.muteHUD: true,
            HaloHUDKeys.brightnessHUD: true,
            HaloHUDKeys.keyboardBrightnessHUD: true,
            HaloHUDKeys.layout: "horizontal",
            HaloHUDKeys.position: "top",
            HaloHUDKeys.progress: "bar",
            HaloHUDKeys.background: "glass",
            HaloHUDKeys.width: 320.0,
            HaloHUDKeys.height: 92.0,
            HaloHUDKeys.padding: 16.0,
            HaloHUDKeys.corner: 24.0,
            HaloHUDKeys.iconSize: 24.0,
            HaloHUDKeys.valueSize: 14.0,
            HaloHUDKeys.opacity: 0.72,
            HaloHUDKeys.accentHue: 0.59,
            HaloHUDKeys.saturation: 0.72,
            HaloHUDKeys.brightness: 1.0,
            HaloHUDKeys.dynamicAccent: false,
            HaloHUDKeys.showIcon: true,
            HaloHUDKeys.showLabel: true,
            HaloHUDKeys.showValue: true,
            HaloHUDKeys.showProgress: true,
            HaloHUDKeys.segments: 16,
            HaloHUDKeys.timeout: 1.15,
            HaloHUDKeys.shadow: true,
            HaloHUDKeys.offsetX: 0.0,
            HaloHUDKeys.offsetY: 0.0,
            HaloHUDKeys.volumeStep: 0.0625,
            HaloHUDKeys.brightnessStep: 0.0625,
            HaloHUDKeys.keyboardStep: 0.0625
        ])
    }

    private func createPanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 92), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: HaloHUDOverlayView(model: model))
        panel.alphaValue = 0
        self.panel = panel
    }

    private func configureInput() {
        tearDownInput()
        activeReplacementKeys.removeAll()
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: HaloHUDKeys.enabled) else { return }

        audio.refresh()
        if defaults.bool(forKey: HaloHUDKeys.replaceVolume), audio.canSetVolume {
            activeReplacementKeys.formUnion([0, 1, 7])
        }
        if defaults.bool(forKey: HaloHUDKeys.replaceBrightness), displayBrightness.canSet() {
            activeReplacementKeys.formUnion([2, 3])
        }
        if defaults.bool(forKey: HaloHUDKeys.replaceKeyboardBrightness), keyboardBrightness.canSet() {
            activeReplacementKeys.formUnion([21, 22, 23])
        }

        if !activeReplacementKeys.isEmpty, AXIsProcessTrusted() { _ = installEventTap() }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined) { [weak self] event in
            Task { @MainActor in self?.handleObserved(event: event) }
        }
    }

    private func tearDownInput() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
        if let eventSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), eventSource, .commonModes); self.eventSource = nil }
        if let eventTap { CFMachPortInvalidate(eventTap); self.eventTap = nil }
    }

    private func installEventTap() -> Bool {
        let mask = CGEventMask(1) << 14
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<HaloHUDController>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = controller.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            guard type.rawValue == 14, let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == 8 else {
                return Unmanaged.passUnretained(event)
            }
            let data = nsEvent.data1
            let keyCode = (data & 0xFFFF0000) >> 16
            guard controller.activeReplacementKeys.contains(keyCode), UserDefaults.standard.bool(forKey: HaloHUDKeys.enabled) else {
                return Unmanaged.passUnretained(event)
            }
            let keyFlags = data & 0xFFFF
            let keyState = (keyFlags & 0xFF00) >> 8
            if keyState == 0xA {
                Task { @MainActor in controller.handleReplacementKey(keyCode) }
            }
            return nil
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        eventSource = source
        return true
    }

    private func handleObserved(event: NSEvent) {
        guard event.type == .systemDefined, event.subtype.rawValue == 8 else { return }
        let data = event.data1
        let keyCode = (data & 0xFFFF0000) >> 16
        let keyFlags = data & 0xFFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        guard keyState == 0xA, !activeReplacementKeys.contains(keyCode) else { return }
        showObservedSystemKey(keyCode)
    }

    private func handleReplacementKey(_ keyCode: Int) {
        let defaults = UserDefaults.standard
        switch keyCode {
        case 0, 1, 7:
            audio.refresh()
            let current = min(1, max(0, audio.volume))
            let step = Float32(min(0.25, max(0.01, defaults.double(forKey: HaloHUDKeys.volumeStep))))
            if keyCode == 0 {
                let next = min(1, current + step)
                if next > 0.01 { lastNonZeroVolume = next }
                audio.setVolume(next)
                if defaults.bool(forKey: HaloHUDKeys.volumeHUD) { showVolume(next) }
            } else if keyCode == 1 {
                let next = max(0, current - step)
                if next > 0.01 { lastNonZeroVolume = next }
                audio.setVolume(next)
                if defaults.bool(forKey: HaloHUDKeys.volumeHUD) { showVolume(next) }
            } else {
                let next: Float32
                if current > 0.005 { lastNonZeroVolume = current; next = 0 }
                else { next = max(0.05, lastNonZeroVolume) }
                audio.setVolume(next)
                if defaults.bool(forKey: HaloHUDKeys.muteHUD) {
                    show(kind: .mute, value: Double(next), label: next <= 0.005 ? "Muted" : "Volume", symbol: next <= 0.005 ? "speaker.slash.fill" : volumeSymbol(next))
                }
            }

        case 2, 3:
            let current = displayBrightness.current() ?? lastDisplayBrightness
            let step = min(0.25, max(0.01, defaults.double(forKey: HaloHUDKeys.brightnessStep)))
            let next = min(1, max(0, current + (keyCode == 2 ? step : -step)))
            if displayBrightness.set(next) { lastDisplayBrightness = next }
            if defaults.bool(forKey: HaloHUDKeys.brightnessHUD) {
                show(kind: .brightness, value: next, label: "Screen Brightness", symbol: screenBrightnessSymbol(next))
            }

        case 21, 22, 23:
            let current = keyboardBrightness.current() ?? lastKeyboardBrightness
            let step = min(0.25, max(0.01, defaults.double(forKey: HaloHUDKeys.keyboardStep)))
            let next: Double
            if keyCode == 23 { next = current > 0.01 ? 0 : max(0.25, lastKeyboardBrightness) }
            else { next = min(1, max(0, current + (keyCode == 21 ? step : -step))) }
            if next > 0.01 { lastKeyboardBrightness = next }
            _ = keyboardBrightness.set(next)
            if defaults.bool(forKey: HaloHUDKeys.keyboardBrightnessHUD) {
                show(kind: .keyboardBrightness, value: next, label: "Keyboard Brightness", symbol: keyboardBrightnessSymbol(next))
            }

        default: break
        }
    }

    private func showObservedSystemKey(_ keyCode: Int) {
        let defaults = UserDefaults.standard
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self else { return }
            switch keyCode {
            case 0, 1, 7:
                self.audio.refresh()
                let value = Double(min(1, max(0, self.audio.volume)))
                if keyCode == 7 {
                    if defaults.bool(forKey: HaloHUDKeys.muteHUD) {
                        self.show(kind: .mute, value: value, label: value <= 0.005 ? "Muted" : "Volume", symbol: value <= 0.005 ? "speaker.slash.fill" : self.volumeSymbol(Float32(value)))
                    }
                } else if defaults.bool(forKey: HaloHUDKeys.volumeHUD) { self.showVolume(Float32(value)) }

            case 2, 3:
                let step = min(0.25, max(0.01, defaults.double(forKey: HaloHUDKeys.brightnessStep)))
                let value = self.displayBrightness.current() ?? min(1, max(0, self.lastDisplayBrightness + (keyCode == 2 ? step : -step)))
                self.lastDisplayBrightness = value
                if defaults.bool(forKey: HaloHUDKeys.brightnessHUD) {
                    self.show(kind: .brightness, value: value, label: "Screen Brightness", symbol: self.screenBrightnessSymbol(value))
                }

            case 21, 22, 23:
                let step = min(0.25, max(0.01, defaults.double(forKey: HaloHUDKeys.keyboardStep)))
                let fallback: Double
                if keyCode == 23 { fallback = self.lastKeyboardBrightness > 0.01 ? 0 : 0.5 }
                else { fallback = min(1, max(0, self.lastKeyboardBrightness + (keyCode == 21 ? step : -step))) }
                let value = self.keyboardBrightness.current() ?? fallback
                self.lastKeyboardBrightness = value
                if defaults.bool(forKey: HaloHUDKeys.keyboardBrightnessHUD) {
                    self.show(kind: .keyboardBrightness, value: value, label: "Keyboard Brightness", symbol: self.keyboardBrightnessSymbol(value))
                }
            default: break
            }
        }
    }

    private func showVolume(_ value: Float32) {
        show(kind: .volume, value: Double(value), label: "Volume", symbol: volumeSymbol(value))
    }

    private func volumeSymbol(_ value: Float32) -> String {
        if value <= 0.005 { return "speaker.slash.fill" }
        if value < 0.34 { return "speaker.wave.1.fill" }
        if value < 0.68 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func screenBrightnessSymbol(_ value: Double) -> String {
        value <= 0.12 ? "sun.min.fill" : "sun.max.fill"
    }

    private func keyboardBrightnessSymbol(_ value: Double) -> String {
        value <= 0.01 ? "keyboard" : "keyboard.fill"
    }

    private func show(kind: HaloHUDKind, value: Double, label: String, symbol: String) {
        guard UserDefaults.standard.bool(forKey: HaloHUDKeys.enabled), let panel else { return }
        model.kind = kind
        model.value = min(1, max(0, value))
        model.label = label
        model.symbol = symbol
        model.sequence += 1
        position(panel)
        hideWork?.cancel()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        let timeout = min(4, max(0.35, UserDefaults.standard.double(forKey: HaloHUDKeys.timeout)))
        let work = DispatchWorkItem { [weak panel] in
            guard let panel else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.20
                panel.animator().alphaValue = 0
            }, completionHandler: { panel.orderOut(nil) })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    private func position(_ panel: NSPanel) {
        let defaults = UserDefaults.standard
        let width = CGFloat(min(520, max(160, defaults.double(forKey: HaloHUDKeys.width))))
        let height = CGFloat(min(260, max(54, defaults.double(forKey: HaloHUDKeys.height))))
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let frame = screen.visibleFrame
        let xOffset = CGFloat(min(300, max(-300, defaults.double(forKey: HaloHUDKeys.offsetX))))
        let yOffset = CGFloat(min(300, max(-300, defaults.double(forKey: HaloHUDKeys.offsetY))))
        let inset: CGFloat = 28
        let position = defaults.string(forKey: HaloHUDKeys.position) ?? "top"
        var x = frame.midX - width / 2
        var y = frame.maxY - height - inset
        switch position {
        case "topLeading": x = frame.minX + inset; y = frame.maxY - height - inset
        case "topTrailing": x = frame.maxX - width - inset; y = frame.maxY - height - inset
        case "center": x = frame.midX - width / 2; y = frame.midY - height / 2
        case "bottom": x = frame.midX - width / 2; y = frame.minY + inset
        case "bottomLeading": x = frame.minX + inset; y = frame.minY + inset
        case "bottomTrailing": x = frame.maxX - width - inset; y = frame.minY + inset
        default: break
        }
        panel.setFrame(NSRect(x: x + xOffset, y: y + yOffset, width: width, height: height), display: true)
    }
}

private struct HaloHUDOverlayView: View {
    @ObservedObject var model: HaloHUDState
    @AppStorage(HaloHUDKeys.layout) private var layout = "horizontal"
    @AppStorage(HaloHUDKeys.progress) private var progressStyle = "bar"
    @AppStorage(HaloHUDKeys.background) private var backgroundStyle = "glass"
    @AppStorage(HaloHUDKeys.padding) private var padding = 16.0
    @AppStorage(HaloHUDKeys.corner) private var corner = 24.0
    @AppStorage(HaloHUDKeys.iconSize) private var iconSize = 24.0
    @AppStorage(HaloHUDKeys.valueSize) private var valueSize = 14.0
    @AppStorage(HaloHUDKeys.opacity) private var backgroundOpacity = 0.72
    @AppStorage(HaloHUDKeys.accentHue) private var accentHue = 0.59
    @AppStorage(HaloHUDKeys.saturation) private var accentSaturation = 0.72
    @AppStorage(HaloHUDKeys.brightness) private var accentBrightness = 1.0
    @AppStorage(HaloHUDKeys.dynamicAccent) private var dynamicAccent = false
    @AppStorage(HaloHUDKeys.showIcon) private var showIcon = true
    @AppStorage(HaloHUDKeys.showLabel) private var showLabel = true
    @AppStorage(HaloHUDKeys.showValue) private var showValue = true
    @AppStorage(HaloHUDKeys.showProgress) private var showProgress = true
    @AppStorage(HaloHUDKeys.segments) private var segments = 16
    @AppStorage(HaloHUDKeys.shadow) private var shadow = true

    private var accent: Color {
        if dynamicAccent {
            let hue = 0.02 + model.value * 0.31
            return Color(hue: hue, saturation: 0.82, brightness: 1)
        }
        return Color(hue: accentHue, saturation: accentSaturation, brightness: accentBrightness)
    }

    var body: some View {
        Group {
            if layout == "vertical" { vertical }
            else if layout == "compact" { compact }
            else { horizontal }
        }
        .padding(padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { hudBackground }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .shadow(color: shadow ? .black.opacity(0.34) : .clear, radius: 18, y: 8)
        .foregroundStyle(.white)
        .id(model.sequence)
    }

    private var horizontal: some View {
        HStack(spacing: 14) {
            icon
            VStack(alignment: .leading, spacing: 7) {
                header
                progress
            }
        }
    }

    private var vertical: some View {
        VStack(spacing: 10) {
            icon
            header
            progress
        }
    }

    private var compact: some View {
        HStack(spacing: 10) {
            icon
            if showValue { Text("\(Int((model.value * 100).rounded()))%").font(.system(size: valueSize, weight: .bold, design: .rounded)).monospacedDigit() }
            if showProgress { progress.frame(maxWidth: 150) }
        }
    }

    @ViewBuilder private var icon: some View {
        if showIcon {
            Image(systemName: model.symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: iconSize * 1.45, height: iconSize * 1.45)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if showLabel { Text(model.label).font(.system(size: max(11, valueSize * 0.86), weight: .semibold, design: .rounded)) }
            Spacer(minLength: 4)
            if showValue { Text("\(Int((model.value * 100).rounded()))%").font(.system(size: valueSize, weight: .bold, design: .rounded)).monospacedDigit() }
        }
    }

    @ViewBuilder private var progress: some View {
        if showProgress {
            switch progressStyle {
            case "segments":
                HStack(spacing: 2) {
                    ForEach(0..<max(4, min(32, segments)), id: \.self) { index in
                        Capsule().fill(Double(index + 1) / Double(max(4, segments)) <= model.value ? accent : Color.white.opacity(0.13))
                    }
                }.frame(height: 7)
            case "ring":
                ZStack {
                    Circle().stroke(Color.white.opacity(0.13), lineWidth: 5)
                    Circle().trim(from: 0, to: model.value).stroke(accent, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
                }.frame(width: 34, height: 34)
            case "none":
                EmptyView()
            default:
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.13))
                        Capsule().fill(accent).frame(width: max(3, proxy.size.width * model.value))
                    }
                }.frame(height: 7)
            }
        }
    }

    @ViewBuilder private var hudBackground: some View {
        switch backgroundStyle {
        case "clear": Color.clear
        case "solid": Color.black.opacity(backgroundOpacity)
        default: Rectangle().fill(.ultraThinMaterial).overlay(Color.black.opacity(max(0, backgroundOpacity - 0.45)))
        }
    }
}

struct HaloHUDSettingsView: View {
    @AppStorage(HaloHUDKeys.enabled) private var enabled = true
    @AppStorage(HaloHUDKeys.replaceVolume) private var replaceVolume = false
    @AppStorage(HaloHUDKeys.replaceBrightness) private var replaceBrightness = false
    @AppStorage(HaloHUDKeys.replaceKeyboardBrightness) private var replaceKeyboardBrightness = false
    @AppStorage(HaloHUDKeys.volumeHUD) private var volumeHUD = true
    @AppStorage(HaloHUDKeys.muteHUD) private var muteHUD = true
    @AppStorage(HaloHUDKeys.brightnessHUD) private var brightnessHUD = true
    @AppStorage(HaloHUDKeys.keyboardBrightnessHUD) private var keyboardBrightnessHUD = true
    @AppStorage(HaloHUDKeys.layout) private var layout = "horizontal"
    @AppStorage(HaloHUDKeys.position) private var position = "top"
    @AppStorage(HaloHUDKeys.progress) private var progress = "bar"
    @AppStorage(HaloHUDKeys.background) private var background = "glass"
    @AppStorage(HaloHUDKeys.width) private var width = 320.0
    @AppStorage(HaloHUDKeys.height) private var height = 92.0
    @AppStorage(HaloHUDKeys.padding) private var padding = 16.0
    @AppStorage(HaloHUDKeys.corner) private var corner = 24.0
    @AppStorage(HaloHUDKeys.iconSize) private var iconSize = 24.0
    @AppStorage(HaloHUDKeys.valueSize) private var valueSize = 14.0
    @AppStorage(HaloHUDKeys.opacity) private var opacity = 0.72
    @AppStorage(HaloHUDKeys.accentHue) private var accentHue = 0.59
    @AppStorage(HaloHUDKeys.saturation) private var saturation = 0.72
    @AppStorage(HaloHUDKeys.brightness) private var brightness = 1.0
    @AppStorage(HaloHUDKeys.dynamicAccent) private var dynamicAccent = false
    @AppStorage(HaloHUDKeys.showIcon) private var showIcon = true
    @AppStorage(HaloHUDKeys.showLabel) private var showLabel = true
    @AppStorage(HaloHUDKeys.showValue) private var showValue = true
    @AppStorage(HaloHUDKeys.showProgress) private var showProgress = true
    @AppStorage(HaloHUDKeys.segments) private var segments = 16
    @AppStorage(HaloHUDKeys.timeout) private var timeout = 1.15
    @AppStorage(HaloHUDKeys.shadow) private var shadow = true
    @AppStorage(HaloHUDKeys.offsetX) private var offsetX = 0.0
    @AppStorage(HaloHUDKeys.offsetY) private var offsetY = 0.0
    @AppStorage(HaloHUDKeys.volumeStep) private var volumeStep = 0.0625
    @AppStorage(HaloHUDKeys.brightnessStep) private var brightnessStep = 0.0625
    @AppStorage(HaloHUDKeys.keyboardStep) private var keyboardStep = 0.0625

    private var wantsTrueReplacement: Bool { replaceVolume || replaceBrightness || replaceKeyboardBrightness }

    var body: some View {
        Form {
            Section("HUD replacement") {
                Toggle("Enable Halo HUD", isOn: $enabled)
                Toggle("Replace Apple's volume HUD", isOn: $replaceVolume)
                Toggle("Replace Apple's screen brightness HUD", isOn: $replaceBrightness)
                Toggle("Replace Apple's keyboard brightness HUD", isOn: $replaceKeyboardBrightness)
                if wantsTrueReplacement && !AXIsProcessTrusted() {
                    Text("True HUD replacement needs Accessibility permission so Halo can intercept the hardware keys. Without it, Halo observes the keys and leaves macOS behavior untouched.").font(.caption).foregroundStyle(.orange)
                    Button("Open Accessibility Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
                    }
                }
                Text("Display replacement is enabled only when the active display exposes a writable IOKit brightness control. Keyboard replacement is enabled only when Halo can prove the Mac's keyboard-backlight registry entry is writable; unsupported Macs safely fall back to observation.").font(.caption).foregroundStyle(.secondary)
            }

            Section("HUD types") {
                Toggle("Volume changes", isOn: $volumeHUD)
                Toggle("Mute / unmute", isOn: $muteHUD)
                Toggle("Screen brightness", isOn: $brightnessHUD)
                Toggle("Keyboard brightness", isOn: $keyboardBrightnessHUD)
                HStack {
                    Button("Preview volume") { preview("volume") }
                    Button("Preview screen") { preview("brightness") }
                    Button("Preview keyboard") { preview("keyboard") }
                }
            }

            Section("Layout") {
                Picker("Layout", selection: $layout) {
                    Text("Horizontal").tag("horizontal")
                    Text("Vertical").tag("vertical")
                    Text("Compact").tag("compact")
                }.pickerStyle(.segmented)
                Picker("Position", selection: $position) {
                    Text("Top left").tag("topLeading"); Text("Top").tag("top"); Text("Top right").tag("topTrailing")
                    Text("Center").tag("center")
                    Text("Bottom left").tag("bottomLeading"); Text("Bottom").tag("bottom"); Text("Bottom right").tag("bottomTrailing")
                }
                Slider(value: $width, in: 160...520) { Text("Width") }
                Slider(value: $height, in: 54...260) { Text("Height") }
                Slider(value: $padding, in: 4...36) { Text("Padding") }
                Slider(value: $offsetX, in: -300...300) { Text("Horizontal offset") }
                Slider(value: $offsetY, in: -300...300) { Text("Vertical offset") }
            }

            Section("Content") {
                Toggle("Show icon", isOn: $showIcon)
                Toggle("Show label", isOn: $showLabel)
                Toggle("Show percentage", isOn: $showValue)
                Toggle("Show progress", isOn: $showProgress)
                if showProgress {
                    Picker("Progress style", selection: $progress) {
                        Text("Bar").tag("bar"); Text("Segments").tag("segments"); Text("Ring").tag("ring"); Text("None").tag("none")
                    }
                    if progress == "segments" { Stepper("Segments: \(segments)", value: $segments, in: 4...32) }
                }
                Slider(value: $iconSize, in: 12...56) { Text("Icon size") }
                Slider(value: $valueSize, in: 10...32) { Text("Text size") }
            }

            Section("Appearance") {
                Picker("Background", selection: $background) {
                    Text("Glass").tag("glass"); Text("Solid").tag("solid"); Text("Transparent").tag("clear")
                }.pickerStyle(.segmented)
                Slider(value: $opacity, in: 0...1) { Text("Background opacity") }
                Slider(value: $corner, in: 0...64) { Text("Corner radius") }
                Toggle("Shadow", isOn: $shadow)
                Toggle("Dynamic accent by level", isOn: $dynamicAccent)
                if !dynamicAccent {
                    Slider(value: $accentHue, in: 0...1) { Text("Accent hue") }
                    Slider(value: $saturation, in: 0...1) { Text("Accent saturation") }
                    Slider(value: $brightness, in: 0.25...1) { Text("Accent brightness") }
                }
            }

            Section("Behavior") {
                Slider(value: $timeout, in: 0.35...4) { Text("Dismiss delay") }
                Slider(value: $volumeStep, in: 0.01...0.25) { Text("Volume key step") }
                Slider(value: $brightnessStep, in: 0.01...0.25) { Text("Screen brightness key step") }
                Slider(value: $keyboardStep, in: 0.01...0.25) { Text("Keyboard brightness key step") }
                Text("Halo intercepts only controls it can actually write. If a replacement backend is unavailable, the hardware key is passed through to macOS and Halo can still show its customized observer HUD.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, minHeight: 650)
    }

    private func preview(_ kind: String) {
        NotificationCenter.default.post(name: .init("HaloHUDPreview"), object: nil, userInfo: ["kind": kind])
    }
}


// MARK: - Native Siri / Shortcuts actions.
// Keep these as first-party App Intents, not arbitrary third-party plugin execution.
@MainActor
private enum HaloShortcutsRouter {
    static weak var workspace: WorkspaceStore?
}

@available(macOS 13.0, *)
struct HaloToggleIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle HALO"
    static var description = IntentDescription("Toggle the HALO notch workspace.")
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(name: Notification.Name("HaloToggle"), object: nil)
        }
        return .result()
    }
}

@available(macOS 13.0, *)
struct HaloSettingsIntent: AppIntent {
    static var title: LocalizedStringResource = "Open HALO Settings"
    static var description = IntentDescription("Open the HALO configuration window.")
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(name: Notification.Name("HaloOpenSettings"), object: nil)
        }
        return .result()
    }
}

@available(macOS 13.0, *)
struct HaloApplyProfileIntent: AppIntent {
    static var title: LocalizedStringResource = "Apply HALO Profile"
    static var description = IntentDescription("Apply a saved HALO profile by its exact name.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Profile name")
    var profileName: String

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            guard let workspace = HaloShortcutsRouter.workspace,
                  HaloFeatureAccess.shared.allows(.profiles),
                  let profile = workspace.settings.profiles.first(where: {
                      $0.name.caseInsensitiveCompare(profileName) == .orderedSame
                  }) else { return }
            workspace.apply(profile)
        }
        return .result()
    }
}

@available(macOS 13.0, *)
struct HaloAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: HaloToggleIntent(),
            phrases: ["Toggle \(.applicationName)", "Show \(.applicationName) notch"],
            shortTitle: "Toggle HALO",
            systemImageName: "rectangle.topthird.inset.filled"
        )
        AppShortcut(
            intent: HaloSettingsIntent(),
            phrases: ["Open \(.applicationName) settings"],
            shortTitle: "HALO Settings",
            systemImageName: "gearshape"
        )
        AppShortcut(
            intent: HaloApplyProfileIntent(),
            phrases: ["Switch \(.applicationName) profile"],
            shortTitle: "Apply Profile",
            systemImageName: "rectangle.3.group"
        )
    }
}

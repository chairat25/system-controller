import AppKit
import Observation
import OSLog
import SoundControlCore
import UniformTypeIdentifiers

/// The app's single source of truth: owns the config, reacts to monitor events,
/// and plays sounds. Views read it and call its intent methods.
@MainActor
@Observable
final class AppModel {
    private static let saveDelay: TimeInterval = 0.4
    private static let startupSoundDelay: TimeInterval = 1.5

    private(set) var config: AppConfig
    private(set) var log = ActivityLog()
    /// Triggers that cannot work right now, with the reason shown in the UI.
    private(set) var unavailable: [TriggerID: String] = [:]
    /// Last user-facing problem (save failure, import error…), shown as a banner.
    var alertMessage: String?
    private(set) var isLaunchAtLoginEnabled = LoginItem.isEnabled
    private(set) var hasInputPermission = InputMonitor.hasPermission
    /// Stop-hook settings for auto /compact, edited from the Dev tab.
    private(set) var idleCompact = IdleCompactStore.load()
    /// What the owner-lock screen saver shows and how it dims, edited from the Screen Saver tab.
    private(set) var screenSaver = ScreenSaverStore.load()
    /// When to hand off and /compact working sessions as the five-hour quota runs out, edited from the Dev tab.
    private(set) var limitGuardSettings = LimitGuardStore.load()
    /// Set when macOS refuses the screen saver shortcut, usually because another app already uses it.
    private(set) var shortcutProblem: String?
    /// Settings for the whole app, edited from the gear next to the tabs.
    private(set) var appSettings: AppSettings = {
        let settings = AppSettingsStore.load()
        Localizer.shared.language = settings.language
        return settings
    }()
    /// Set when macOS refuses the popup shortcut.
    private(set) var popupShortcutProblem: String?
    /// The popup's open tab. The popup shortcut always opens on Control.
    var menuTab: ModuleTab = .control
    /// True while the popup shows the app settings instead of a tab.
    var isShowingAppSettings = false
    let keyboardLock = KeyboardLockController()
    let tapLock = TapLockController()
    let sessions = ClaudeSessionMonitor()
    let terminalPermissions = TerminalPermissions()
    let updater = AutoUpdater()
    /// Shares wallpapers and the roaming desktop mascot with paired Macs; idle until a sync toggle is on.
    let lanSync = LANSyncService()
    /// The app's own CPU and memory use, and how hard it may work on this Mac right now.
    let resources = ResourceMonitor()

    @ObservationIgnored private let store: ConfigStore
    @ObservationIgnored private let soundStore: UserSoundStore
    @ObservationIgnored private let library: SoundLibrary
    @ObservationIgnored private let engine = AudioEngine()
    @ObservationIgnored private var screenSaverHotKey: GlobalHotKey?
    @ObservationIgnored private var popupHotKey: GlobalHotKey?
    @ObservationIgnored private var hub: MonitorHub?
    @ObservationIgnored private var lastPlayed: [TriggerID: Date] = [:]
    @ObservationIgnored private var lastIndex: [TriggerID: Int] = [:]
    /// Start of the last non-chatty sound, for burst suppression.
    @ObservationIgnored private var lastEventSound: Date?
    /// Set from "will sleep" until a real wake; dark wakes (lid closed) never post a wake.
    @ObservationIgnored private var asleepSince: Date?
    @ObservationIgnored private var pendingWarm: DispatchWorkItem?
    /// `kill`/`pkill` should still go through normal termination so macOS sounds are restored.
    @ObservationIgnored private var termSignal: DispatchSourceSignal?
    @ObservationIgnored private var pendingSave: DispatchWorkItem?
    @ObservationIgnored private let logger = Logger(subsystem: "com.pond.soundcontrol", category: "AppModel")

    init() {
        let folder = ConfigStore.applicationSupport()
        store = ConfigStore(fileURL: folder.appendingPathComponent("config.json"))
        soundStore = UserSoundStore(folder: folder.appendingPathComponent("Sounds", isDirectory: true))
        library = SoundLibrary(userSoundsFolder: soundStore.folder)

        let loaded = store.load()
        config = loaded.config
        if let backup = loaded.recoveredFrom {
            alertMessage = "Settings were unreadable and were reset. The old file was kept at \(backup.path)."
        }

        let sink = MonitorSink(
            emit: { [weak self] trigger, context in self?.handle(trigger, context: context) },
            setUnavailable: { [weak self] triggers, reason in self?.markUnavailable(triggers, reason: reason) },
            isEnabled: { [weak self] trigger in self?.config.isEnabled(trigger) ?? false }
        )
        hub = MonitorHub(sink: sink, settings: { [weak self] in self?.config ?? .default })
        // The model is created before NSApplication finishes launching; start monitors on the next run-loop turn.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                MenuBarPopup.shared.install(model: self)
                self.installTerminationSignal()
                UISnapshot.installIfRequested { [weak self] command in self?.performSnapshotCommand(command) }
                self.resources.onBudgetChange = { [weak self] budget in
                    self?.sessions.setPollInterval(budget.sessionPollInterval)
                }
                self.resources.start(preference: { [weak self] in self?.appSettings.resourceSaving ?? .default })
                self.installScreenSaverHotKey()
                self.installPopupHotKey()
                self.sessions.start(settings: { [weak self] in self?.limitGuardSettings ?? .default },
                                    idleSettings: { [weak self] in self?.idleCompact ?? .default },
                                    isLocked: { [weak self] in self?.keyboardLock.isLocked ?? false })
                self.terminalPermissions.start(isLocked: { [weak self] in self?.keyboardLock.isLocked ?? false })
                self.keyboardLock.onLock = { [weak self] in self?.screenSaverChanged(isOn: true) }
                self.keyboardLock.onUnlock = { [weak self] in
                    self?.screenSaverChanged(isOn: false)
                    self?.updater.notifyUnlocked()
                }
                self.tapLock.start(settings: self.appSettings.tapLock,
                                   isLocked: { [weak self] in self?.keyboardLock.isLocked ?? false },
                                   lock: { [weak self] in self?.lockForOwner() })
                self.updater.start(
                    isAutoUpdateEnabled: { [weak self] in self?.appSettings.autoUpdateEnabled ?? false },
                    isLocked: { [weak self] in self?.keyboardLock.isLocked ?? false }
                )
                self.lanSync.start(hooks: LANSyncService.Hooks(
                    screenSaverName: { [weak self] in self?.screenSaver.customBackgroundName },
                    screenSaverApplied: { [weak self] name in
                        self?.updateScreenSaver { $0.withCustomBackground(name: name) }
                    },
                    mascot: { [weak self] in self?.screenSaver.activeMascot ?? .cat },
                    throwFrameRate: { [weak self] in self?.appSettings.throwFrameRate ?? .default },
                    mascotStyle: { [weak self] in self?.appSettings.mascotStyle ?? .default },
                    budget: { [weak self] in self?.resources.budget ?? .full }
                ))
                if self.screenSaver.background == .desktopWallpaper {
                    ScreenSaverBackgroundStore.cacheDesktopWallpaper()
                }
                self.config = self.reconcileTweaks(self.config)
                self.hub?.reconcile(enabled: self.config.enabledTriggers, isListening: self.config.isListening)
                self.applyAudioReadiness()
                self.warmSoundCache()
                self.showMainWindowOnFirstLaunch()
            }
        }

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Hand macOS its own sounds back while we are not running to replace them.
                self.config = self.reconcileTweaks(self.config, appIsRunning: false)
                self.flushSave()
            }
        }
        observeSleep()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startupSoundDelay) { [weak self] in
            MainActor.assumeIsolated { self?.handle(.appStarted, context: nil) }
        }
    }

    // MARK: - Events

    private func observeSleep() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.asleepSince = Date() }
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.asleepSince = nil }
            }
        }
    }

    func handle(_ trigger: TriggerID, context: String?) {
        if keyboardLock.isLocked, KeyboardLock.silences(trigger) { return }
        let now = Date()
        let decision = PlaybackGate.decide(trigger, config: config, now: now, lastPlayed: lastPlayed[trigger],
                                           lastEventSound: lastEventSound, asleepSince: asleepSince)
        let info = TriggerCatalog.info(for: trigger)
        switch decision {
        case let .skipped(reason):
            if reason.isWorthLogging, !info.isChatty {
                record(trigger, now, skip: reason, sound: nil, context: context)
            }
        case .play:
            let played = playNext(for: trigger)
            lastPlayed[trigger] = now
            if !info.isChatty, played != nil { lastEventSound = now }
            if !info.isChatty {
                record(trigger, now, skip: played == nil ? .noSound : nil, sound: played, context: context)
            }
        }
    }

    /// Plays the next candidate for a trigger and returns its display name.
    @discardableResult
    private func playNext(for trigger: TriggerID) -> String? {
        let candidates = SoundResolver.candidates(for: trigger, in: config)
        let setting = config.setting(for: trigger)
        guard let first = SoundResolver.nextIndex(count: candidates.count, last: lastIndex[trigger], mode: setting.playback) else {
            return nil
        }
        // If the chosen file cannot be loaded, fall through to the following candidates.
        for offset in 0..<candidates.count {
            let index = (first + offset) % candidates.count
            let ref = candidates[index]
            if play(ref, gain: PlaybackGate.gain(for: trigger, config: config)) {
                lastIndex[trigger] = index
                return SoundResolver.displayName(of: ref, in: config)
            }
        }
        return nil
    }

    @discardableResult
    private func play(_ ref: SoundRef, gain: Float) -> Bool {
        guard let buffer = library.buffer(for: ref, userSounds: config.userSounds) else {
            logger.error("No buffer for \(ref.string, privacy: .public)")
            return false
        }
        return engine.play(buffer, gain: gain)
    }

    private func record(_ trigger: TriggerID, _ date: Date, skip: SkipReason?, sound: String?, context: String?) {
        log = log.appending(ActivityEntry(trigger: trigger, date: date, skipReason: skip, soundName: sound, context: context))
    }

    private func markUnavailable(_ triggers: Set<TriggerID>, reason: String?) {
        var next = unavailable
        for trigger in triggers { next[trigger] = reason }
        unavailable = next
        hasInputPermission = InputMonitor.hasPermission
    }

    // MARK: - Preview (ignores listening, quiet hours and cooldowns)

    func preview(_ trigger: TriggerID) {
        engine.stopAll()
        playNext(for: trigger)
    }

    func preview(_ ref: SoundRef, volume: Double = 1) {
        engine.stopAll()
        play(ref, gain: Float(config.masterVolume * volume))
    }

    // MARK: - Config changes

    func update(_ transform: (AppConfig) -> AppConfig) {
        let next = reconcileTweaks(transform(config))
        guard next != config else { return }
        config = next
        hub?.reconcile(enabled: config.enabledTriggers, isListening: config.isListening)
        applyAudioReadiness()
        scheduleSave()
        scheduleWarm()
    }

    func setTrigger(_ trigger: TriggerID, enabled: Bool) {
        if enabled, TriggerCatalog.info(for: trigger).permission == .inputMonitoring, !InputMonitor.hasPermission {
            InputMonitor.requestPermission()
        }
        update { $0.updatingTrigger(trigger) { $0.enabled(enabled) } }
        lastIndex[trigger] = nil
    }

    func setSounds(_ sounds: [SoundRef], for trigger: TriggerID) {
        update { $0.updatingTrigger(trigger) { $0.withSounds(sounds) } }
        lastIndex[trigger] = nil
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LoginItem.setEnabled(enabled)
        } catch {
            alertMessage = "Could not change Launch at Login: \(error.localizedDescription). Run the app from SoundControl.app."
        }
        isLaunchAtLoginEnabled = LoginItem.isEnabled
    }

    /// Call after the user grants Input Monitoring in System Settings.
    func recheckInputPermission() {
        hasInputPermission = InputMonitor.hasPermission
        hub?.restart(monitorFor: .keyTyped)
    }

    /// Routes SIGTERM (`kill`, `pkill`, logout of a stuck app) through normal termination so
    /// macOS sounds are restored. Installed after launch: AppKit resets the disposition while starting up.
    private func installTerminationSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        termSignal = source
    }

    // MARK: - Latency

    private func applyAudioReadiness() {
        engine.setKeepReady(config.keepAudioReady && config.isListening)
    }

    /// Loads every sound an enabled trigger could play, so the first play never waits on disk or synthesis.
    private func warmSoundCache() {
        for trigger in config.enabledTriggers {
            for ref in SoundResolver.candidates(for: trigger, in: config) {
                _ = library.buffer(for: ref, userSounds: config.userSounds)
            }
        }
    }

    private func scheduleWarm() {
        pendingWarm?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.warmSoundCache() }
        }
        pendingWarm = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    // MARK: - macOS sounds that overlap ours

    /// Brings macOS preferences in line with `desiredTweaks` and returns the config recording
    /// what was applied. Originals are saved right away: they are the only way back.
    private func reconcileTweaks(_ config: AppConfig, appIsRunning: Bool = true) -> AppConfig {
        let desired = config.desiredTweaks(appIsRunning: appIsRunning)
        let next = MacSoundTweak.allCases.reduce(config) { config, tweak in
            if desired.contains(tweak), !config.isApplied(tweak) {
                guard let originals = MacPreferences.apply(tweak) else {
                    alertMessage = "macOS did not accept the change to “\(tweak.title)”."
                    return config
                }
                return config.applyingTweak(tweak, originals: originals)
            }
            if !desired.contains(tweak), let originals = config.appliedTweaks[tweak] {
                MacPreferences.revert(tweak, originals: originals)
                return config.revertingTweak(tweak)
            }
            return config
        }
        if next.appliedTweaks != config.appliedTweaks {
            save(next)
        }
        return next
    }

    func resetAll() {
        update { $0.reset() }
        lastIndex = [:]
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let snapshot = config
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.save(snapshot) }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    private func save(_ snapshot: AppConfig) {
        do {
            try store.save(snapshot)
        } catch {
            logger.error("Save failed: \(error.localizedDescription, privacy: .public)")
            alertMessage = error.localizedDescription
        }
    }

    func flushSave() {
        pendingSave?.cancel()
        save(config)
    }

    // MARK: - My Sounds

    /// Imports files and returns the new sounds; problems are reported in `alertMessage`.
    @discardableResult
    func importSounds(_ urls: [URL]) -> [UserSound] {
        var imported: [UserSound] = []
        var problems: [String] = []
        for url in urls {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            do {
                imported.append(try soundStore.importFile(at: url))
            } catch {
                problems.append(error.localizedDescription)
            }
        }
        update { config in imported.reduce(config) { $0.addingUserSound($1) } }
        if !problems.isEmpty {
            alertMessage = problems.joined(separator: "\n")
        }
        return imported
    }

    func renameSound(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update { $0.renamingUserSound(id, to: String(trimmed.prefix(60))) }
    }

    func deleteSound(_ id: UUID) {
        guard let sound = config.userSound(id: id) else { return }
        soundStore.delete(sound)
        library.forget(.user(id: id))
        update { $0.removingUserSound(id) }
    }

    func revealSoundsFolder() {
        try? FileManager.default.createDirectory(at: soundStore.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(soundStore.folder)
    }

    // MARK: - Custom packs

    @discardableResult
    func createPack(from base: BuiltInPack, name: String? = nil) -> CustomPack {
        let pack = CustomPack(name: name ?? "My \(base.title) Pack", base: base)
        update { $0.addingCustomPack(pack).selectingPack(.custom(pack.id)) }
        return pack
    }

    func updateIdleCompact(_ transform: (IdleCompactSettings) -> IdleCompactSettings) {
        let next = transform(idleCompact)
        guard next != idleCompact else { return }
        idleCompact = next
        do {
            try IdleCompactStore.save(next)
        } catch {
            logger.error("Saving idle compact settings failed: \(error.localizedDescription, privacy: .public)")
            alertMessage = "Could not save the idle /compact setting: \(error.localizedDescription)"
        }
    }

    func updateLimitGuard(_ transform: (LimitGuardSettings) -> LimitGuardSettings) {
        let next = transform(limitGuardSettings)
        guard next != limitGuardSettings else { return }
        limitGuardSettings = next
        do {
            try LimitGuardStore.save(next)
        } catch {
            logger.error("Saving limit guard settings failed: \(error.localizedDescription, privacy: .public)")
            alertMessage = "Could not save the usage limit setting: \(error.localizedDescription)"
        }
    }

    func updateScreenSaver(_ transform: (ScreenSaverSettings) -> ScreenSaverSettings) {
        let next = transform(screenSaver)
        guard next != screenSaver else { return }
        let shortcutChanged = next.shortcut != screenSaver.shortcut
        let pickedWallpaper = next.background == .desktopWallpaper && screenSaver.background != .desktopWallpaper
        screenSaver = next
        if shortcutChanged { registerScreenSaverShortcut() }
        if pickedWallpaper { ScreenSaverBackgroundStore.cacheDesktopWallpaper() }
        do {
            try ScreenSaverStore.save(next)
        } catch {
            logger.error("Saving screen saver settings failed: \(error.localizedDescription, privacy: .public)")
            alertMessage = "Could not save the screen saver settings: \(error.localizedDescription)"
        }
    }

    func chooseScreenSaverBackgroundImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Choose Background"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let name = try ScreenSaverBackgroundStore.importImage(from: url)
            updateScreenSaver { $0.withCustomBackground(name: name) }
            lanSync.screenSaverBackgroundChanged()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func clearScreenSaverBackgroundImage() {
        ScreenSaverBackgroundStore.removeCustomImage()
        updateScreenSaver { $0.withCustomBackground(name: nil) }
    }

    private func installScreenSaverHotKey() {
        screenSaverHotKey = GlobalHotKey { [weak self] in self?.lockForOwner() }
        registerScreenSaverShortcut()
    }

    private func registerScreenSaverShortcut() {
        guard let hotKey = screenSaverHotKey else { return }
        let isRegistered = hotKey.register(screenSaver.shortcut)
        shortcutProblem = isRegistered ? nil : "\(screenSaver.shortcut?.displayString ?? "That shortcut") is already used by macOS or another app. Pick a different one."
    }

    /// While a recorder listens, every shortcut is released so pressing one records it instead of running it.
    func setShortcutRecording(_ isRecording: Bool) {
        if isRecording {
            screenSaverHotKey?.unregister()
            popupHotKey?.unregister()
        } else {
            registerScreenSaverShortcut()
            registerPopupShortcut()
        }
    }

    // MARK: - App settings

    func updateAppSettings(_ transform: (AppSettings) -> AppSettings) {
        let next = transform(appSettings)
        guard next != appSettings else { return }
        let shortcutChanged = next.popupShortcut != appSettings.popupShortcut
        let styleChanged = next.mascotStyle != appSettings.mascotStyle
        let savingChanged = next.resourceSaving != appSettings.resourceSaving
        appSettings = next
        Localizer.shared.language = next.language
        if shortcutChanged { registerPopupShortcut() }
        if styleChanged { lanSync.mascotStyleChanged() }
        if savingChanged { resources.preferenceChanged() }
        tapLock.apply(next.tapLock)
        do {
            try AppSettingsStore.save(next)
        } catch {
            logger.error("Saving app settings failed: \(error.localizedDescription, privacy: .public)")
            alertMessage = "Could not save the settings: \(error.localizedDescription)"
        }
    }

    func setLanguage(_ language: AppLanguage) {
        updateAppSettings { $0.withLanguage(language) }
    }

    func setAutoUpdate(_ enabled: Bool) {
        updateAppSettings { $0.withAutoUpdate(enabled) }
        if enabled {
            updater.checkForUpdates(userInitiated: false)
        }
    }

    func checkForUpdates() {
        updater.checkForUpdates(userInitiated: true)
    }

    private func installPopupHotKey() {
        popupHotKey = GlobalHotKey { [weak self] in self?.togglePopup() }
        registerPopupShortcut()
    }

    private func registerPopupShortcut() {
        guard let hotKey = popupHotKey else { return }
        let isRegistered = hotKey.register(appSettings.popupShortcut)
        popupShortcutProblem = isRegistered ? nil : "\(appSettings.popupShortcut?.displayString ?? "That shortcut") is already used by macOS, another app or the screen saver. Pick a different one."
    }

    /// Opens the popup on the Control tab, or closes it when it is already open.
    private func togglePopup() {
        guard !keyboardLock.isLocked else { return }
        menuTab = .control
        isShowingAppSettings = false
        if !MenuBarPopup.shared.toggle() {
            logger.error("Could not find the menu-bar item to open the popup")
        }
    }

    private static let hasLaunchedKey = "hasLaunchedBefore"

    func showMainWindow() { MainWindowController.shared.show(model: self) }

    /// The window opens by itself only on the very first launch; afterwards the app lives in the menu bar.
    private func showMainWindowOnFirstLaunch() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.hasLaunchedKey) else { return }
        defaults.set(true, forKey: Self.hasLaunchedKey)
        showMainWindow()
    }

    /// Starts the owner-lock screen saver. It reads and changes the settings live, so its drawers can adjust them.
    func lockForOwner() {
        let link = ScreenSaverLink(read: { [weak self] in self?.screenSaver ?? .default },
                                   update: { [weak self] transform in self?.updateScreenSaver(transform) })
        keyboardLock.lockForOwner(link: link, sessions: sessions)
    }

    func updatePack(_ id: UUID, _ transform: (CustomPack) -> CustomPack) {
        update { $0.updatingCustomPack(id, transform) }
    }

    func deletePack(_ id: UUID) {
        update { $0.removingCustomPack(id) }
    }

    func exportPack(_ pack: CustomPack, to url: URL) {
        do {
            try PackPorter(soundStore: soundStore).export(pack, library: config.userSounds, to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func importPack(from url: URL) {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let result = try PackPorter(soundStore: soundStore).importPack(from: url)
            update { config in
                result.sounds.reduce(config) { $0.addingUserSound($1) }
                    .addingCustomPack(result.pack)
                    .selectingPack(.custom(result.pack.id))
            }
            if !result.skipped.isEmpty {
                alertMessage = "Imported “\(result.pack.name)”, but some sounds were skipped:\n" + result.skipped.joined(separator: "\n")
            }
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    /// While the screen saver or the cleaning lock covers every screen, nothing behind it can be seen: work that
    /// only feeds the desktop stops until it closes.
    private func screenSaverChanged(isOn: Bool) {
        lanSync.setDesktopPaused(isOn)
    }

    @ObservationIgnored private var screenSaverPreview: KeyboardLockOverlay?

    /// Shows the screen saver without locking the keyboard and closes it by itself, so a script can measure it.
    private func previewScreenSaver(seconds: TimeInterval) {
        guard screenSaverPreview == nil, !keyboardLock.isLocked else { return }
        let link = ScreenSaverLink(read: { [weak self] in self?.screenSaver ?? .default },
                                   update: { [weak self] transform in self?.updateScreenSaver(transform) })
        let close: @MainActor () -> Void = { [weak self] in
            guard let self, let preview = screenSaverPreview else { return }
            preview.close()
            screenSaverPreview = nil
            screenSaverChanged(isOn: false)
            DispatchQueue.main.async { malloc_zone_pressure_relief(nil, 0) }
        }
        screenSaverPreview = KeyboardLockOverlay(lock: KeyboardLock(lockedAt: Date(), unlock: .ownerAuthentication),
                                                 link: link, sessions: sessions, onUnlock: close,
                                                 onPasswordPrompt: close)
        screenSaverChanged(isOn: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { close() }
    }

    /// Page changes a layout-check script asks for through `UISnapshot`.
    private func performSnapshotCommand(_ command: String) {
        switch command {
        case "popup": UISnapshot.showPopupCopy(MenuBarView().environment(self))
        case "settings": isShowingAppSettings.toggle()
        case "pair-open": lanSync.pairing.openWindow()
        case "pair-confirm": lanSync.pairing.confirm()
        case "roaming-on": lanSync.update { $0.withMascotRoaming(true) }
        case "roaming-off": lanSync.update { $0.withMascotRoaming(false) }
        case "export-sprites":
            let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SC_UI_SNAPSHOT"] ?? NSTemporaryDirectory())
                .appendingPathComponent("sprites", isDirectory: true)
            UISnapshot.write(MascotSpriteExport.export(to: folder).joined(separator: "\n"), named: "sprites.txt")
        case let push where push.hasPrefix("push:"):
            lanSync.debugPushMascot(to: PeerSide(rawValue: String(push.dropFirst(5))) ?? .right)
        case let unpair where unpair.hasPrefix("unpair:"):
            lanSync.unpair(String(unpair.dropFirst(7)))
        case let side where side.hasPrefix("side:"):
            // side:<peer id>:<left|right|none>
            let parts = side.split(separator: ":").map(String.init)
            if parts.count == 3 { lanSync.update { $0.withSide(PeerSide(rawValue: parts[2]), for: parts[1]) } }
        case "relief": malloc_zone_pressure_relief(nil, 0)
        case "tap-lock-on": updateAppSettings { $0.withTapLock($0.tapLock.withEnabled(true)) }
        case "tap-lock-off": updateAppSettings { $0.withTapLock($0.tapLock.withEnabled(false)) }
        case "crack":
            // Draws and plays the cracks without locking.
            UISnapshot.writeImage(of: CrackOverlay.layer(size: CGSize(width: 1512, height: 982), x: 0.25, y: 0.75,
                                                         seed: 7, scale: 1, isAnimated: false), named: "crack.png")
            tapLock.preview(x: 0.25, y: 0.75)
        case "main": showMainWindow()
        case "main-close": MainWindowController.shared.close()
        case "dump": UISnapshot.write(lanSync.debugSummary.joined(separator: "\n"), named: "state.txt")
        case let preview where preview.hasPrefix("screensaver:"):
            previewScreenSaver(seconds: TimeInterval(preview.dropFirst(12)) ?? 20)
        default:
            guard command.hasPrefix("tab:"), let tab = ModuleTab(rawValue: String(command.dropFirst(4))) else { return }
            isShowingAppSettings = false
            menuTab = tab
        }
    }
}

import AppKit
import DiskWidgetCore
import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    var disk: DiskSpace?
    var level: SpaceLevel = .normal

    enum RowState {
        case measuring, ready(Int64?), running, done(freed: Int64), failed(String)
    }

    var cacheRows: [CacheAction: RowState] = [:]
    var docker: DockerStatus = .running
    /// The action awaiting the user's confirmation; drives the confirmation dialog.
    var confirming: CacheAction?
    /// Last size measured per action, kept through running and failed states so a retry still knows it.
    var lastSize: [CacheAction: Int64] = [:]

    var images: [DockerImage] = []
    var confirmingImage: String?
    /// List images a container uses (they cannot be deleted); kept in sync by the settings window.
    var showImagesInUse = SettingsKey.bool(SettingsKey.showImagesInUse, default: true)
    var deletingImages: Set<String> = []
    var imageErrors: [String: String] = [:]
    /// nil until the first scan.
    var nodeModules: Result<[NodeModulesEntry], Error>?
    /// Hide node_modules under this size (decimal MB); kept in sync by the settings window.
    var minNodeModulesMB: Int = Int(DiskWidgetSettings.read(from: .standard).minNodeModulesBytes / SettingsKey.bytesPerMB)
    var minNodeModulesBytes: Int64 { Int64(minNodeModulesMB) * SettingsKey.bytesPerMB }
    /// "Not touched for" age; kept in sync by the settings window.
    var staleAge = DiskWidgetSettings.read(from: .standard).staleAge
    /// Panel toggle: list only node_modules whose project was not touched for `staleAge`.
    var onlyUntouched = false
    var scanning = false
    var confirmingNodeModules: URL?
    var deletingNodeModules: Set<URL> = []
    var nodeModulesErrors: [URL: String] = [:]
    /// nil until the first worktree scan.
    var worktrees: Result<[WorktreeEntry], Error>?
    var scanningWorktrees = false
    /// List worktrees that cannot be removed; kept in sync by the settings window.
    var showBlockedWorktrees = SettingsKey.bool(SettingsKey.showBlockedWorktrees, default: true)
    var confirmingWorktree: String?
    var removingWorktrees: Set<String> = []
    var worktreeErrors: [String: String] = [:]
    /// The panel's own window, so key-window notifications of other windows are ignored.
    @ObservationIgnored var panelWindow: NSWindow?
    /// Measured height of the panel's scrolling content (drives the scroll area height).
    var panelContentHeight: CGFloat = 0

    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanCancel: CancelFlag?
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private var scannedBase: String?
    /// The base folder the current `nodeModules` result was scanned under; deletes are guarded by it.
    @ObservationIgnored private var resultBase: URL?
    @ObservationIgnored private var imagesGeneration = 0
    @ObservationIgnored private var worktreeTask: Task<Void, Never>?
    @ObservationIgnored private var worktreeCancel: CancelFlag?
    @ObservationIgnored private var worktreeGeneration = 0

    @ObservationIgnored private var alert = LowSpaceAlert()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let home = FileManager.default.homeDirectoryForCurrentUser
    @ObservationIgnored private lazy var runner = ProcessRunner(searchPath: toolSearchPath(home: home))
    @ObservationIgnored private let locks = ToolLocks()
    /// Bumped when a clean starts; a measure that began under an older value is dropped.
    @ObservationIgnored private var generation: [CacheAction: Int] = [:]
    @ObservationIgnored private var lastMeasured: Date?
    @ObservationIgnored private let measureInterval: TimeInterval = 60

    /// Version of the running app; `dev` when there is no app bundle (`swift run`).
    let currentVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    /// A newer GitHub release, found by the last successful check. Never restored from defaults,
    /// so the row disappears once the new version runs.
    var availableUpdate: LatestRelease?
    var checkingUpdate = false
    /// Result of the last check, shown in Settings.
    var updateStatus: String?

    init() {
        Notifier.requestAuthorization()
        refreshDisk()
        rescheduleTimer()
        autoCheckForUpdatesIfDue(atLaunch: true)
    }

    /// Invalidates the refresh timer and starts a new one from the stored interval.
    func rescheduleTimer() {
        timer?.invalidate()
        let seconds = max(1, SettingsKey.int(SettingsKey.refreshSeconds, default: SettingsKey.defaultRefreshSeconds))
        let t = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshDisk()
                self?.autoCheckForUpdatesIfDue()
            }
        }
        t.tolerance = TimeInterval(seconds) / 5
        timer = t
    }

    func refreshDisk() {
        guard let space = try? readDiskSpace() else { return }
        let warning = Int64(SettingsKey.int(SettingsKey.warningGB, default: SettingsKey.defaultWarningGB)) * SettingsKey.bytesPerGB
        let critical = Int64(SettingsKey.int(SettingsKey.criticalGB, default: SettingsKey.defaultCriticalGB)) * SettingsKey.bytesPerGB
        if disk != space { disk = space }
        level = spaceLevel(free: space.free, warningBelow: warning, criticalBelow: critical)
        if alert.shouldNotify(free: space.free, criticalBelow: critical) {
            Notifier.lowSpace(free: space.free)
        }
    }

    /// Checks GitHub when automatic checks are on and the last check is a day old (always at launch).
    /// After a failure it waits an hour before trying again.
    func autoCheckForUpdatesIfDue(atLaunch: Bool = false) {
        let d = UserDefaults.standard
        guard !checkingUpdate,
              updateCheckDue(enabled: SettingsKey.bool(SettingsKey.checkUpdates, default: true),
                             lastCheck: d.object(forKey: SettingsKey.lastUpdateCheck) as? Date,
                             lastFailure: d.object(forKey: SettingsKey.lastUpdateFailure) as? Date,
                             now: Date(), atLaunch: atLaunch)
        else { return }
        checkForUpdates(manual: false)
    }

    /// Asks GitHub for the latest release. A manual check shows its error; an automatic one stays silent.
    func checkForUpdates(manual: Bool) {
        guard !checkingUpdate else { return }
        checkingUpdate = true
        let current = currentVersion
        Task.detached { [weak self] in
            let result: Result<LatestRelease?, Error>
            do {
                result = .success(try await checkForUpdate(current: current) {
                    try await fetchLatestRelease(current: current)
                })
            } catch {
                result = .failure(error)
            }
            await self?.updateChecked(result, manual: manual)
        }
    }

    private func updateChecked(_ result: Result<LatestRelease?, Error>, manual: Bool) {
        checkingUpdate = false
        let d = UserDefaults.standard
        switch result {
        case .success(let release):
            d.set(Date(), forKey: SettingsKey.lastUpdateCheck)
            d.removeObject(forKey: SettingsKey.lastUpdateFailure)
            availableUpdate = release
            if let release {
                updateStatus = "Version \(release.version) is available."
                if d.string(forKey: SettingsKey.notifiedUpdateVersion) != release.version {
                    Notifier.updateAvailable(version: release.version)
                    d.set(release.version, forKey: SettingsKey.notifiedUpdateVersion)
                }
            } else {
                updateStatus = "Disk Widget \(currentVersion) is up to date."
            }
        case .failure(let error):
            d.set(Date(), forKey: SettingsKey.lastUpdateFailure)
            if manual { updateStatus = "Could not check for updates: \(updateErrorText(error))" }
        }
    }

    /// Opens the release page of the available update in the browser.
    func openUpdate() {
        guard let url = availableUpdate?.url else { return }
        NSWorkspace.shared.open(url)
    }

    /// Drops every open confirmation; called when the panel appears.
    func clearConfirmations() {
        confirming = nil
        confirmingImage = nil
        confirmingNodeModules = nil
        confirmingWorktree = nil
    }

    var baseFolderURL: URL {
        DiskWidgetSettings.read(from: .standard).baseFolder
    }

    /// Refreshes free space, scans once, and measures caches at most once every 60 seconds.
    func panelOpened() {
        refreshDisk()
        // The first scan runs once; later openings reuse it unless the base folder changed.
        if !scanning, nodeModules == nil || scannedBase != baseFolderURL.path { rescan() }
        if let last = lastMeasured, Date().timeIntervalSince(last) < measureInterval { return }
        measureCaches()
    }

    /// Reads everything again now: free space, caches, Docker status and images, node_modules and worktrees.
    /// Ignores the 60-second throttle of `panelOpened`; running cleans and deletes are left alone.
    func rescanAll() {
        refreshDisk()
        rescan()
        measureCaches()
    }

    /// True while any scan or cache measure started by `panelOpened` or `rescanAll` is running.
    var refreshing: Bool {
        if scanning || scanningWorktrees { return true }
        return cacheRows.values.contains { if case .measuring = $0 { return true } else { return false } }
    }

    /// Measures every cache and reloads Docker status and images, in the background.
    private func measureCaches() {
        lastMeasured = Date()
        let runner = self.runner
        let home = self.home
        for action in CacheAction.allCases where cacheRows[action] == nil {
            cacheRows[action] = .measuring // an existing value stays on screen while it is measured again
        }
        let started = generation
        Task.detached { [weak self] in
            // Docker status runs next to the other measures: a hung Docker must not delay them.
            await withTaskGroup(of: (CacheAction, Int64?)?.self) { group in
                group.addTask {
                    let status = await dockerStatus(runner: runner)
                    await self?.setDocker(status)
                    if status == .running { await self?.loadImages() }
                    return nil
                }
                for action in CacheAction.allCases {
                    group.addTask { (action, await measure(action, runner: runner, home: home)) }
                }
                for await result in group {
                    if let (action, size) = result {
                        await self?.measured(action, size, started: started[action] ?? 0)
                    }
                }
            }
        }
    }

    // MARK: Docker images

    func loadImages() async {
        imagesGeneration += 1
        let mine = imagesGeneration
        let runner = self.runner
        let locks = self.locks
        let loaded = await locks.run(tool: "docker") { await loadDockerImages(runner: runner) }
        guard mine == imagesGeneration, let loaded else { return }
        images = loaded.sorted { $0.uniqueSize > $1.uniqueSize }
    }

    func deleteImage(_ image: DockerImage) {
        let id = image.rowID
        confirmingImage = nil
        imageErrors[id] = nil
        deletingImages.insert(id)
        let runner = self.runner
        let locks = self.locks
        Task { [weak self] in
            do {
                try await locks.run(tool: "docker") { try await removeDockerImage(image, runner: runner) }
                self?.deletingImages.remove(id)
                await self?.loadImages()
                self?.refreshDisk()
            } catch {
                self?.deletingImages.remove(id)
                self?.imageErrors[id] = error.localizedDescription
            }
        }
    }

    // MARK: node_modules

    /// Cancels a running scan and starts a new one, off the main actor at utility priority.
    func rescan() {
        scanCancel?.cancel()
        scanTask?.cancel()
        scanGeneration += 1
        let mine = scanGeneration
        let base = baseFolderURL
        scannedBase = base.path
        scanning = true
        let flag = CancelFlag()
        scanCancel = flag
        scanTask = Task.detached(priority: .utility) { [weak self] in
            let result: Result<[NodeModulesEntry], Error>
            do {
                result = .success(try scanNodeModules(base: base, shouldContinue: { !flag.isCancelled }))
            } catch {
                result = .failure(error)
            }
            if flag.isCancelled { return }
            await self?.scanFinished(result, base: base, generation: mine)
        }
        rescanWorktrees(base: base)
    }

    // MARK: Worktrees

    /// Cancels a running worktree scan and starts a new one under `base`.
    private func rescanWorktrees(base: URL) {
        worktreeCancel?.cancel()
        worktreeTask?.cancel()
        worktreeGeneration += 1
        let mine = worktreeGeneration
        scanningWorktrees = true
        worktreeErrors = [:]
        let flag = CancelFlag()
        worktreeCancel = flag
        let runner = self.runner
        worktreeTask = Task.detached(priority: .utility) { [weak self] in
            let result: Result<[WorktreeEntry], Error>
            do {
                result = .success(try await scanWorktrees(base: base, runner: runner, shouldContinue: { !flag.isCancelled }))
            } catch {
                result = .failure(error)
            }
            if flag.isCancelled { return }
            await self?.worktreesScanned(result, generation: mine)
        }
    }

    private func worktreesScanned(_ result: Result<[WorktreeEntry], Error>, generation: Int) {
        guard generation == worktreeGeneration else { return }
        worktrees = result
        scanningWorktrees = false
    }

    func removeWorktree(_ entry: WorktreeEntry) {
        let id = entry.id
        confirmingWorktree = nil
        worktreeErrors[id] = nil
        removingWorktrees.insert(id)
        let runner = self.runner
        Task { [weak self] in
            do {
                try await DiskWidgetCore.removeWorktree(entry, runner: runner)
                self?.removingWorktrees.remove(id)
                if case .success(let list)? = self?.worktrees {
                    self?.worktrees = .success(list.filter { $0.id != id })
                }
                if case .success(let list)? = self?.nodeModules {
                    // node_modules inside the removed worktree are gone too.
                    let root = realPathOrSelf(id) + "/"
                    self?.nodeModules = .success(list.filter { !realPathOrSelf($0.url.path).hasPrefix(root) })
                }
                self?.refreshDisk()
            } catch {
                self?.removingWorktrees.remove(id)
                self?.worktreeErrors[id] = error.localizedDescription
            }
        }
    }

    private func scanFinished(_ result: Result<[NodeModulesEntry], Error>, base: URL, generation: Int) {
        guard generation == scanGeneration else { return }
        resultBase = base
        nodeModules = result
        scanning = false
    }

    func deleteNodeModules(_ entry: NodeModulesEntry) {
        confirmingNodeModules = nil
        nodeModulesErrors[entry.url] = nil
        guard let base = resultBase else {
            nodeModulesErrors[entry.url] = "Scan base folder unknown; rescan first"
            return
        }
        deletingNodeModules.insert(entry.url)
        let url = entry.url
        Task.detached(priority: .utility) { [weak self] in
            var failure: String?
            do {
                try DiskWidgetCore.deleteNodeModules(url, base: base)
            } catch DeleteError.alreadyGone {
                // The folder is already gone: the row just disappears.
            } catch {
                failure = error.localizedDescription
            }
            await self?.nodeModulesDeleted(url, failure: failure)
        }
    }

    private func nodeModulesDeleted(_ url: URL, failure: String?) {
        deletingNodeModules.remove(url)
        if let failure {
            nodeModulesErrors[url] = failure
            return
        }
        if case .success(let list)? = nodeModules {
            nodeModules = .success(list.filter { $0.url != url })
        }
        refreshDisk()
    }

    private func setDocker(_ status: DockerStatus) { docker = status }

    private func measured(_ action: CacheAction, _ size: Int64?, started: Int) {
        guard started == (generation[action] ?? 0) else { return }
        if case .running? = cacheRows[action] { return }
        if let size { lastSize[action] = size }
        cacheRows[action] = .ready(size)
    }

    func runClean(_ action: CacheAction) {
        let before = lastSize[action] ?? 0
        generation[action, default: 0] += 1
        confirming = nil
        cacheRows[action] = .running
        let runner = self.runner
        let home = self.home
        let locks = self.locks
        Task { [weak self] in
            do {
                try await locks.run(tool: action.tool) {
                    try await clean(action, runner: runner, home: home)
                }
                self?.cacheRows[action] = .done(freed: before)
                self?.refreshDisk()
                if action.tool == "docker", self?.docker == .running { await self?.loadImages() }
            } catch {
                self?.cacheRows[action] = .failed(error.localizedDescription)
            }
        }
    }
}

/// Thread-safe cancel flag read from scan worker threads, where `Task.isCancelled` is not visible.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

private func updateErrorText(_ error: Error) -> String {
    switch error as? UpdateCheckError {
    case .badStatus(let code)?: return "GitHub answered with status \(code)."
    case .badResponse?: return "unexpected answer from GitHub."
    case nil: return error.localizedDescription
    }
}

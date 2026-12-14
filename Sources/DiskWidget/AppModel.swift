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

    @ObservationIgnored private var alert = LowSpaceAlert()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let home = FileManager.default.homeDirectoryForCurrentUser
    @ObservationIgnored private lazy var runner = ProcessRunner(searchPath: toolSearchPath(home: home))
    @ObservationIgnored private let locks = ToolLocks()
    /// Bumped when a clean starts; a measure that began under an older value is dropped.
    @ObservationIgnored private var generation: [CacheAction: Int] = [:]
    @ObservationIgnored private var lastMeasured: Date?
    @ObservationIgnored private let measureInterval: TimeInterval = 60

    init() {
        Notifier.requestAuthorization()
        refreshDisk()
        let seconds = max(1, SettingsKey.int(SettingsKey.refreshSeconds, default: SettingsKey.defaultRefreshSeconds))
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDisk() }
        }
    }

    func refreshDisk() {
        guard let space = try? readDiskSpace() else { return }
        let warning = Int64(SettingsKey.int(SettingsKey.warningGB, default: SettingsKey.defaultWarningGB)) * SettingsKey.bytesPerGB
        let critical = Int64(SettingsKey.int(SettingsKey.criticalGB, default: SettingsKey.defaultCriticalGB)) * SettingsKey.bytesPerGB
        disk = space
        level = spaceLevel(free: space.free, warningBelow: warning, criticalBelow: critical)
        if alert.shouldNotify(free: space.free, criticalBelow: critical) {
            Notifier.lowSpace(free: space.free)
        }
    }

    /// Measures every cache in the background, at most once every 60 seconds.
    func panelOpened() {
        refreshDisk()
        if let last = lastMeasured, Date().timeIntervalSince(last) < measureInterval { return }
        lastMeasured = Date()
        let runner = self.runner
        let home = self.home
        for action in CacheAction.allCases where cacheRows[action] == nil {
            cacheRows[action] = .measuring // an existing value stays on screen while it is measured again
        }
        let started = generation
        Task.detached { [weak self] in
            let status = await dockerStatus(runner: runner)
            await self?.setDocker(status)
            await withTaskGroup(of: (CacheAction, Int64?).self) { group in
                for action in CacheAction.allCases {
                    group.addTask { (action, await measure(action, runner: runner, home: home)) }
                }
                for await (action, size) in group {
                    await self?.measured(action, size, started: started[action] ?? 0)
                }
            }
        }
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
            } catch {
                self?.cacheRows[action] = .failed(error.localizedDescription)
            }
        }
    }
}

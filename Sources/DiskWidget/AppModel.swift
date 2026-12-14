import DiskWidgetCore
import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    var disk: DiskSpace?
    var level: SpaceLevel = .normal

    @ObservationIgnored private var alert = LowSpaceAlert()
    @ObservationIgnored private var timer: Timer?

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
}

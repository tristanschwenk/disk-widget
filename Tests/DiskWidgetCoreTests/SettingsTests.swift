import Foundation
import Testing
@testable import DiskWidgetCore

@Suite struct SettingsTests {
    private func fresh() -> (UserDefaults, String) {
        let name = "test-\(UUID())"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func readsDefaultsWhenEmpty() {
        let (defaults, name) = fresh()
        defer { defaults.removePersistentDomain(forName: name) }
        let s = DiskWidgetSettings.read(from: defaults)
        #expect(s.baseFolder.path == NSHomeDirectory() + "/Documents")
        #expect(s.warningBytes == 10_000_000_000)
        #expect(s.criticalBytes == 5_000_000_000)
        #expect(s.minNodeModulesBytes == 50_000_000)
        #expect(s.staleAge == StaleAge(value: 1, unit: .months))
        #expect(s.showImagesInUse)
        #expect(s.showBlockedWorktrees)
    }

    @Test func readsStoredValues() {
        let (defaults, name) = fresh()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("/tmp/x", forKey: SettingsKey.baseFolder)
        defaults.set(20, forKey: SettingsKey.warningGB)
        defaults.set(0, forKey: SettingsKey.minNodeModulesMB)
        defaults.set(2, forKey: SettingsKey.staleValue)
        defaults.set("weeks", forKey: SettingsKey.staleUnit)
        defaults.set(false, forKey: SettingsKey.showBlockedWorktrees)
        let s = DiskWidgetSettings.read(from: defaults)
        #expect(s.baseFolder.path == "/tmp/x")
        #expect(s.warningBytes == 20_000_000_000)
        #expect(s.minNodeModulesBytes == 0)
        #expect(s.staleAge == StaleAge(value: 2, unit: .weeks))
        #expect(s.showBlockedWorktrees == false)
        #expect(s.showImagesInUse)
    }

    @Test func badStaleUnitFallsBack() {
        let (defaults, name) = fresh()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("years", forKey: SettingsKey.staleUnit)
        #expect(DiskWidgetSettings.read(from: defaults).staleAge.unit == .months)
    }

    @Test func baseFolderExpandsTilde() {
        let (defaults, name) = fresh()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("~/x", forKey: SettingsKey.baseFolder)
        #expect(DiskWidgetSettings.read(from: defaults).baseFolder.path == NSHomeDirectory() + "/x")
    }

    @Test func emptyBaseFolderFallsBackToDefault() {
        let (defaults, name) = fresh()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("", forKey: SettingsKey.baseFolder)
        #expect(DiskWidgetSettings.read(from: defaults).baseFolder.path == SettingsKey.defaultBaseFolder)
    }

    @Test func outOfRangeValuesClamp() {
        let (defaults, name) = fresh()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(99_999, forKey: SettingsKey.minNodeModulesMB)
        defaults.set(0, forKey: SettingsKey.staleValue)
        var s = DiskWidgetSettings.read(from: defaults)
        #expect(s.minNodeModulesBytes == 10_000 * 1_000_000)
        #expect(s.staleAge.value == 1)
        defaults.set(-5, forKey: SettingsKey.minNodeModulesMB)
        defaults.set(9_999, forKey: SettingsKey.staleValue)
        s = DiskWidgetSettings.read(from: defaults)
        #expect(s.minNodeModulesBytes == 0)
        #expect(s.staleAge.value == 365)
    }
}

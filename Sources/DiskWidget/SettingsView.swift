import DiskWidgetCore
import AppKit
import Observation
import SwiftUI

/// Settings state lives here (not in @State, which does not compile on this toolchain).
/// Every write goes to UserDefaults through `SettingsKey`, then tells the app model.
@MainActor @Observable
final class SettingsModel {
    var baseFolder: String
    var warningGB: Int
    var criticalGB: Int
    var refreshSeconds: Int
    var minNodeModulesMB: Int
    var staleValue: Int
    var staleUnit: AgeUnit
    var showImagesInUse: Bool
    var showBlockedWorktrees: Bool
    var openAtLogin: Bool
    var loginError: String?
    var checkUpdates: Bool

    @ObservationIgnored let app: AppModel

    init(app: AppModel) {
        self.app = app
        let d = UserDefaults.standard
        baseFolder = d.string(forKey: SettingsKey.baseFolder) ?? SettingsKey.defaultBaseFolder
        var warning = min(100, max(2, SettingsKey.int(SettingsKey.warningGB, default: SettingsKey.defaultWarningGB)))
        var critical = min(99, max(1, SettingsKey.int(SettingsKey.criticalGB, default: SettingsKey.defaultCriticalGB)))
        if critical >= warning { critical = warning - 1 }
        warning = max(warning, critical + 1)
        warningGB = warning
        criticalGB = critical
        let refresh = min(300, max(10, SettingsKey.int(SettingsKey.refreshSeconds, default: SettingsKey.defaultRefreshSeconds)))
        refreshSeconds = refresh
        minNodeModulesMB = app.minNodeModulesMB
        staleValue = app.staleAge.value
        staleUnit = app.staleAge.unit
        showImagesInUse = app.showImagesInUse
        showBlockedWorktrees = app.showBlockedWorktrees
        d.set(warning, forKey: SettingsKey.warningGB)
        d.set(critical, forKey: SettingsKey.criticalGB)
        d.set(refresh, forKey: SettingsKey.refreshSeconds)
        checkUpdates = SettingsKey.bool(SettingsKey.checkUpdates, default: true)
        openAtLogin = LoginItem.isEnabled
        d.set(openAtLogin, forKey: SettingsKey.openAtLogin)
    }

    /// Re-reads the real login state when the window opens.
    func syncLogin() {
        openAtLogin = LoginItem.isEnabled
        UserDefaults.standard.set(openAtLogin, forKey: SettingsKey.openAtLogin)
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: (baseFolder as NSString).expandingTildeInPath)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, url.path != baseFolder else { return }
        baseFolder = url.path
        UserDefaults.standard.set(url.path, forKey: SettingsKey.baseFolder)
        app.rescan()
    }

    /// Warning stays above critical: moving one pushes the other along.
    func setWarning(_ value: Int) {
        let v = min(100, max(2, value))
        warningGB = v
        if criticalGB >= v { criticalGB = v - 1 }
        saveThresholds()
    }

    func setCritical(_ value: Int) {
        let v = min(99, max(1, value))
        criticalGB = v
        if warningGB <= v { warningGB = v + 1 }
        saveThresholds()
    }

    private func saveThresholds() {
        let d = UserDefaults.standard
        d.set(warningGB, forKey: SettingsKey.warningGB)
        d.set(criticalGB, forKey: SettingsKey.criticalGB)
        app.refreshDisk()
    }

    func setRefresh(_ value: Int) {
        refreshSeconds = min(300, max(10, value))
        UserDefaults.standard.set(refreshSeconds, forKey: SettingsKey.refreshSeconds)
        app.rescheduleTimer()
    }

    func setMinNodeModules(_ value: Int) {
        minNodeModulesMB = min(10_000, max(0, value))
        UserDefaults.standard.set(minNodeModulesMB, forKey: SettingsKey.minNodeModulesMB)
        app.minNodeModulesMB = minNodeModulesMB
    }

    func setStale(value: Int? = nil, unit: AgeUnit? = nil) {
        if let value { staleValue = min(365, max(1, value)) }
        if let unit { staleUnit = unit }
        UserDefaults.standard.set(staleValue, forKey: SettingsKey.staleValue)
        UserDefaults.standard.set(staleUnit.rawValue, forKey: SettingsKey.staleUnit)
        app.staleAge = StaleAge(value: staleValue, unit: staleUnit)
    }

    func setShowImagesInUse(_ on: Bool) {
        showImagesInUse = on
        UserDefaults.standard.set(on, forKey: SettingsKey.showImagesInUse)
        app.showImagesInUse = on
    }

    func setCheckUpdates(_ on: Bool) {
        checkUpdates = on
        UserDefaults.standard.set(on, forKey: SettingsKey.checkUpdates)
        app.autoCheckForUpdatesIfDue()
    }

    func setShowBlockedWorktrees(_ on: Bool) {
        showBlockedWorktrees = on
        UserDefaults.standard.set(on, forKey: SettingsKey.showBlockedWorktrees)
        app.showBlockedWorktrees = on
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            try LoginItem.set(on)
            loginError = nil
        } catch {
            loginError = "Could not change open at login: \(error.localizedDescription)"
        }
        syncLogin()
    }
}

struct SettingsView: View {
    let settings: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent("Base folder") {
                    HStack {
                        Text(settings.baseFolder)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .help(settings.baseFolder)
                        Button("Choose...") { settings.chooseFolder() }
                    }
                }
            } footer: {
                footer("Scanned for node_modules and git worktrees.")
            }

            Section("Free space") {
                stepper("Warning below", "\(settings.warningGB) GB",
                        Binding(get: { settings.warningGB }, set: { settings.setWarning($0) }), 2...100)
                stepper("Critical below", "\(settings.criticalGB) GB",
                        Binding(get: { settings.criticalGB }, set: { settings.setCritical($0) }), 1...99)
                stepper("Refresh every", "\(settings.refreshSeconds) s",
                        Binding(get: { settings.refreshSeconds }, set: { settings.setRefresh($0) }), 10...300, step: 10)
            }

            Section("node_modules") {
                stepper("Hide folders under",
                        settings.minNodeModulesMB == 0 ? "off" : "\(settings.minNodeModulesMB) MB",
                        Binding(get: { settings.minNodeModulesMB }, set: { settings.setMinNodeModules($0) }), 0...1000, step: 10)
                LabeledContent("Not touched for") {
                    HStack {
                        Text("\(settings.staleValue)").monospacedDigit()
                        Stepper("", value: Binding(get: { settings.staleValue }, set: { settings.setStale(value: $0) }),
                                in: 1...365)
                            .labelsHidden()
                        Picker("", selection: Binding(get: { settings.staleUnit }, set: { settings.setStale(unit: $0) })) {
                            ForEach(AgeUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }

            Section {
                Toggle("Show Docker images in use", isOn: Binding(
                    get: { settings.showImagesInUse }, set: { settings.setShowImagesInUse($0) }))
                Toggle("Show worktrees that cannot be removed", isOn: Binding(
                    get: { settings.showBlockedWorktrees }, set: { settings.setShowBlockedWorktrees($0) }))
            } header: {
                Text("Panel")
            } footer: {
                footer("Images used by a container cannot be deleted. Worktrees with uncommitted changes, unpushed commits, a lock or an unknown status cannot be removed.")
            }

            Section {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { settings.checkUpdates }, set: { settings.setCheckUpdates($0) }))
                HStack {
                    Button("Check for updates") { settings.app.checkForUpdates(manual: true) }
                        .disabled(settings.app.checkingUpdate)
                    if settings.app.checkingUpdate { ProgressView().controlSize(.small) }
                    if let status = settings.app.updateStatus {
                        Text(status).foregroundStyle(.secondary)
                    }
                }
                if settings.app.availableUpdate != nil {
                    Button("Download") { settings.app.openUpdate() }
                }
            } header: {
                Text("Updates")
            } footer: {
                footer("Version \(settings.app.currentVersion). Checks github.com once a day.")
            }

            Section {
                Toggle("Open at login", isOn: Binding(get: { settings.openAtLogin }, set: { settings.setOpenAtLogin($0) }))
                if let error = settings.loginError {
                    NoticeText(text: error, font: .callout, lineLimit: nil)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { settings.syncLogin() }
    }

    /// A row with the label on the left and the value next to its stepper on the right.
    private func stepper(_ label: String, _ value: String, _ binding: Binding<Int>,
                         _ range: ClosedRange<Int>, step: Int = 1) -> some View {
        LabeledContent(label) {
            HStack {
                Text(value).monospacedDigit()
                Stepper("", value: binding, in: range, step: step).labelsHidden()
            }
        }
    }

    private func footer(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}

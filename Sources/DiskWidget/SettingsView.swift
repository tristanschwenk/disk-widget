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
    var openAtLogin: Bool
    var loginError: String?

    @ObservationIgnored private let app: AppModel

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
        d.set(warning, forKey: SettingsKey.warningGB)
        d.set(critical, forKey: SettingsKey.criticalGB)
        d.set(refresh, forKey: SettingsKey.refreshSeconds)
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
            LabeledContent("Base folder") {
                HStack {
                    Text(settings.baseFolder)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Button("Choose...") { settings.chooseFolder() }
                }
            }
            Stepper(
                "Warning below: \(settings.warningGB) GB",
                value: Binding(get: { settings.warningGB }, set: { settings.setWarning($0) }),
                in: 2...100
            )
            Stepper(
                "Critical below: \(settings.criticalGB) GB",
                value: Binding(get: { settings.criticalGB }, set: { settings.setCritical($0) }),
                in: 1...99
            )
            Stepper(
                "Refresh every: \(settings.refreshSeconds) s",
                value: Binding(get: { settings.refreshSeconds }, set: { settings.setRefresh($0) }),
                in: 10...300,
                step: 10
            )
            Stepper(
                settings.minNodeModulesMB == 0
                    ? "Show all node_modules"
                    : "Hide node_modules under: \(settings.minNodeModulesMB) MB",
                value: Binding(get: { settings.minNodeModulesMB }, set: { settings.setMinNodeModules($0) }),
                in: 0...1000,
                step: 10
            )
            LabeledContent("Not touched for") {
                HStack {
                    Stepper(
                        "\(settings.staleValue)",
                        value: Binding(get: { settings.staleValue }, set: { settings.setStale(value: $0) }),
                        in: 1...365
                    )
                    Picker("", selection: Binding(get: { settings.staleUnit }, set: { settings.setStale(unit: $0) })) {
                        ForEach(AgeUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            Toggle("Open at login", isOn: Binding(get: { settings.openAtLogin }, set: { settings.setOpenAtLogin($0) }))
            if let error = settings.loginError {
                NoticeText(text: error, font: .callout, lineLimit: nil)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { settings.syncLogin() }
    }
}

import ServiceManagement
import SwiftUI

/// One page, in the native grouped style.
struct SettingsView: View {
    @Environment(Store.self) private var store
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section(Localizer.shared.t("settings.general")) {
                Toggle(Localizer.shared.t("settings.open_at_login"), isOn: $launchAtLogin)
                Picker(Localizer.shared.t("settings.language"), selection: Binding(get: { Localizer.shared.selection }, set: { Localizer.shared.select($0) })) {
                    Text(Localizer.shared.t("language.system")).tag(Localizer.systemSelection)
                    ForEach(Language.all) { language in
                        Text(verbatim: language.name).tag(language.id)
                    }
                }
                    .onChange(of: launchAtLogin) { _, on in
                        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
            }

            Section {
                @Bindable var store = store
                LabeledContent(Localizer.shared.t("settings.tap_press_time")) {
                    HStack {
                        Slider(value: $store.minTapDuration, in: 0...0.4, step: 0.02)
                        Text(Localizer.shared.t("settings.tap_press_time.value", Int((store.minTapDuration * 1000).rounded())))
                            .monospacedDigit()
                            .frame(width: 52, alignment: .trailing)
                    }
                }
            } header: {
                Text(Localizer.shared.t("settings.gestures"))
            } footer: {
                Text(Localizer.shared.t("settings.tap_press_time.footer"))
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent(Localizer.shared.t("settings.accessibility")) {
                    if store.trusted {
                        Label(Localizer.shared.t("settings.accessibility.allowed"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.secondary)
                    } else {
                        Button(Localizer.shared.t("settings.accessibility.open_settings")) { openAccessibilitySettings() }
                    }
                }
                LabeledContent(Localizer.shared.t("settings.trackpads")) {
                    Button(Localizer.shared.t("settings.trackpads.reconnect")) { Multitouch.start() }
                }
            } header: {
                Text(Localizer.shared.t("settings.permissions"))
            } footer: {
                Text(Localizer.shared.t("settings.permissions.footer"))
                    .foregroundStyle(.secondary)
            }

            Section(Localizer.shared.t("settings.about")) {
                LabeledContent(Localizer.shared.t("settings.version"), value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .tint(Theme.accent)
        .frame(width: 440, height: 480)
        .onAppear { store.refreshTrust() }
    }
}

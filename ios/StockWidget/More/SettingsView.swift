import SwiftUI
import UserNotifications

enum SettingsAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "settings.appearance"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Applies the settings that affect the whole app. Attach once, at the app's root view.
struct AppSettingsModifier: ViewModifier {
    @AppStorage(SettingsAppearance.key) private var appearance = SettingsAppearance.system

    func body(content: Content) -> some View {
        content.preferredColorScheme(appearance.colorScheme)
    }
}

extension View {
    func appSettings() -> some View { modifier(AppSettingsModifier()) }
}

struct SettingsView: View {
    @AppStorage(SettingsAppearance.key) private var appearance = SettingsAppearance.system
    @Environment(\.scenePhase) private var scenePhase
    @State private var notifications: UNAuthorizationStatus?

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $appearance) {
                    ForEach(SettingsAppearance.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section {
                LabeledContent("Notifications", value: notificationsLabel)
                if notifications == .notDetermined {
                    Button("Allow notifications") {
                        Task {
                            _ = await Notifier.shared.requestPermission()
                            await loadNotifications()
                        }
                    }
                } else {
                    Button("Open notification settings") { open(UIApplication.openNotificationSettingsURLString) }
                }
            } header: {
                Text("Alerts")
            } footer: {
                Text(notifications == .denied
                     ? "Notifications are turned off for Stock Widget. Turn them on to get a notification when an alert triggers."
                     : "Get a notification when an alert triggers.")
            }

            Section {
                Button("Open Stock Widget in iOS Settings") { open(UIApplication.openSettingsURLString) }
            } footer: {
                Text("Background refresh and mobile data are set there.")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        // The permission can change in iOS Settings while the app is in the background.
        .task(id: scenePhase) { await loadNotifications() }
    }

    private var notificationsLabel: String {
        switch notifications {
        case .authorized, .provisional, .ephemeral: "On"
        case .denied: "Off"
        case .notDetermined: "Not asked yet"
        default: "…"
        }
    }

    private func loadNotifications() async {
        notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { UIApplication.shared.open(url) }
    }
}

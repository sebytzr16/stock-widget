import Foundation
import Security
import UIKit

/// The optional alert server (see /server): it watches prices around the clock and sends a push
/// the moment a level is crossed, which the app can't do itself once iOS suspends it.
@MainActor
enum PushServer {
    private static let addressKey = "push.address"
    private static let tokenKey = "push.token"
    private static let secretKey = "push.secret"

    static var address: String {
        get { UserDefaults.standard.string(forKey: addressKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: addressKey) }
    }

    /// Kept in the Keychain rather than in preferences.
    static var secret: String {
        get { Keychain.read(secretKey) ?? "" }
        set { Keychain.write(secretKey, newValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// This device's APNs token, as lowercase hex.
    static var deviceToken: String? {
        get { UserDefaults.standard.string(forKey: tokenKey) }
        set { UserDefaults.standard.set(newValue, forKey: tokenKey) }
    }

    static var hasSettings: Bool { baseURL != nil && !secret.isEmpty }

    private static var baseURL: URL? {
        guard let components = URLComponents(string: address), let scheme = components.scheme,
              ["http", "https"].contains(scheme), components.host?.isEmpty == false else { return nil }
        return components.url
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Replaces this device's alerts on the server. Returns the one-shot alerts that already fired there.
    static func sync(_ alerts: [AlertRule]) async throws -> [UUID] {
        guard let baseURL else { throw Failure(errorDescription: "Enter the server address, starting with https://") }
        guard let deviceToken else { throw Failure(errorDescription: "Waiting for this device's push token. Check that notifications are allowed.") }
        var request = URLRequest(url: baseURL.appending(path: "v1/devices/\(deviceToken)"))
        request.httpMethod = "PUT"
        request.timeoutInterval = 15
        request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        #if DEBUG
        let sandbox = true
        #else
        let sandbox = false
        #endif
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "sandbox": sandbox,
            "alerts": alerts.map { rule in
                ["id": rule.id.uuidString, "symbol": rule.symbol, "low": rule.low, "high": rule.high,
                 "step": rule.step, "repeats": rule.repeats, "enabled": rule.enabled] as [String: Any]
            },
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw Failure(errorDescription: code == 401 ? "The server rejected the secret." : "The server answered \(code).")
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["disabled"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
    }
}

enum Keychain {
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "io.github.sebytzr16.stockwidget",
         kSecAttrAccount as String: key]
    }

    static func read(_ key: String) -> String? {
        var query = query(key)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ key: String, _ value: String) {
        SecItemDelete(query(key) as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query(key)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(item as CFDictionary, nil)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        #if DEBUG
        // A development build can be pointed at an alert server when it is launched from a Mac
        // (devicectl --environment-variables), which saves typing a long secret on the phone.
        let environment = ProcessInfo.processInfo.environment
        if let address = environment["STOCKWIDGET_PUSH_ADDRESS"], let secret = environment["STOCKWIDGET_PUSH_SECRET"],
           !address.isEmpty, !secret.isEmpty {
            Task { @MainActor in
                PushServer.address = address
                PushServer.secret = secret
            }
        }
        #endif
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in
            PushServer.deviceToken = token
            await AppStore.shared.syncPush(force: true)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Task { @MainActor in
            if PushServer.hasSettings { AppStore.shared.pushState = .failed("This device can't register for push: \(error.localizedDescription)") }
        }
    }
}

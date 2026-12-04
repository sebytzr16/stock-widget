import Foundation

/// Reads everything the app stores into a `BackupArchive`, and puts an archive back.
@MainActor
enum BackupStore {
    /// Posted after a restore, so open screens can reload what they keep in memory.
    static let restoredNotification = Notification.Name("StockWidgetDataRestored")

    /// Preferences that belong in a backup. Everything else stays on the device, in particular
    /// the alert server address and this device's push token ("push.").
    static let preferencePrefixes = ["alerts.", "settings.", "chart.", "watchlists.", "exchange."]
    private static let keptSafetyCopies = 3
    // Keys AppStore saves under (they are private there).
    private static let alertsKey = "alerts.rules"
    private static let listsKey = "watchlists.lists"
    private static let activeListKey = "watchlists.active"

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static func snapshot() throws -> BackupArchive {
        var files: [String: Data] = [:]
        for url in try dataFiles() {
            guard let data = try? Data(contentsOf: url) else { throw BackupError.storage }
            files[url.lastPathComponent] = data
        }
        return try BackupArchive(createdAt: .now, appVersion: appVersion, files: files,
                                 preferences: savedPreferences(), symbols: SharedDefaults.symbols)
    }

    /// Replaces the app's data with the archive. The data from before is saved first; without
    /// that copy nothing is changed.
    static func restore(_ archive: BackupArchive) throws {
        let current = try snapshot()
        try saveSafetyCopy(current)
        do {
            try apply(archive)
        } catch {
            try? apply(current)
            throw BackupError.storage
        }
        // AppStore reloads on the notification too, but only a moment later. Reloading now means a
        // save that was already on its way can't write the old alerts back over the restored ones.
        AppStore.shared.reloadFromDisk()
        NotificationCenter.default.post(name: restoredNotification, object: nil)
    }

    // MARK: Safety copies

    private static var safetyDirectory: URL {
        // Next to the data folder, not inside it, so safety copies never end up in a backup.
        Storage.directory.deletingLastPathComponent()
            .appending(path: "StockWidgetSafetyCopies", directoryHint: .isDirectory)
    }

    /// Copies saved before earlier restores, newest first.
    static func safetyCopies() -> [BackupSafetyCopy] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: safetyDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.filter { $0.pathExtension == BackupContainer.fileExtension }
            .map { url in
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                return BackupSafetyCopy(url: url, date: date ?? .distantPast)
            }
            .sorted { $0.date > $1.date }
    }

    static func deleteSafetyCopy(_ copy: BackupSafetyCopy) {
        try? FileManager.default.removeItem(at: copy.url)
    }

    private static func saveSafetyCopy(_ archive: BackupArchive) throws {
        do {
            let data = try BackupContainer.encode(archive)
            try FileManager.default.createDirectory(at: safetyDirectory, withIntermediateDirectories: true)
            let name = "before-restore-\(Int(archive.createdAt.timeIntervalSince1970 * 1000)).\(BackupContainer.fileExtension)"
            try data.write(to: safetyDirectory.appending(path: name), options: [.atomic, .completeFileProtection])
        } catch {
            throw BackupError.storage
        }
        for old in safetyCopies().dropFirst(keptSafetyCopies) { deleteSafetyCopy(old) }
    }

    // MARK: Reading and writing the app's data

    private static func dataFiles() throws -> [URL] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: Storage.directory, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
        else { throw BackupError.storage }
        return urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
    }

    private static func isBackedUp(_ key: String) -> Bool {
        preferencePrefixes.contains { key.hasPrefix($0) }
    }

    private static func savedPreferences() -> [String: Any] {
        // Only what the app itself saved, not system-wide defaults.
        let all = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) }
            ?? UserDefaults.standard.dictionaryRepresentation()
        return all.filter { isBackedUp($0.key) }
    }

    private static func apply(_ archive: BackupArchive) throws {
        let manager = FileManager.default
        let directory = Storage.directory
        // Write every file to a staging folder first, so a full disk can't leave half a restore.
        let staging = directory.deletingLastPathComponent()
            .appending(path: "StockWidgetRestore-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        for (name, data) in archive.files {
            guard BackupContainer.isSafeFileName(name) else { throw BackupError.invalid }
            try data.write(to: staging.appending(path: name))
        }
        for url in try dataFiles() { try manager.removeItem(at: url) }
        for name in archive.files.keys {
            try manager.moveItem(at: staging.appending(path: name), to: directory.appending(path: name))
        }

        let defaults = UserDefaults.standard
        for key in savedPreferences().keys { defaults.removeObject(forKey: key) }
        // The prefix check also applies to what comes in: a backup file can't change other settings.
        for (key, value) in archive.preferenceValues where isBackedUp(key) { defaults.set(value, forKey: key) }

        // A backup made before the watchlist was ever changed has no saved lists, only the symbols.
        if defaults.data(forKey: listsKey) == nil {
            let list = Watchlist(id: Watchlist.defaultID, name: "Watchlist", symbols: archive.symbols)
            defaults.set(try JSONEncoder().encode([list]), forKey: listsKey)
            defaults.set(list.id, forKey: activeListKey)
        }
        // The price each alert last saw is as old as the backup; comparing a new price against it
        // would look like a crossing.
        if let data = defaults.data(forKey: alertsKey), var alerts = try? JSONDecoder().decode([AlertRule].self, from: data) {
            for index in alerts.indices { alerts[index].lastPrice = nil }
            defaults.set(try JSONEncoder().encode(alerts), forKey: alertsKey)
        }
    }
}

struct BackupSafetyCopy: Identifiable, Hashable {
    let url: URL
    let date: Date
    var id: URL { url }
}

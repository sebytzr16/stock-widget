import SwiftUI
import UniformTypeIdentifiers

/// Export everything the app stores to one file, and restore such a file.
struct BackupView: View {
    @State private var encrypt = true
    @State private var passphrase = ""
    @State private var repeated = ""
    @State private var busy = false
    @State private var status: BackupStatus?

    @State private var document: BackupDocument?
    @State private var exporting = false
    @State private var importing = false

    /// An encrypted file that was picked and is waiting for its passphrase.
    @State private var locked: Data?
    @State private var asksPassphrase = false
    @State private var unlockPassphrase = ""
    @State private var preview: BackupPreview?
    @State private var safetyCopies = BackupStore.safetyCopies()

    private var passphraseProblem: String? {
        guard encrypt else { return nil }
        if passphrase.count < BackupContainer.minPassphraseLength { return BackupError.weakPassphrase.message }
        if passphrase != repeated { return "The passphrases do not match." }
        return nil
    }

    var body: some View {
        Form {
            Section {
                Toggle("Encrypt backup", isOn: $encrypt)
                if encrypt {
                    SecureField("Passphrase", text: $passphrase)
                        .textContentType(.newPassword)
                    SecureField("Repeat passphrase", text: $repeated)
                        .textContentType(.newPassword)
                    if let passphraseProblem, !passphrase.isEmpty {
                        Text(passphraseProblem).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Button("Export backup", systemImage: "square.and.arrow.up", action: export)
                    .disabled(busy || passphraseProblem != nil)
            } header: {
                Text("Export")
            } footer: {
                Text("This backup contains your watchlist, alerts, settings and other personal app data, such as holdings and transactions. Export only if you agree to save that data to the location you choose. "
                     + (encrypt
                        ? "A passphrase protects this exported file. Stock Widget never saves it, and a forgotten passphrase cannot be recovered."
                        : "Without a passphrase, anyone who gets the file can read it.")
                     + " The alert server address and secret are not included.")
            }

            Section {
                Button("Import backup", systemImage: "square.and.arrow.down") { importing = true }
                    .disabled(busy)
            } header: {
                Text("Restore")
            } footer: {
                Text("You see what is in the file before anything is replaced.")
            }

            if busy || status != nil {
                Section {
                    if busy {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Working on backup…")
                        }
                    } else if let status {
                        Label(status.text, systemImage: status.failed ? "exclamationmark.triangle" : "checkmark.circle")
                            .foregroundStyle(status.failed ? .orange : .green)
                    }
                }
            }

            if !safetyCopies.isEmpty {
                Section {
                    ForEach(safetyCopies) { copy in
                        Button {
                            open(copy)
                        } label: {
                            LabeledContent("Data before restore", value: copy.date.formatted(date: .abbreviated, time: .shortened))
                        }
                        .tint(.primary)
                        .disabled(busy)
                    }
                    .onDelete { offsets in
                        for index in offsets { BackupStore.deleteSafetyCopy(safetyCopies[index]) }
                        safetyCopies = BackupStore.safetyCopies()
                    }
                } header: {
                    Text("Safety copies")
                } footer: {
                    Text("Saved on this device, unencrypted in the app's private storage, each time you restore. Tap one to go back to it; swipe to delete it.")
                }
            }
        }
        .navigationTitle("Backup & restore")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: document, contentType: BackupDocument.contentType,
                      defaultFilename: BackupDocument.defaultName()) { result in
            document = nil
            switch result {
            case .success:
                passphrase = ""
                repeated = ""
                status = BackupStatus(text: "Backup exported.", failed: false)
            case .failure:
                status = BackupStatus(text: "Export failed. A partial backup file may remain in the selected location. Delete it there if present.", failed: true)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else {
                if case .failure = result { status = BackupStatus(BackupError.storage) }
                return
            }
            read(url)
        }
        .alert("Unlock backup", isPresented: $asksPassphrase) {
            SecureField("Passphrase", text: $unlockPassphrase)
            Button("Unlock") {
                if let locked { decode(locked, passphrase: unlockPassphrase) }
                unlockPassphrase = ""
                locked = nil
            }
            Button("Cancel", role: .cancel) {
                unlockPassphrase = ""
                locked = nil
            }
        } message: {
            Text("This backup is encrypted. Enter the passphrase it was exported with.")
        }
        .sheet(item: $preview) { preview in
            BackupPreviewView(preview: preview) { restore(preview.archive) }
        }
    }

    private func export() {
        status = nil
        // Alerts are saved a moment after they change; make sure the latest are on disk.
        AppStore.shared.saveAlerts()
        let archive: BackupArchive
        do { archive = try BackupStore.snapshot() } catch {
            status = BackupStatus(error)
            return
        }
        let secret = encrypt ? passphrase : nil
        busy = true
        Task {
            do {
                // Deriving the key takes a moment on purpose; keep it off the main thread.
                let data = try await Task.detached { try BackupContainer.encode(archive, passphrase: secret) }.value
                document = BackupDocument(data: data)
                exporting = true
            } catch {
                status = BackupStatus(error)
            }
            busy = false
        }
    }

    private func read(_ url: URL) {
        status = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > BackupContainer.maxBytes {
            status = BackupStatus(BackupError.tooLarge)
            return
        }
        guard let data = try? Data(contentsOf: url) else {
            status = BackupStatus(BackupError.storage)
            return
        }
        open(data)
    }

    private func open(_ copy: BackupSafetyCopy) {
        status = nil
        guard let data = try? Data(contentsOf: copy.url) else {
            status = BackupStatus(BackupError.storage)
            return
        }
        open(data)
    }

    private func open(_ data: Data) {
        do {
            if try BackupContainer.isEncrypted(data) {
                locked = data
                asksPassphrase = true
            } else {
                decode(data, passphrase: nil)
            }
        } catch {
            status = BackupStatus(error)
        }
    }

    private func decode(_ data: Data, passphrase: String?) {
        busy = true
        Task {
            do {
                let archive = try await Task.detached { try BackupContainer.decode(data, passphrase: passphrase) }.value
                preview = BackupPreview(archive: archive)
            } catch {
                status = BackupStatus(error)
            }
            busy = false
        }
    }

    private func restore(_ archive: BackupArchive) {
        do {
            try BackupStore.restore(archive)
            status = BackupStatus(text: "Backup restored. A safety copy was saved on this device. If a screen still shows the old data, close and reopen the app.", failed: false)
        } catch {
            status = BackupStatus(error)
        }
        safetyCopies = BackupStore.safetyCopies()
    }
}

private struct BackupStatus {
    let text: String
    let failed: Bool

    init(text: String, failed: Bool) {
        self.text = text
        self.failed = failed
    }

    init(_ error: Error) {
        self.init(text: (error as? BackupError ?? .storage).message, failed: true)
    }
}

private struct BackupPreview: Identifiable {
    let id = UUID()
    let archive: BackupArchive
}

/// What a backup contains, shown before anything is replaced.
private struct BackupPreviewView: View {
    let preview: BackupPreview
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let archive = preview.archive
        NavigationStack {
            List {
                Section {
                    LabeledContent("Backup date", value: archive.createdAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("App version", value: archive.appVersion)
                }
                Section("In this backup") {
                    LabeledContent("Watchlist symbols", value: archive.symbols.count.formatted())
                    LabeledContent("Saved settings and alerts", value: archive.preferenceValues.count.formatted())
                    ForEach(archive.files.keys.sorted(), id: \.self) { name in
                        LabeledContent(name, value: (archive.files[name]?.count ?? 0)
                            .formatted(.byteCount(style: .file)))
                    }
                }
                Section {
                    Button("Confirm restore", role: .destructive) {
                        onConfirm()
                        dismiss()
                    }
                } footer: {
                    Text("Restore will replace your current app data. A safety copy will be saved in private app storage.")
                }
            }
            .navigationTitle("Restore preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

struct BackupDocument: FileDocument {
    static let contentType = UTType(filenameExtension: BackupContainer.fileExtension, conformingTo: .data) ?? .data
    static let readableContentTypes = [contentType, UTType.data]

    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw BackupError.storage }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    static func defaultName() -> String {
        "StockWidget-\(Date.now.formatted(.iso8601.year().month().day()))"
    }
}

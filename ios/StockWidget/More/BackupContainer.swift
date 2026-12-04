import Foundation
import CryptoKit
import CommonCrypto

/// What a backup file holds: the app's data files, its saved preferences and the watchlist.
struct BackupArchive: Sendable {
    var createdAt: Date
    var appVersion: String
    /// File name → contents, for every data file the app keeps.
    var files: [String: Data]
    /// The saved preferences as a property list dictionary, serialized so the archive stays a
    /// plain value that can cross threads.
    var preferences: Data
    var symbols: [String]

    init(createdAt: Date, appVersion: String, files: [String: Data], preferences: [String: Any], symbols: [String]) throws {
        self.createdAt = createdAt
        self.appVersion = appVersion
        self.files = files
        self.symbols = symbols
        guard PropertyListSerialization.propertyList(preferences, isValidFor: .binary),
              let data = try? PropertyListSerialization.data(fromPropertyList: preferences, format: .binary, options: 0)
        else { throw BackupError.storage }
        self.preferences = data
    }

    var preferenceValues: [String: Any] {
        (try? PropertyListSerialization.propertyList(from: preferences, format: nil)) as? [String: Any] ?? [:]
    }
}

enum BackupError: Error, Equatable {
    case invalid, version, tooLarge, authentication, storage, weakPassphrase

    var message: String {
        switch self {
        case .invalid: "This file does not match the Stock Widget backup format."
        case .version: "This app version cannot restore this data."
        case .tooLarge: "This backup exceeds the supported size."
        case .authentication: "The passphrase is incorrect or the encrypted backup was damaged."
        case .storage: "Could not access the backup or app data."
        case .weakPassphrase: "Use a passphrase with at least \(BackupContainer.minPassphraseLength) characters."
        }
    }
}

/// The backup file format.
///
/// Every file starts with a 38-byte header: "SWBK", a version byte and a kind byte, then
/// - plain (kind 0): the SHA-256 of the payload, so damage and truncation are noticed;
/// - encrypted (kind 1): the PBKDF2 iteration count (4 bytes, big endian), a 16-byte salt and a
///   12-byte nonce. The payload is sealed with AES-256-GCM and the header is authenticated with it.
/// The payload is a binary property list.
enum BackupContainer {
    static let fileExtension = "swbackup"
    static let minPassphraseLength = 15
    static let maxBytes = 64 * 1024 * 1024
    static let defaultIterations: UInt32 = 600_000

    private static let magic = Data("SWBK".utf8)
    private static let version: UInt8 = 1
    private static let plainKind: UInt8 = 0
    private static let encryptedKind: UInt8 = 1
    private static let headerLength = 38
    private static let saltLength = 16
    private static let nonceLength = 12
    private static let tagLength = 16
    private static let payloadFormat = "stockwidget-ios-backup"
    // Files from this app always use the default; the range only stops a crafted file from
    // asking for a pointless or endless key derivation.
    private static let iterationRange: ClosedRange<UInt32> = 100_000...5_000_000

    static func encode(_ archive: BackupArchive, passphrase: String? = nil,
                       iterations: UInt32 = defaultIterations) throws -> Data {
        let payload = try self.payload(archive)
        var out = magic
        out.append(version)
        guard let passphrase else {
            out.append(plainKind)
            out.append(contentsOf: SHA256.hash(data: payload))
            out.append(payload)
            return try checkedSize(out)
        }
        guard passphrase.count >= minPassphraseLength else { throw BackupError.weakPassphrase }
        guard iterationRange.contains(iterations) else { throw BackupError.invalid }
        out.append(encryptedKind)
        withUnsafeBytes(of: iterations.bigEndian) { out.append(contentsOf: $0) }
        let salt = randomBytes(saltLength)
        out.append(salt)
        let nonce = AES.GCM.Nonce()
        out.append(contentsOf: nonce)
        let key = try deriveKey(passphrase, salt: salt, iterations: iterations)
        guard let sealed = try? AES.GCM.seal(payload, using: key, nonce: nonce, authenticating: out) else {
            throw BackupError.storage
        }
        out.append(sealed.ciphertext)
        out.append(sealed.tag)
        return try checkedSize(out)
    }

    /// Whether the file needs a passphrase. Throws if it is not a backup this version can read.
    static func isEncrypted(_ data: Data) throws -> Bool {
        try kind(of: data) == encryptedKind
    }

    static func decode(_ data: Data, passphrase: String? = nil) throws -> BackupArchive {
        let data = Data(data)   // re-based so offsets start at zero
        let kind = try kind(of: data)
        let header = data.prefix(headerLength)
        let body = data.dropFirst(headerLength)
        if kind == plainKind {
            guard Data(SHA256.hash(data: body)) == header.suffix(32) else { throw BackupError.invalid }
            return try archive(from: Data(body))
        }
        guard let passphrase, !passphrase.isEmpty else { throw BackupError.authentication }
        let iterations = header.dropFirst(6).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard iterationRange.contains(iterations), body.count >= tagLength else { throw BackupError.invalid }
        let salt = Data(header.dropFirst(10).prefix(saltLength))
        let key = try deriveKey(passphrase, salt: salt, iterations: iterations)
        guard let nonce = try? AES.GCM.Nonce(data: header.suffix(nonceLength)),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: body.dropLast(tagLength), tag: body.suffix(tagLength)),
              let payload = try? AES.GCM.open(box, using: key, authenticating: header)
        else { throw BackupError.authentication }
        return try archive(from: payload)
    }

    private static func kind(of data: Data) throws -> UInt8 {
        guard data.count <= maxBytes else { throw BackupError.tooLarge }
        guard data.count >= headerLength, data.prefix(magic.count) == magic else { throw BackupError.invalid }
        let bytes = [UInt8](data.prefix(6))
        guard bytes[4] == version else { throw BackupError.version }
        guard bytes[5] == plainKind || bytes[5] == encryptedKind else { throw BackupError.invalid }
        return bytes[5]
    }

    private static func checkedSize(_ data: Data) throws -> Data {
        guard data.count <= maxBytes else { throw BackupError.tooLarge }
        return data
    }

    private static func payload(_ archive: BackupArchive) throws -> Data {
        let root: [String: Any] = [
            "format": payloadFormat,
            "createdAt": archive.createdAt,
            "appVersion": archive.appVersion,
            "files": archive.files,
            "preferences": archive.preferences,
            "symbols": archive.symbols,
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0) else {
            throw BackupError.storage
        }
        return data
    }

    private static func archive(from payload: Data) throws -> BackupArchive {
        guard let root = (try? PropertyListSerialization.propertyList(from: payload, format: nil)) as? [String: Any],
              root["format"] as? String == payloadFormat,
              let createdAt = root["createdAt"] as? Date,
              let appVersion = root["appVersion"] as? String,
              let files = root["files"] as? [String: Data],
              let preferences = root["preferences"] as? Data,
              let values = (try? PropertyListSerialization.propertyList(from: preferences, format: nil)) as? [String: Any],
              let symbols = root["symbols"] as? [String],
              files.keys.allSatisfy(isSafeFileName)
        else { throw BackupError.invalid }
        return try BackupArchive(createdAt: createdAt, appVersion: appVersion, files: files,
                                 preferences: values, symbols: symbols)
    }

    /// A restored file must land directly in the app's data folder, never somewhere else.
    static func isSafeFileName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && !name.hasPrefix(".")
            && !name.contains("/") && !name.contains("\0")
    }

    private static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// PBKDF2-HMAC-SHA256: deliberately slow, so guessing passphrases against a stolen file is costly.
    private static func deriveKey(_ passphrase: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        // The same passphrase can be typed as different byte sequences (é as one character or two).
        let password = Array(passphrase.precomposedStringWithCanonicalMapping.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = password.withUnsafeBufferPointer { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    UnsafeRawPointer(passwordBytes.baseAddress)?.assumingMemoryBound(to: CChar.self), password.count,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                    &derived, derived.count)
            }
        }
        guard status == kCCSuccess else { throw BackupError.storage }
        return SymmetricKey(data: derived)
    }
}

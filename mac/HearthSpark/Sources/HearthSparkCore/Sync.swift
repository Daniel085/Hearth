import CryptoKit
import Foundation

// Keeping Hearth up to date from the Mac, through iCloud Drive, without anyone else
// being able to read it — not Hearth's developers, not Apple.
//
// Opt-in on both devices. Two files live in a "Hearth Sync" folder in iCloud Drive,
// both encrypted with a key that exists only in the Keychains of the user's Mac and
// iPhone (it travels once, inside a Spark file sent by AirDrop):
//
//   roster.hearthsync  Hearth → Spark: who to watch. Opaque per-person IDs and salted
//                      hashes of their numbers and emails. No names.
//   report.hearthsync  Spark → Hearth: for each ID, the day of the most recent contact
//                      Spark can see. Nothing else — no channel, no counts.
//
// Spark writes a file; macOS syncs it. Spark itself still opens no network connection.

public enum HearthSync {
    public static let folderName = "Hearth Sync"
    public static let rosterFile = "roster.hearthsync"
    public static let reportFile = "report.hearthsync"

    /// The user's iCloud Drive "Hearth Sync" folder on a Mac.
    public static var macFolder: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    // MARK: Key

    /// A fresh 256-bit key, as base64 for carrying in a Spark file and storing.
    public static func newKey() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
    }

    static func key(_ base64: String) throws -> SymmetricKey {
        guard let data = Data(base64Encoded: base64), data.count == 32 else { throw SyncError.badKey }
        return SymmetricKey(data: data)
    }

    // MARK: Sealing

    /// AES-GCM: confidential and tamper-evident. A file sealed with another key, or
    /// altered in transit, fails to open rather than yielding garbage.
    public static func seal<T: Encodable>(_ value: T, key base64: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let box = try AES.GCM.seal(try encoder.encode(value), using: try key(base64))
        guard let combined = box.combined else { throw SyncError.sealFailed }
        return combined
    }

    public static func open<T: Decodable>(_ type: T.Type, from data: Data, key base64: String) throws -> T {
        let box: AES.GCM.SealedBox
        do { box = try AES.GCM.SealedBox(combined: data) } catch { throw SyncError.unreadable }
        let plain: Data
        do { plain = try AES.GCM.open(box, using: try key(base64)) } catch { throw SyncError.wrongKey }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: plain)
    }

    // MARK: Days

    /// "2026-12-17" in the given calendar's time zone.
    public static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Noon on that day, so time zones never tip it into the next or previous day.
    public static func date(fromDay day: String, calendar: Calendar = .current) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

public enum SyncError: LocalizedError, Equatable {
    case badKey, sealFailed, unreadable, wrongKey

    public var errorDescription: String? {
        switch self {
        case .badKey: "The sync key is damaged. Turn sync off and on again, then send a new Spark file."
        case .sealFailed: "Couldn't encrypt the sync file."
        case .unreadable: "The sync file is damaged or not a Hearth sync file."
        case .wrongKey: "The sync file was made with a different key. Send a new Spark file from your Mac to pair again."
        }
    }
}

/// Hearth → Spark: the people to watch.
public struct SyncRoster: Codable, Equatable, Sendable {
    public var version = 1
    /// Random per roster, so the same number hashes differently each time.
    public var salt: String
    public var people: [Entry]

    public struct Entry: Codable, Equatable, Sendable {
        /// Hearth's own random ID for the person. Meaningless to anyone else.
        public var id: String
        /// `MatchKey.hash(handle, salt:)` for each of their numbers and emails.
        public var keys: [String]

        public init(id: String, keys: [String]) {
            self.id = id
            self.keys = keys
        }
    }

    public init(salt: String, people: [Entry]) {
        self.salt = salt
        self.people = people
    }
}

/// Spark → Hearth: the most recent contact day per person.
public struct SyncReport: Codable, Equatable, Sendable {
    public var version = 1
    public var generatedAt: Date
    /// Roster ID → "YYYY-MM-DD". People with no contact Spark can see are left out.
    public var lastContact: [String: String]

    public init(generatedAt: Date, lastContact: [String: String]) {
        self.generatedAt = generatedAt
        self.lastContact = lastContact
    }
}

/// The sync key in this device's Keychain. Never synced to iCloud Keychain: it moves
/// between the user's own devices only inside a Spark file they send by AirDrop.
public enum SyncKeychain {
    static let service = "com.danielororke.Hearth.sync"
    static let account = "sync-key"

    public static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func save(_ key: String) -> Bool {
        delete()
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(key.utf8),
            kSecAttrSynchronizable as String: false,
            // Readable by the background job after the first unlock, never exported.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    public static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

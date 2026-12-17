import Contacts
import Foundation

/// Hearth's half of "Keep Hearth up to date" with Hearth Spark on the Mac.
///
/// Opt-in: does nothing until the Mac has sent its key (inside a Spark file) and the
/// user has chosen the "Hearth Sync" folder in iCloud Drive. Then, each time Hearth
/// comes to the front, it writes an encrypted list of who to watch and reads the Mac's
/// encrypted report back. See docs/hearth-spark-privacy.md.
@MainActor
enum MacSyncClient {
    private static let bookmarkKey = "macSync.folderBookmark"
    private static let lastSyncKey = "macSync.lastSync"

    static var isPaired: Bool { SyncKeychain.read() != nil }
    static var hasFolder: Bool { UserDefaults.standard.data(forKey: bookmarkKey) != nil }
    static var isActive: Bool { isPaired && hasFolder }
    static var lastSync: Date? { UserDefaults.standard.object(forKey: lastSyncKey) as? Date }

    static func pair(key: String) {
        SyncKeychain.save(key)
    }

    /// Remembers the folder the user picked. iOS only lets an app back into a folder
    /// the user chose, through a security-scoped bookmark.
    static func setFolder(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
    }

    /// Turns sync off on this phone: removes Hearth's list from iCloud Drive, then
    /// forgets the key and the folder.
    static func turnOff() {
        if let folder = resolveFolder() {
            let scoped = folder.startAccessingSecurityScopedResource()
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(HearthSync.rosterFile))
            if scoped { folder.stopAccessingSecurityScopedResource() }
        }
        SyncKeychain.delete()
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: lastSyncKey)
    }

    enum Outcome: Equatable {
        case inactive
        case updated(Int)
        case failed(String)
    }

    /// One round: write the roster, apply the report if there is one.
    @discardableResult
    static func sync(store: PersonStore, now: Date = Date()) async -> Outcome {
        guard let key = SyncKeychain.read(), let folder = resolveFolder() else { return .inactive }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        do {
            let roster = makeRoster(store: store)
            let sealed = try HearthSync.seal(roster, key: key)
            try await coordinatedWrite(sealed, to: folder.appendingPathComponent(HearthSync.rosterFile))

            var updated = 0
            if let data = await coordinatedRead(folder.appendingPathComponent(HearthSync.reportFile)) {
                let report = try HearthSync.open(SyncReport.self, from: data, key: key)
                updated = store.applyMacSync(report, now: now)
            }
            UserDefaults.standard.set(now, forKey: lastSyncKey)
            return .updated(updated)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: Roster

    /// Everyone in Hearth who is linked to a contact, as Hearth's random ID plus salted
    /// hashes of their numbers and emails. People without a linked contact have no
    /// numbers to match, so they can't be watched.
    static func makeRoster(store: PersonStore) -> SyncRoster {
        let contacts = CNContactStore()
        let keys = [CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        let people: [(id: UUID, handles: [String])] = store.allPeople().compactMap { person in
            guard let identifier = person.contactIdentifier,
                  let contact = try? contacts.unifiedContact(withIdentifier: identifier, keysToFetch: keys)
            else { return nil }
            let handles = (contact.phoneNumbers.map(\.value.stringValue)
                + contact.emailAddresses.map { $0.value as String }).compactMap(Handle.normalize)
            return handles.isEmpty ? nil : (person.id, handles)
        }
        return roster(for: people)
    }

    /// Pure, for tests: a fresh salt every time, so the list never looks the same twice.
    nonisolated static func roster(for people: [(id: UUID, handles: [String])], salt: String = MatchKey.newSalt()) -> SyncRoster {
        SyncRoster(salt: salt, people: people.map { person in
            SyncRoster.Entry(
                id: person.id.uuidString,
                // Sorted by hash, so the order says nothing about the numbers.
                keys: Set(person.handles).map { MatchKey.hash($0, salt: salt) }.sorted()
            )
        })
    }

    // MARK: Files

    private static func resolveFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: bookmarkKey)
        }
        return url
    }

    /// iCloud Drive files may not be downloaded yet; a coordinated read waits for them.
    private nonisolated static func coordinatedRead(_ url: URL) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var result: Data?
                var error: NSError?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { readURL in
                    result = try? Data(contentsOf: readURL)
                }
                continuation.resume(returning: result)
            }
        }
    }

    private nonisolated static func coordinatedWrite(_ data: Data, to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                var coordinationError: NSError?
                var writeError: Error?
                NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { writeURL in
                    do { try data.write(to: writeURL, options: .atomic) } catch { writeError = error }
                }
                if let error = coordinationError ?? writeError {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}

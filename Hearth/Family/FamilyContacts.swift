import Contacts
import Foundation

/// Reads and saves family details on the user's real contact cards.
///
/// Every save changes only the one related name or date being edited, through a
/// `CNSaveRequest` on a fresh copy of the card, so anything else on it — and edits
/// made elsewhere since — are left as they are.
@MainActor
final class FamilyContacts {
    enum Failure: LocalizedError {
        case noAccess
        case cardMissing

        var errorDescription: String? {
            switch self {
            case .noAccess:
                "Hearth needs access to Contacts to keep family details on people's cards. You can allow it in Settings → Privacy & Security → Contacts."
            case .cardMissing:
                "This person's contact card couldn't be found. It may have been deleted, or it isn't among the contacts Hearth can see."
            }
        }
    }

    private let store = CNContactStore()

    var status: CNAuthorizationStatus { CNContactStore.authorizationStatus(for: .contacts) }

    var canAccess: Bool {
        #if os(iOS)
        status == .authorized || status == .limited
        #else
        status == .authorized
        #endif
    }

    /// iOS lets people share only chosen contacts with an app. Hearth then can't see a
    /// relative's own card unless it was shared too, so it can't tell whether their
    /// birthday belongs there — and must ask rather than guess.
    var isLimited: Bool {
        #if os(iOS)
        status == .limited
        #else
        false
        #endif
    }

    func requestAccess() async -> Bool {
        guard status == .notDetermined else { return canAccess }
        return (try? await store.requestAccess(for: .contacts)) ?? false
    }

    // MARK: Reading

    /// Family on the card with this identifier, or nil if it can't be read.
    func details(for identifier: String) -> FamilyDetails? {
        guard canAccess, let contact = card(identifier) else { return nil }
        return FamilyCard.read(contact) { name in self.relativeCard(named: name, near: contact) }
    }

    /// The person's own first name as written on their card.
    func givenName(for identifier: String) -> String? {
        card(identifier)?.givenName
    }

    // MARK: Writing

    func save(_ member: FamilyMember, replacing old: FamilyMember?, for identifier: String) throws {
        guard canAccess else { throw Failure.noAccess }
        guard let contact = card(identifier)?.mutableCopy() as? CNMutableContact else { throw Failure.cardMissing }

        // A relative with their own card keeps their birthday there, where Apple's
        // Birthdays calendar and other apps already look for it.
        let ownCard = relativeCard(named: member.name, near: contact)
        let request = CNSaveRequest()
        if let ownCard, let birthday = member.birthday,
           let mutable = ownCard.mutableCopy() as? CNMutableContact,
           mutable.birthday != birthday {
            mutable.birthday = birthday
            request.update(mutable)
        }

        FamilyCard.save(member, replacing: old, birthdayOnOwnCard: ownCard != nil, on: contact)
        request.update(contact)
        try store.execute(request)
    }

    func remove(_ member: FamilyMember, for identifier: String) throws {
        guard canAccess else { throw Failure.noAccess }
        guard let contact = card(identifier)?.mutableCopy() as? CNMutableContact else { throw Failure.cardMissing }
        // Removes the relationship from this card only. A relative's own card is theirs
        // and is never deleted or changed by removing them here.
        FamilyCard.remove(member, from: contact)
        let request = CNSaveRequest()
        request.update(contact)
        try store.execute(request)
    }

    func setAnniversary(_ date: DateComponents?, for identifier: String) throws {
        guard canAccess else { throw Failure.noAccess }
        guard let contact = card(identifier)?.mutableCopy() as? CNMutableContact else { throw Failure.cardMissing }
        FamilyCard.setAnniversary(date, on: contact)
        let request = CNSaveRequest()
        request.update(contact)
        try store.execute(request)
    }

    // MARK: Lookup

    private func card(_ identifier: String) -> CNContact? {
        try? store.unifiedContact(withIdentifier: identifier, keysToFetch: FamilyCard.keys)
    }

    /// A relative's own card, if there's exactly one that fits.
    ///
    /// "Ava Doe" matches a card with that full name. A first name alone ("Ava") matches
    /// a card with that first name *and* the person's surname. Anything ambiguous —
    /// two Avas, or a common first name with no surname to go on — matches nothing,
    /// so Hearth never reads or writes the wrong person's birthday.
    private func relativeCard(named name: String, near person: CNContact) -> CNContact? {
        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactBirthdayKey as CNKeyDescriptor,
        ]
        let predicate = CNContact.predicateForContacts(matchingName: name)
        guard let found = try? store.unifiedContacts(matching: predicate, keysToFetch: keys) else { return nil }

        let wanted = name.lowercased()
        let candidates = found.filter { card in
            guard card.identifier != person.identifier else { return false }
            let full = "\(card.givenName) \(card.familyName)".trimmingCharacters(in: .whitespaces).lowercased()
            if wanted.contains(" ") { return full == wanted }
            return card.givenName.lowercased() == wanted
                && !person.familyName.isEmpty
                && card.familyName.caseInsensitiveCompare(person.familyName) == .orderedSame
        }
        return candidates.count == 1 ? candidates[0] : nil
    }
}

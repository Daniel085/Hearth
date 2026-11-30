import Contacts
import Foundation

/// The people around someone — partner, children, parents — and the dates that come
/// with them, read from and written to that person's card in Apple Contacts.
///
/// Contacts is the source of truth. Hearth stores no family data of its own: it reads
/// the card each time, so edits made here sync through iCloud and appear in the Contacts
/// app, and edits made there appear here. Apple's card already has the right fields:
///
/// - **Related names** (`contactRelations`): "wife: Priya", "daughter: Ava".
/// - **Labeled dates** (`dates`): the anniversary, under Apple's own anniversary label.
///
/// Apple has no field for a *relative's* birthday. If the relative has their own card,
/// their birthday lives there. Otherwise Hearth saves a labeled date on this card named
/// "Ava's birthday", which the Contacts app shows like any other date.
struct FamilyDetails: Equatable, Sendable {
    var members: [FamilyMember] = []
    /// Month and day, and the year when known.
    var anniversary: DateComponents?

    var isEmpty: Bool { members.isEmpty && anniversary == nil }

    /// Partner's first name, for "Sam & Priya's anniversary".
    var partnerName: String? {
        members.first { $0.role?.isPartner == true }?.name
    }
}

struct FamilyMember: Equatable, Hashable, Identifiable, Sendable {
    var name: String
    /// Nil for a relation label Hearth doesn't model ("friend", a custom label).
    var role: FamilyRole?
    /// The label exactly as stored on the card, so edits never rewrite it needlessly.
    var label: String?
    var birthday: DateComponents?
    /// Set when the birthday comes from the relative's own contact card.
    var ownCardIdentifier: String?

    var id: String { "\(label ?? "")|\(name.lowercased())" }

    /// "wife", "daughter", or the card's own label, for display.
    var relationship: String {
        if let role { return role.noun }
        guard let label else { return "family" }
        return CNLabeledValue<CNContactRelation>.localizedString(forLabel: label).lowercased()
    }
}

/// The relationships Hearth offers when adding someone. Each maps to Apple's own label,
/// so the Contacts app shows it in the user's language.
enum FamilyRole: String, CaseIterable, Identifiable, Sendable {
    case wife, husband, partner, daughter, son, child, mother, father, sister, brother

    var id: String { rawValue }

    var label: String {
        switch self {
        case .wife: CNLabelContactRelationWife
        case .husband: CNLabelContactRelationHusband
        case .partner: CNLabelContactRelationPartner
        case .daughter: CNLabelContactRelationDaughter
        case .son: CNLabelContactRelationSon
        case .child: CNLabelContactRelationChild
        case .mother: CNLabelContactRelationMother
        case .father: CNLabelContactRelationFather
        case .sister: CNLabelContactRelationSister
        case .brother: CNLabelContactRelationBrother
        }
    }

    /// Lowercase, for sentences: "Sam's daughter Ava".
    var noun: String { rawValue }

    var title: String { rawValue.capitalized }

    var isPartner: Bool { [.wife, .husband, .partner].contains(self) }

    /// Reads a stored label. "Spouse" counts as a partner; anything else unknown is nil.
    init?(label: String) {
        if let match = Self.allCases.first(where: { $0.label == label }) {
            self = match
        } else if label == CNLabelContactRelationSpouse {
            self = .partner
        } else {
            return nil
        }
    }
}

// MARK: - Reading and writing a card

enum FamilyCard {

    /// Keys to fetch on the person's card, for both reading and saving.
    static let keys: [CNKeyDescriptor] = [
        CNContactIdentifierKey as CNKeyDescriptor,
        CNContactGivenNameKey as CNKeyDescriptor,
        CNContactFamilyNameKey as CNKeyDescriptor,
        CNContactRelationsKey as CNKeyDescriptor,
        CNContactDatesKey as CNKeyDescriptor,
    ]

    /// The label for a relative's birthday saved on this card.
    static func birthdayLabel(for name: String) -> String { "\(name)'s birthday" }

    /// Reads family from a card. `relativeCard` finds a relative's own card by name, if
    /// they have exactly one.
    static func read(_ contact: CNContact, relativeCard: (String) -> CNContact? = { _ in nil }) -> FamilyDetails {
        var details = FamilyDetails()
        for relation in contact.contactRelations {
            let name = relation.value.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            var member = FamilyMember(
                name: name,
                role: relation.label.flatMap(FamilyRole.init(label:)),
                label: relation.label
            )
            if let date = labeledBirthday(for: name, on: contact) {
                member.birthday = date
            } else if let card = relativeCard(name), let birthday = card.birthday {
                member.birthday = birthday
                member.ownCardIdentifier = card.identifier
            }
            details.members.append(member)
        }
        details.anniversary = contact.dates
            .first { $0.label == CNLabelDateAnniversary }
            .map { $0.value as DateComponents }
        return details
    }

    /// Adds or updates one family member, replacing `old` if given. Touches only that
    /// member's related name and their birthday date; everything else on the card stays.
    ///
    /// `birthdayOnOwnCard` true means the relative has their own card holding the
    /// birthday, so no labeled date is written here (and any old one is removed, so the
    /// birthday isn't kept in two places).
    static func save(_ member: FamilyMember, replacing old: FamilyMember?, birthdayOnOwnCard: Bool, on contact: CNMutableContact) {
        if let old { remove(old, from: contact) }
        // Never add the same person twice under the same relationship.
        remove(member, from: contact)

        let label = member.role?.label ?? member.label
        contact.contactRelations.append(CNLabeledValue(label: label, value: CNContactRelation(name: member.name)))

        if let birthday = member.birthday, !birthdayOnOwnCard {
            contact.dates.append(CNLabeledValue(label: birthdayLabel(for: member.name), value: birthday as NSDateComponents))
        }
    }

    /// Removes a member's related name and the birthday date saved for them on this card.
    static func remove(_ member: FamilyMember, from contact: CNMutableContact) {
        let label = member.role?.label ?? member.label
        contact.contactRelations.removeAll {
            $0.label == label && $0.value.name.caseInsensitiveCompare(member.name) == .orderedSame
        }
        // Only remove the birthday date if no other relation still uses that name.
        let nameStillListed = contact.contactRelations.contains {
            $0.value.name.caseInsensitiveCompare(member.name) == .orderedSame
        }
        if !nameStillListed {
            contact.dates.removeAll { isBirthdayLabel($0.label, for: member.name) }
        }
    }

    /// Sets or clears the anniversary, leaving every other date alone.
    static func setAnniversary(_ date: DateComponents?, on contact: CNMutableContact) {
        contact.dates.removeAll { $0.label == CNLabelDateAnniversary }
        if let date {
            contact.dates.append(CNLabeledValue(label: CNLabelDateAnniversary, value: date as NSDateComponents))
        }
    }

    private static func labeledBirthday(for name: String, on contact: CNContact) -> DateComponents? {
        contact.dates.first { isBirthdayLabel($0.label, for: name) }.map { $0.value as DateComponents }
    }

    private static func isBirthdayLabel(_ label: String?, for name: String) -> Bool {
        label?.caseInsensitiveCompare(birthdayLabel(for: name)) == .orderedSame
    }
}

// MARK: - Dates for the Launchpad

/// One upcoming family date, in the plain values the scorer works with.
struct FamilyDate: Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        /// A relative's birthday: their name and how they relate ("daughter").
        case birthday(name: String, relationship: String)
        /// The person's anniversary, with their partner's name when known.
        case anniversary(partnerName: String?)
    }

    var kind: Kind
    var month: Int
    var day: Int
    var year: Int?
}

extension FamilyDetails {
    /// Every date worth a reminder: relatives' birthdays and the anniversary.
    var dates: [FamilyDate] {
        var dates: [FamilyDate] = members.compactMap { member in
            guard let birthday = member.birthday, let month = birthday.month, let day = birthday.day else { return nil }
            return FamilyDate(kind: .birthday(name: member.name, relationship: member.relationship),
                              month: month, day: day, year: birthday.year)
        }
        if let anniversary, let month = anniversary.month, let day = anniversary.day {
            dates.append(FamilyDate(kind: .anniversary(partnerName: partnerName),
                                    month: month, day: day, year: anniversary.year))
        }
        return dates
    }
}

/// Which closeness tiers get family details and reminders.
///
/// Family dates matter for the people you're closest to; for acquaintances they'd be
/// noise, and asking about everyone's children would feel intrusive. Inner circle and
/// Close by default, with Kept warm as an option.
enum FamilyScope {
    static let includeKeptWarmKey = "family.includeKeptWarm"

    static func tiers(includeKeptWarm: Bool) -> Set<RelationshipTier> {
        includeKeptWarm ? [.innerCircle, .close, .keptWarm] : [.innerCircle, .close]
    }

    static var currentTiers: Set<RelationshipTier> {
        tiers(includeKeptWarm: UserDefaults.standard.bool(forKey: includeKeptWarmKey))
    }
}

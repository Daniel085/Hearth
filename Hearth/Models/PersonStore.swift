import CoreData
import Contacts
import Foundation

/// Reads and writes `Person` records.
///
/// The single place Core Data is touched, so the rest of the app works in plain values.
/// Everything is synchronous on the view context: these are tens of records, not
/// thousands, and a background context would add concurrency risk for no measurable gain.
@MainActor
final class PersonStore: ObservableObject {
    private let context: NSManagedObjectContext

    init(context: NSManagedObjectContext = PersistenceController.shared.container.viewContext) {
        self.context = context
    }

    // MARK: - Reading

    func allPeople() -> [CDPerson] {
        let request = NSFetchRequest<CDPerson>(entityName: "CDPerson")
        request.sortDescriptors = [NSSortDescriptor(key: "displayName", ascending: true)]
        return (try? context.fetch(request)) ?? []
    }

    func person(named name: String) -> CDPerson? {
        let request = NSFetchRequest<CDPerson>(entityName: "CDPerson")
        request.predicate = NSPredicate(format: "displayName ==[c] %@", name)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    func person(withContactIdentifier identifier: String) -> CDPerson? {
        let request = NSFetchRequest<CDPerson>(entityName: "CDPerson")
        request.predicate = NSPredicate(format: "contactIdentifier == %@", identifier)
        request.fetchLimit = 1
        return (try? context.fetch(request))?.first
    }

    // MARK: - Writing

    /// Finds an existing person by name, or creates one.
    ///
    /// Matching is case-insensitive so "mum" and "Mum" don't become two people — a real
    /// hazard when the same person is added once by name and once from
    /// Contacts.
    @discardableResult
    func findOrCreatePerson(
        named name: String,
        tier: RelationshipTier = .close,
        contactIdentifier: String? = nil,
        birthday: Date? = nil
    ) -> CDPerson? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let existing = person(named: trimmed) {
            // Fill in anything we now know but didn't before.
            if existing.contactIdentifier == nil, let contactIdentifier {
                existing.contactIdentifier = contactIdentifier
            }
            if existing.birthday == nil, let birthday {
                existing.birthday = birthday
            }
            existing.updatedAt = Date()
            save()
            return existing
        }

        let person = CDPerson(context: context)
        person.id = UUID()
        person.displayName = trimmed
        person.tier = tier.rawValue
        person.contactIdentifier = contactIdentifier
        person.birthday = birthday
        person.isMuted = false
        person.createdAt = Date()
        person.updatedAt = Date()
        save()
        return person
    }

    /// Adds the chosen LinkedIn connections, returning how many were new to Hearth.
    ///
    /// Goes through `findOrCreatePerson`, so someone already added from Contacts or by
    /// name is enriched rather than duplicated — and keeps the tier the user gave
    /// them. Work details only fill gaps: a job title typed in Hearth beats a stale one
    /// from LinkedIn.
    @discardableResult
    func importLinkedInConnections(
        _ connections: [LinkedInConnection],
        tier: RelationshipTier
    ) -> Int {
        var added = 0
        for connection in connections {
            let isNew = person(named: connection.fullName) == nil
            guard let person = findOrCreatePerson(named: connection.fullName, tier: tier)
            else { continue }
            if isNew { added += 1 }

            if person.organization == nil { person.organization = connection.company }
            if person.jobTitle == nil { person.jobTitle = connection.position }
            if person.linkedInURL == nil { person.linkedInURL = connection.profileURL?.absoluteString }
            if person.connectedOn == nil { person.connectedOn = connection.connectedOn }
            person.updatedAt = Date()
        }
        save()
        return added
    }

    /// Adds people from a reviewed Hearth Spark file. Returns how many were new.
    ///
    /// Saves only what Hearth already keeps per person: name, closeness, and the
    /// contact link if one was found. The month of last contact becomes one
    /// low-confidence interaction, and only if Hearth has nothing as recent. The file's
    /// reasons and match codes are not stored. People already in Hearth keep the
    /// closeness the user gave them here.
    @discardableResult
    func importSpark(
        _ people: [(person: SparkPerson, contactIdentifier: String?)],
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> Int {
        var added = 0
        for (sparkPerson, contactIdentifier) in people {
            let isNew = person(named: sparkPerson.name) == nil
                && (contactIdentifier.map { person(withContactIdentifier: $0) == nil } ?? true)
            let existing = contactIdentifier.flatMap(person(withContactIdentifier:))
            guard let person = existing ?? findOrCreatePerson(
                named: sparkPerson.name,
                tier: RelationshipTier(sparkPerson.suggestedTier),
                contactIdentifier: contactIdentifier
            ) else { continue }
            if isNew { added += 1 }

            // The file says only which month. Mid-month stands in for it, but never
            // later than today: "this month" imported on the 5th must not land on the 15th.
            if let month = sparkPerson.lastContactMonth,
               let middle = Self.middle(ofMonth: month, calendar: calendar),
               case let date = min(middle, now),
               (lastInteraction(for: person) ?? .distantPast) < date {
                recordInteraction(with: person, kind: .summary, source: .sparkImport, date: date)
            }
        }
        save()
        return added
    }

    /// "2026-10" → 15 October 2026. The middle of the month is the least-wrong guess.
    nonisolated static func middle(ofMonth month: String, calendar: Calendar = .current) -> Date? {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, (1...12).contains(parts[1]) else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: 15))
    }

    /// Lowercased names of everyone already in Hearth, for marking duplicates in pickers.
    func existingNames() -> Set<String> {
        Set(allPeople().compactMap { $0.displayName?.lowercased() })
    }

    /// Records an observed or user-initiated contact.
    ///
    /// `source` matters: a Hearth-launched call means we know the user *tried* to reach
    /// someone, not that they connected. Confidence is set accordingly so the Launchpad
    /// can hedge its copy honestly.
    func recordInteraction(
        with person: CDPerson,
        kind: InteractionKind,
        source: InteractionSource,
        date: Date = Date()
    ) {
        let interaction = CDInteraction(context: context)
        interaction.id = UUID()
        interaction.date = date
        interaction.kind = kind.rawValue
        interaction.direction = 0   // outbound
        interaction.source = source.rawValue
        interaction.confidence = source.confidence
        interaction.person = person

        person.updatedAt = Date()
        save()
    }

    func lastInteraction(for person: CDPerson) -> Date? {
        let set = person.interactions as? Set<CDInteraction> ?? []
        return set.map(\.date).max()
    }

    func setMuted(_ muted: Bool, for person: CDPerson) {
        person.isMuted = muted
        person.updatedAt = Date()
        save()
    }

    func setTier(_ tier: RelationshipTier, for person: CDPerson) {
        person.tier = tier.rawValue
        person.updatedAt = Date()
        save()
    }

    /// Sets a per-person contact interval, or nil to fall back to the tier default.
    func setCadenceTargetDays(_ days: Int?, for person: CDPerson) {
        person.cadenceTargetDays = days.map(NSNumber.init)
        person.updatedAt = Date()
        save()
    }

    func setDisplayName(_ name: String, for person: CDPerson) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        person.displayName = trimmed
        person.updatedAt = Date()
        save()
    }

    /// Links a person to their card in Contacts, where family details are kept.
    func setContactIdentifier(_ identifier: String, for person: CDPerson) {
        person.contactIdentifier = identifier
        person.updatedAt = Date()
        save()
    }

    func setBirthday(_ date: Date?, for person: CDPerson) {
        person.birthday = date
        person.updatedAt = Date()
        save()
    }

    /// Interactions newest first.
    func interactions(for person: CDPerson) -> [CDInteraction] {
        let set = person.interactions as? Set<CDInteraction> ?? []
        return set.sorted { $0.date > $1.date }
    }

    /// Deletes a person and everything derived from them.
    ///
    /// Interactions and signals cascade. A real delete, not a hidden flag.
    func delete(_ person: CDPerson) {
        context.delete(person)
        save()
    }

    // MARK: - Mac sync

    /// Records each person's latest contact from a Hearth Spark sync report, when it's
    /// newer than anything Hearth already knows. Returns how many people moved.
    ///
    /// The report names people only by Hearth's own random IDs, and gives a day.
    @discardableResult
    func applyMacSync(_ report: SyncReport, now: Date = Date(), calendar: Calendar = .current) -> Int {
        var updated = 0
        for person in allPeople() {
            guard let day = report.lastContact[person.id.uuidString],
                  let noon = HearthSync.date(fromDay: day, calendar: calendar)
            else { continue }
            // Noon stands in for "that day"; never later than now.
            let date = min(noon, now)
            guard (lastInteraction(for: person) ?? .distantPast) < date else { continue }
            recordInteraction(with: person, kind: .summary, source: .macSync, date: date)
            updated += 1
        }
        return updated
    }

    // MARK: - Scoring bridge

    /// Snapshots every person into the plain values the scorer expects.
    ///
    /// `upcomingEvents` is passed in rather than fetched here: the calendar lives behind
    /// its own permission and its own service, and keeping this method free of EventKit
    /// means it stays testable with plain values.
    func scoringInputs(
        now: Date = Date(),
        upcomingEvents: [UUID: UpcomingEvent] = [:],
        familyDates: [UUID: [FamilyDate]] = [:]
    ) -> [ScoringInput] {
        allPeople().map { person in
            let event = upcomingEvents[person.id]
            return ScoringInput(
                personID: person.id,
                displayName: person.displayName ?? "Unknown",
                tier: RelationshipTier(rawValue: person.tier) ?? .close,
                cadenceTargetDays: person.cadenceTargetDays?.intValue,
                lastInteraction: lastInteraction(for: person),
                birthday: person.birthday,
                familyDates: familyDates[person.id] ?? [],
                upcomingEventDate: event?.date,
                upcomingEventTitle: event?.title,
                isNearAssociatedPlace: false, // Core Location not wired yet
                nearbyPlaceName: nil,
                unactionedAppearances: 0,     // needs Signal history
                isMuted: person.isMuted
            )
        }
    }

    /// Matches a set of event attendees to a person, by contact link first, then name.
    ///
    /// Contact identity is more reliable than a display name — two people can share a
    /// first name, and calendar names are often just "Mum" or a raw email local-part.
    /// Falls back to case-insensitive exact name match, which is good enough for the
    /// common case and never wrong in the confident direction (a partial-name match could
    /// attach "Sam Smith"'s dinner to "Sam Jones", so we don't do partials).
    func matchPerson(to attendees: EventAttendees) -> UUID? {
        let people = allPeople()

        // 1. By linked contact email.
        if !attendees.emails.isEmpty {
            let emailSet = Set(attendees.emails.map { $0.lowercased() })
            for person in people {
                guard let identifier = person.contactIdentifier,
                      let contactEmails = contactEmails(for: identifier), !contactEmails.isEmpty
                else { continue }
                if !contactEmails.isDisjoint(with: emailSet) { return person.id }
            }
        }

        // 2. By exact, case-insensitive name.
        let nameSet = Set(attendees.names.map { $0.lowercased() })
        for person in people {
            if let name = person.displayName?.lowercased(), nameSet.contains(name) {
                return person.id
            }
        }

        return nil
    }

    private func contactEmails(for identifier: String) -> Set<String>? {
        let keys = [CNContactEmailAddressesKey as CNKeyDescriptor]
        guard let contact = try? CNContactStore().unifiedContact(
            withIdentifier: identifier, keysToFetch: keys
        ) else { return nil }
        return Set(contact.emailAddresses.map { ($0.value as String).lowercased() })
    }

    private func save() {
        guard context.hasChanges else { return }
        do {
            try context.save()
        } catch {
            // Rolling back keeps the context usable rather than leaving it wedged with
            // changes that will fail on every subsequent save.
            context.rollback()
            assertionFailure("Core Data save failed: \(error)")
        }
    }
}

// MARK: - Supporting types

enum InteractionKind: Int16, Sendable {
    case call = 0
    case message = 1
    case email = 2
    case inPerson = 3
    case calendarEvent = 4
    case manual = 5
    /// "In touch around this month", from a Hearth Spark summary. Kind unknown.
    case summary = 6
    /// Opened their LinkedIn profile to message them there.
    case linkedIn = 7
}

enum InteractionSource: Int16, Sendable {
    case userLogged = 0
    case calendar = 1
    /// From the removed Photos feature. Kept so stored values still decode.
    case photoInference = 2
    case launchpadAction = 3
    /// The month of last contact from Hearth Spark on the user's Mac. A month, not a
    /// moment, and counted from data Hearth never saw — so trusted least.
    case sparkImport = 4
    /// The day of last contact, from the opt-in background sync with Hearth Spark.
    /// Observed by the Mac in Messages, calls or Mail, so trusted nearly as much as a
    /// calendar event — but Hearth can't see which, or whether it went both ways.
    case macSync = 5

    /// How much this source is trusted.
    ///
    /// A Launchpad action means we opened Messages — not that anything was sent, or that
    /// the other person replied. iOS gives no way to confirm. Recording it at full
    /// confidence would suppress someone for 48 hours on the strength of a tap.
    var confidence: Double {
        switch self {
        case .userLogged: 1.0
        case .calendar: 0.9
        case .launchpadAction: 0.6
        case .sparkImport: 0.4
        case .macSync: 0.8
        case .photoInference: 0.5
        }
    }
}

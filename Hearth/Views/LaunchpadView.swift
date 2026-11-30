import SwiftUI
import Contacts
import UIKit

/// The Launchpad — who needs attention, why, and what to do about it.
///
/// A deliberately quiet surface. You come here to start a conversation; it does not
/// interrupt you. Cards state their reason plainly and offer a direct action.
struct LaunchpadView: View {
    @StateObject private var model = LaunchpadModel()
    @State private var showingAddPerson = false

    var body: some View {
        Group {
            if model.people.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(model.people) { person in
                        NavigationLink {
                            PersonDetailView(personID: person.personID)
                        } label: {
                            LaunchpadCard(person: person, actions: model.actions(for: person.personID)) { action in
                                model.perform(action, for: person)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Today")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingAddPerson = true
                } label: {
                    Label("Add someone", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAddPerson) {
            AddPersonView { model.refresh() }
        }
        .alert(
            "Can't do that yet",
            isPresented: Binding(
                get: { model.actionError != nil },
                set: { if !$0 { model.actionError = nil } }
            )
        ) {
            Button("OK") { model.actionError = nil }
        } message: {
            Text(model.actionError ?? "")
        }
        .onAppear { model.refresh() }
        // Imports (Hearth Spark, LinkedIn) save while this screen stays visible.
        .onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextDidSave)) { _ in
            model.refresh()
        }
        .task { await model.requestCalendarIfNeeded() }
    }

    /// Two different empty states: nobody added yet, versus nobody due today.
    /// Collapsing them would leave a new user staring at "nothing to do" with no way in.
    @ViewBuilder
    private var emptyState: some View {
        if model.isEmpty {
            ContentUnavailableView {
                Label("No one here yet", systemImage: "person.badge.plus")
            } description: {
                Text("Add the people you want to stay close to. Pick them from Contacts, import from LinkedIn or your Mac, or type a name.")
            } actions: {
                Button("Add someone") { showingAddPerson = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label("Nobody needs you today", systemImage: "checkmark.circle")
            } description: {
                Text("Hearth will let you know when someone's worth reaching out to.")
            }
        }
    }
}

/// One person, one reason, one action.
struct LaunchpadCard: View {
    let person: ScoredPerson
    var actions: [LaunchpadAction] = LaunchpadAction.available(hasEmail: true, hasLinkedIn: false)
    let onAction: (LaunchpadAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .fill(.tint.opacity(0.15))
                    .frame(width: 44, height: 44)
                    .overlay {
                        Text(initials)
                            .font(.headline)
                            .foregroundStyle(.tint)
                    }

                VStack(alignment: .leading, spacing: 3) {
                    Text(person.displayName)
                        .font(.headline)
                    if let headline = person.headline {
                        Text(headline)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                ForEach(actions, id: \.self) { action in
                    Button {
                        onAction(action)
                    } label: {
                        Group {
                            if action == .linkedIn {
                                // No SF Symbol for LinkedIn; its "in" mark is what
                                // people recognise.
                                Text("in").font(.body.weight(.bold))
                            } else {
                                Label(action.label, systemImage: action.symbol)
                                    .labelStyle(.iconOnly)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("\(action.label) \(person.displayName)")
                }
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }

    private var initials: String {
        person.displayName
            .split(separator: " ")
            .prefix(2)
            .compactMap { $0.first.map(String.init) }
            .joined()
            .uppercased()
    }
}

enum LaunchpadAction: CaseIterable, Hashable {
    case call, message, email, linkedIn, snooze

    /// The buttons a card shows. LinkedIn takes Email's place when there's no email
    /// address but there is a profile — often the only written channel for a
    /// colleague imported from LinkedIn.
    static func available(hasEmail: Bool, hasLinkedIn: Bool) -> [LaunchpadAction] {
        [.call, .message, (!hasEmail && hasLinkedIn) ? .linkedIn : .email, .snooze]
    }

    var label: String {
        switch self {
        case .call: "Call"
        case .message: "Message"
        case .email: "Email"
        case .linkedIn: "LinkedIn"
        case .snooze: "Not now"
        }
    }

    var symbol: String {
        switch self {
        case .call: "phone"
        case .message: "message"
        case .email: "envelope"
        case .linkedIn: "link"
        case .snooze: "clock"
        }
    }
}

@MainActor
final class LaunchpadModel: ObservableObject {
    @Published private(set) var people: [ScoredPerson] = []
    /// Which buttons each card shows; LinkedIn stands in for Email where needed.
    @Published private(set) var cardActions: [UUID: [LaunchpadAction]] = [:]
    @Published var actionError: String?

    private let scorer = RelationshipScorer()
    private let store = PersonStore()
    private let launcher = ContactLauncher()
    private let calendar = CalendarService()
    private let family = FamilyContacts()

    var isEmpty: Bool { store.allPeople().isEmpty }

    func refresh() {
        // Fold in upcoming shared events when calendar access is granted. Absent access,
        // this is simply empty and the other signals carry the ranking.
        let events = calendar.upcomingEvents { attendees in
            store.matchPerson(to: attendees)
        }
        people = scorer.rank(
            store.scoringInputs(upcomingEvents: events, familyDates: familyDates()),
            now: Date()
        )
        // Only for people on screen: one Contacts lookup each, tens at most.
        let shown = Set(people.map(\.personID))
        var actions: [UUID: [LaunchpadAction]] = [:]
        for person in store.allPeople() where shown.contains(person.id) {
            let hasEmail = person.contactIdentifier
                .flatMap { ContactDetails.fetch(identifier: $0)?.email } != nil
            actions[person.id] = LaunchpadAction.available(hasEmail: hasEmail, hasLinkedIn: person.linkedInURL != nil)
        }
        cardActions = actions
    }

    func actions(for personID: UUID) -> [LaunchpadAction] {
        cardActions[personID] ?? LaunchpadAction.available(hasEmail: true, hasLinkedIn: false)
    }

    /// Family dates from the contact cards of people in the family-reminder tiers.
    /// Read fresh each time: Contacts is the source of truth, so a date added in the
    /// Contacts app shows up here without Hearth storing a copy.
    private func familyDates() -> [UUID: [FamilyDate]] {
        guard family.canAccess else { return [:] }
        let tiers = FamilyScope.currentTiers
        var dates: [UUID: [FamilyDate]] = [:]
        for person in store.allPeople() {
            guard tiers.contains(RelationshipTier(rawValue: person.tier) ?? .close),
                  let identifier = person.contactIdentifier,
                  let details = family.details(for: identifier)
            else { continue }
            dates[person.id] = details.dates
        }
        return dates
    }

    /// Asks for calendar access if it hasn't been decided, then refreshes.
    ///
    /// Called on appear rather than at launch: the prompt arrives when the user is
    /// looking at Today and the value is obvious, not during an onboarding they haven't
    /// invested in yet.
    func requestCalendarIfNeeded() async {
        if calendar.access == .notDetermined {
            _ = await calendar.requestAccess()
            refresh()
        }
    }

    func perform(_ action: LaunchpadAction, for scored: ScoredPerson) {
        guard let person = store.allPeople().first(where: { $0.id == scored.personID }) else {
            return
        }

        switch action {
        case .snooze:
            // Not an interaction — the user chose *not* to reach out. Recording contact
            // here would be a lie that suppresses this person for 48 hours.
            store.setMuted(true, for: person)
            refresh()

        case .call, .message, .email, .linkedIn:
            Task {
                let outcome = await launcher.launch(action, for: person)
                switch outcome {
                case .launched(let kind):
                    // We know Hearth opened the app, not that anything was sent or
                    // answered. Recorded at reduced confidence for exactly that reason.
                    store.recordInteraction(with: person, kind: kind, source: .launchpadAction)
                    refresh()
                case .missingDetail(let what):
                    actionError = "No \(what) saved for \(person.displayName ?? "this person")."
                case .cannotOpen:
                    actionError = "This device can't open that app."
                }
            }
        }
    }
}

/// Opens the native app for a contact action.
///
/// Deliberately reports *why* it failed rather than silently doing nothing. A button
/// that appears to work and doesn't is worse than one that explains itself.
@MainActor
struct ContactLauncher {
    enum Outcome {
        case launched(InteractionKind)
        case missingDetail(String)
        case cannotOpen
    }

    func launch(_ action: LaunchpadAction, for person: CDPerson) async -> Outcome {
        // LinkedIn needs only the profile link, which people imported from LinkedIn
        // have even when they aren't linked to a contact.
        if action == .linkedIn {
            guard let profile = person.linkedInURL.flatMap(URL.init(string:)) else {
                return .missingDetail("LinkedIn profile")
            }
            await UIApplication.shared.open(profile)
            return .launched(.linkedIn)
        }

        guard let identifier = person.contactIdentifier else {
            return .missingDetail(action == .email ? "email address" : "phone number")
        }

        let details = ContactDetails.fetch(identifier: identifier)

        let url: URL?
        let kind: InteractionKind
        switch action {
        case .call:
            guard let phone = details?.phone else { return .missingDetail("phone number") }
            url = URL(string: "tel://\(phone.filter { !$0.isWhitespace })")
            kind = .call
        case .message:
            guard let phone = details?.phone else { return .missingDetail("phone number") }
            url = URL(string: "sms://\(phone.filter { !$0.isWhitespace })")
            kind = .message
        case .email:
            guard let email = details?.email else { return .missingDetail("email address") }
            url = URL(string: "mailto:\(email)")
            kind = .email
        case .linkedIn:
            // Handled above: opens their profile — in the LinkedIn app when installed
            // — where Message is one tap away. LinkedIn has no supported link that
            // opens a conversation with a given person directly.
            return .cannotOpen
        case .snooze:
            return .cannotOpen
        }

        guard let url, UIApplication.shared.canOpenURL(url) else { return .cannotOpen }
        await UIApplication.shared.open(url)
        return .launched(kind)
    }
}

/// Fetches just the phone and email for one contact, on demand.
///
/// Nothing is cached in Hearth's own store. Contact details live in Contacts, which is
/// already the user's system of record — copying them would mean holding personal data
/// with no benefit and an extra deletion obligation.
private enum ContactDetails {
    static func fetch(identifier: String) -> (phone: String?, email: String?)? {
        let keys: [CNKeyDescriptor] = [
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        guard let contact = try? CNContactStore().unifiedContact(
            withIdentifier: identifier, keysToFetch: keys
        ) else { return nil }

        return (
            phone: contact.phoneNumbers.first?.value.stringValue,
            email: contact.emailAddresses.first?.value as String?
        )
    }
}

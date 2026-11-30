import Contacts
import ContactsUI
import SwiftUI

// MARK: - Family section on a person

/// The person's family, as it stands on their contact card.
///
/// Everything shown here is read from Contacts, and every change is written back to
/// the card, so it syncs to the user's other devices and shows in the Contacts app.
struct FamilySection: View {
    let person: CDPerson
    let store: PersonStore
    /// Called after linking a contact, so the parent screen can refresh.
    var onLinked: () -> Void = {}

    @State private var details: FamilyDetails?
    @State private var editing: MemberEdit?
    @State private var editingAnniversary = false
    @State private var linking = false
    @State private var errorMessage: String?
    @State private var access = FamilyContacts().canAccess

    private let contacts = FamilyContacts()

    struct MemberEdit: Identifiable {
        let id = UUID()
        let original: FamilyMember?
    }

    private var firstName: String {
        (person.displayName ?? "them").split(separator: " ").first.map(String.init) ?? "them"
    }

    var body: some View {
        Section {
            if person.contactIdentifier == nil {
                Text("Family details are kept on \(firstName)'s card in Contacts. Link \(firstName) to a contact to add them.")
                    .foregroundStyle(.secondary)
                Button("Link to a Contact…") { linking = true }
                    .sheet(isPresented: $linking) {
                        ContactPicker { contact in
                            store.setContactIdentifier(contact.identifier, for: person)
                            linking = false
                            onLinked()
                            reload()
                        }
                    }
            } else if !access {
                Text("Hearth needs Contacts access to read and save family details on \(firstName)'s card.")
                    .foregroundStyle(.secondary)
                Button("Allow Contacts Access") {
                    Task {
                        access = await contacts.requestAccess()
                        reload()
                    }
                }
            } else {
                ForEach(details?.members ?? []) { member in
                    Button { editing = MemberEdit(original: member) } label: {
                        MemberRow(member: member, personFirstName: firstName)
                    }
                    .foregroundStyle(.primary)
                }
                .onDelete(perform: delete)

                Button {
                    editingAnniversary = true
                } label: {
                    LabeledContent("Anniversary") {
                        Text(details?.anniversary.map(FamilyDateText.long) ?? "Add")
                    }
                }
                .foregroundStyle(.primary)

                Button {
                    editing = MemberEdit(original: nil)
                } label: {
                    Label("Add Family Member", systemImage: "person.badge.plus")
                }
                // Presentations live on a row: attached to the Section itself, SwiftUI
                // inside a Form doesn't reliably present them.
                .sheet(item: $editing) { edit in
                    FamilyMemberEditor(original: edit.original, personFirstName: firstName,
                                       limitedAccess: contacts.isLimited) { member in
                        save(member, replacing: edit.original)
                    }
                }
                .sheet(isPresented: $editingAnniversary) {
                    AnniversaryEditor(current: details?.anniversary, partnerName: details?.partnerName, personFirstName: firstName) { date in
                        guard let identifier = person.contactIdentifier else { return }
                        perform { try contacts.setAnniversary(date, for: identifier) }
                    }
                }
                .alert("Couldn't update Contacts", isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )) {
                    Button("OK") { errorMessage = nil }
                } message: {
                    Text(errorMessage ?? "")
                }
            }
        } header: {
            Text("Family")
        } footer: {
            if person.contactIdentifier != nil, access {
                Text("Saved to \(firstName)'s card in Contacts, so it syncs to your other devices. Hearth reminds you of these dates for close people.")
            }
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        access = contacts.canAccess
        guard let identifier = person.contactIdentifier else { details = nil; return }
        details = contacts.details(for: identifier)
    }

    private func save(_ member: FamilyMember, replacing old: FamilyMember?) {
        guard let identifier = person.contactIdentifier else { return }
        perform { try contacts.save(member, replacing: old, for: identifier) }
    }

    private func delete(at offsets: IndexSet) {
        guard let identifier = person.contactIdentifier, let members = details?.members else { return }
        for index in offsets {
            perform { try contacts.remove(members[index], for: identifier) }
        }
    }

    private func perform(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }
}

private struct MemberRow: View {
    let member: FamilyMember
    let personFirstName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(member.name)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var subtitle: String {
        let relation = "\(personFirstName)'s \(member.relationship)"
        guard let birthday = member.birthday else { return "\(relation) · no birthday saved" }
        return "\(relation) · birthday \(FamilyDateText.long(birthday))"
    }
}

// MARK: - Editors

struct FamilyMemberEditor: View {
    let original: FamilyMember?
    let personFirstName: String
    /// True when the user shared only some contacts with Hearth.
    var limitedAccess = false
    let onSave: (FamilyMember) -> Void

    @State private var sharingCard = false
    @State private var sharedCount = 0

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    /// Nil keeps a label Hearth doesn't model ("godmother") exactly as it is on the card.
    @State private var role: FamilyRole? = .partner
    @State private var hasBirthday = false
    @State private var date = Date()
    @State private var includesYear = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .textContentType(.name)
                    Picker("Relationship", selection: $role) {
                        if let original, original.role == nil {
                            Text(original.relationship.capitalized).tag(FamilyRole?.none)
                        }
                        ForEach(FamilyRole.allCases) { Text($0.title).tag(FamilyRole?.some($0)) }
                    }
                } footer: {
                    Text("Saved on \(personFirstName)'s card as a related name.")
                }

                Section {
                    Toggle("Birthday", isOn: $hasBirthday.animation())
                    if hasBirthday {
                        DatePicker("Date", selection: $date, displayedComponents: .date)
                        Toggle("I know the year", isOn: $includesYear)
                    }
                } footer: {
                    if hasBirthday {
                        Text(includesYear
                             ? "With the year, reminders can say how old they're turning."
                             : "Only the day and month are saved.")
                    }
                }

                // With limited Contacts access, Hearth can't see a relative's own card
                // unless it was shared, so it would save the birthday on the parent's
                // card too and the two could drift apart. Ask instead of guessing.
                if hasBirthday, limitedAccess, original?.ownCardIdentifier == nil {
                    Section {
                        Button(sharedCount > 0 ? "Share Another Card…" : "\(relativeName) Has Their Own Card…") {
                            sharingCard = true
                        }
                    } footer: {
                        Text(sharedCount > 0
                             ? "Shared. If it's \(relativeName)'s card, their birthday is saved there."
                             : "You've shared only some contacts with Hearth. If \(relativeName) has a contact card, share it so the birthday is saved there. Otherwise it's saved on \(personFirstName)'s card as \"\(relativeName)'s birthday\".")
                    }
                }
            }
            .navigationTitle(original == nil ? "Add Family Member" : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(FamilyMember(
                            name: name.trimmingCharacters(in: .whitespaces),
                            role: role,
                            label: role?.label ?? original?.label,
                            birthday: hasBirthday ? FamilyDateText.components(from: date, includesYear: includesYear) : nil
                        ))
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear(perform: load)
            .contactAccessPicker(isPresented: $sharingCard) { identifiers in
                sharedCount += identifiers.count
            }
        }
    }

    private var relativeName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "This person" : trimmed
    }

    private func load() {
        guard let original else { return }
        name = original.name
        role = original.role
        if let birthday = original.birthday {
            hasBirthday = true
            includesYear = birthday.year != nil
            date = FamilyDateText.date(from: birthday) ?? Date()
        }
    }
}

struct AnniversaryEditor: View {
    let current: DateComponents?
    let partnerName: String?
    let personFirstName: String
    let onSave: (DateComponents?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()
    @State private var includesYear = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                    Toggle("I know the year", isOn: $includesYear)
                } footer: {
                    Text("Saved on \(personFirstName)'s card as their anniversary.")
                }
                if current != nil {
                    Section {
                        Button("Remove Anniversary", role: .destructive) {
                            onSave(nil)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(partnerName.map { "\(personFirstName) & \($0)" } ?? "Anniversary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(FamilyDateText.components(from: date, includesYear: includesYear))
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let current {
                    includesYear = current.year != nil
                    date = FamilyDateText.date(from: current) ?? Date()
                }
            }
        }
    }
}

// MARK: - Guided mapping

/// Walks through the people closest to the user, so filling in family for everyone
/// that matters is one list rather than a hunt through each person.
struct FamilyMappingView: View {
    @StateObject private var store = PersonStore()
    @AppStorage(FamilyScope.includeKeptWarmKey) private var includeKeptWarm = false
    @State private var people: [CDPerson] = []
    @State private var known: [UUID: FamilyDetails] = [:]

    private let contacts = FamilyContacts()

    var body: some View {
        List {
            Section {
                Toggle("Include Kept warm", isOn: $includeKeptWarm)
            } footer: {
                Text("Family details and reminders cover Inner circle and Close by default.")
            }

            Section {
                ForEach(people, id: \.id) { person in
                    NavigationLink {
                        FamilyPersonScreen(personID: person.id)
                    } label: {
                        row(person)
                    }
                }
            } header: {
                Text("\(people.filter { !(known[$0.id]?.isEmpty ?? true) }.count) of \(people.count) have family details")
            }
        }
        .navigationTitle("Family")
        .onAppear(perform: reload)
        .onChange(of: includeKeptWarm) { reload() }
    }

    private func row(_ person: CDPerson) -> some View {
        let details = known[person.id]
        let tier = RelationshipTier(rawValue: person.tier) ?? .close
        return VStack(alignment: .leading, spacing: 2) {
            Text(person.displayName ?? "Unknown")
            Text(summary(details, linked: person.contactIdentifier != nil) + " · " + tier.label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func summary(_ details: FamilyDetails?, linked: Bool) -> String {
        guard linked else { return "Not linked to a contact" }
        guard let details, !details.isEmpty else { return "Nothing yet" }
        var parts = details.members.map { "\($0.relationship) \($0.name)" }
        if details.anniversary != nil { parts.append("anniversary") }
        return parts.joined(separator: ", ")
    }

    private func reload() {
        let tiers = FamilyScope.tiers(includeKeptWarm: includeKeptWarm)
        people = store.allPeople()
            .filter { tiers.contains(RelationshipTier(rawValue: $0.tier) ?? .close) }
            .sorted { ($0.tier, $0.displayName ?? "") < ($1.tier, $1.displayName ?? "") }
        var found: [UUID: FamilyDetails] = [:]
        for person in people {
            if let identifier = person.contactIdentifier, let details = contacts.details(for: identifier) {
                found[person.id] = details
            }
        }
        known = found
    }
}

/// One person's family, on its own screen, for the guided list.
struct FamilyPersonScreen: View {
    let personID: UUID
    @StateObject private var store = PersonStore()
    @State private var person: CDPerson?

    var body: some View {
        Form {
            if let person {
                FamilySection(person: person, store: store) { reload() }
            }
        }
        .navigationTitle(person?.displayName ?? "Family")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
    }

    private func reload() {
        person = store.allPeople().first { $0.id == personID }
    }
}

// MARK: - Date text

enum FamilyDateText {
    /// "March 14", or "March 14, 2019" when the year is known.
    static func long(_ components: DateComponents) -> String {
        guard let date = date(from: components) else { return "Unknown" }
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(components.year == nil ? "MMMMd" : "MMMMdyyyy")
        return formatter.string(from: date)
    }

    /// A date for the picker; year 2000 stands in when none is saved.
    static func date(from components: DateComponents) -> Date? {
        var c = components
        if c.year == nil { c.year = 2000 }
        return Calendar.current.date(from: DateComponents(year: c.year, month: c.month, day: c.day))
    }

    static func components(from date: Date, includesYear: Bool) -> DateComponents {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return DateComponents(year: includesYear ? c.year : nil, month: c.month, day: c.day)
    }
}

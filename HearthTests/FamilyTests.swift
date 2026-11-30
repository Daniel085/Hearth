import Contacts
import Foundation
import Testing
@testable import Hearth

// Family details live on Apple Contacts cards. These tests work on in-memory cards, so
// they cover exactly what Hearth reads from and writes to a card without touching the
// user's real Contacts.

private func dc(_ year: Int?, _ month: Int, _ day: Int) -> DateComponents {
    DateComponents(year: year, month: month, day: day)
}

private func samsCard() -> CNMutableContact {
    let card = CNMutableContact()
    card.givenName = "Sam"
    card.familyName = "Doe"
    card.contactRelations = [
        CNLabeledValue(label: CNLabelContactRelationWife, value: CNContactRelation(name: "Priya")),
        CNLabeledValue(label: CNLabelContactRelationDaughter, value: CNContactRelation(name: "Ava")),
        CNLabeledValue(label: "godmother", value: CNContactRelation(name: "Jo")),
    ]
    card.dates = [
        CNLabeledValue(label: "Ava's birthday", value: dc(2021, 3, 14) as NSDateComponents),
        CNLabeledValue(label: CNLabelDateAnniversary, value: dc(2016, 11, 20) as NSDateComponents),
        CNLabeledValue(label: "graduation", value: dc(2010, 6, 1) as NSDateComponents),
    ]
    return card
}

// MARK: - Reading a card

@Test
func readsRelationsBirthdaysAndAnniversaryFromTheCard() {
    let details = FamilyCard.read(samsCard())

    #expect(details.members.map(\.name) == ["Priya", "Ava", "Jo"])
    #expect(details.members[0].role == .wife)
    #expect(details.members[1].birthday == dc(2021, 3, 14))
    #expect(details.members[2].role == nil)              // custom label, kept as is
    #expect(details.members[2].relationship == "godmother")
    #expect(details.anniversary == dc(2016, 11, 20))
    #expect(details.partnerName == "Priya")
}

@Test
func aRelativesOwnCardSuppliesTheirBirthday() {
    let card = samsCard()
    card.contactRelations.append(CNLabeledValue(label: CNLabelContactRelationSon, value: CNContactRelation(name: "Leo")))
    let leo = CNMutableContact()
    leo.givenName = "Leo"
    leo.birthday = dc(2019, 8, 2)

    let details = FamilyCard.read(card) { $0 == "Leo" ? leo : nil }
    let son = details.members.first { $0.name == "Leo" }
    #expect(son?.birthday == dc(2019, 8, 2))
    #expect(son?.ownCardIdentifier == leo.identifier)
}

@Test
func spouseCountsAsPartner() {
    #expect(FamilyRole(label: CNLabelContactRelationSpouse) == .partner)
    #expect(FamilyRole(label: "godmother") == nil)
}

// MARK: - Writing a card

@Test
func addingAMemberWritesARelationAndALabeledBirthdayOnly() {
    let card = samsCard()
    let leo = FamilyMember(name: "Leo", role: .son, label: CNLabelContactRelationSon, birthday: dc(nil, 8, 2))

    FamilyCard.save(leo, replacing: nil, birthdayOnOwnCard: false, on: card)

    #expect(card.contactRelations.count == 4)
    #expect(card.contactRelations.last?.label == CNLabelContactRelationSon)
    #expect(card.contactRelations.last?.value.name == "Leo")
    let leoBirthday = card.dates.first { $0.label == "Leo's birthday" }
    #expect((leoBirthday?.value as DateComponents?) == dc(nil, 8, 2))
    // Everything else on the card is untouched.
    #expect(card.dates.contains { $0.label == "graduation" })
    #expect(card.dates.contains { $0.label == "Ava's birthday" })
    #expect(card.contactRelations.contains { $0.value.name == "Jo" && $0.label == "godmother" })
}

@Test
func savingTwiceNeverDuplicates() {
    let card = samsCard()
    let ava = FamilyMember(name: "Ava", role: .daughter, label: CNLabelContactRelationDaughter, birthday: dc(2021, 3, 14))
    FamilyCard.save(ava, replacing: nil, birthdayOnOwnCard: false, on: card)
    FamilyCard.save(ava, replacing: nil, birthdayOnOwnCard: false, on: card)

    #expect(card.contactRelations.filter { $0.value.name == "Ava" }.count == 1)
    #expect(card.dates.filter { $0.label == "Ava's birthday" }.count == 1)
}

@Test
func editingReplacesTheOldNameAndDate() {
    let card = samsCard()
    let old = FamilyCard.read(card).members[1]   // Ava
    var renamed = old
    renamed.name = "Ava Rose"
    renamed.birthday = dc(2021, 3, 15)

    FamilyCard.save(renamed, replacing: old, birthdayOnOwnCard: false, on: card)

    #expect(!card.contactRelations.contains { $0.value.name == "Ava" })
    #expect(!card.dates.contains { $0.label == "Ava's birthday" })
    #expect((card.dates.first { $0.label == "Ava Rose's birthday" }?.value as DateComponents?) == dc(2021, 3, 15))
}

@Test
func aBirthdayOnTheirOwnCardIsNotCopiedHere() {
    let card = samsCard()
    let ava = FamilyMember(name: "Ava", role: .daughter, label: CNLabelContactRelationDaughter, birthday: dc(2021, 3, 14))
    FamilyCard.save(ava, replacing: nil, birthdayOnOwnCard: true, on: card)

    #expect(card.contactRelations.contains { $0.value.name == "Ava" })
    // The old labeled copy is removed, so the birthday isn't kept in two places.
    #expect(!card.dates.contains { $0.label == "Ava's birthday" })
}

@Test
func customLabelsSurviveAnEdit() {
    let card = samsCard()
    let jo = FamilyCard.read(card).members[2]
    var edited = jo
    edited.birthday = dc(nil, 1, 9)
    FamilyCard.save(edited, replacing: jo, birthdayOnOwnCard: false, on: card)

    #expect(card.contactRelations.contains { $0.value.name == "Jo" && $0.label == "godmother" })
}

@Test
func removingAMemberLeavesTheRestOfTheCard() {
    let card = samsCard()
    let ava = FamilyCard.read(card).members[1]
    FamilyCard.remove(ava, from: card)

    #expect(card.contactRelations.map { $0.value.name } == ["Priya", "Jo"])
    #expect(card.dates.map(\.label) == [CNLabelDateAnniversary, "graduation"])
}

@Test
func anniversaryCanBeSetAndClearedAlone() {
    let card = samsCard()
    FamilyCard.setAnniversary(dc(nil, 7, 4), on: card)
    #expect(card.dates.filter { $0.label == CNLabelDateAnniversary }.count == 1)
    #expect(FamilyCard.read(card).anniversary == dc(nil, 7, 4))

    FamilyCard.setAnniversary(nil, on: card)
    #expect(FamilyCard.read(card).anniversary == nil)
    #expect(card.dates.count == 2)   // Ava's birthday and graduation stay
}

// MARK: - Reminders

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.locale = Locale(identifier: "en_US")
    return calendar
}

private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
    utc.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
}

private func sam(_ dates: [FamilyDate], tier: RelationshipTier = .close) -> ScoringInput {
    ScoringInput(
        personID: UUID(), displayName: "Sam Doe", tier: tier,
        lastInteraction: day(2026, 1, 1), familyDates: dates
    )
}

@Test
func childsBirthdayReadsAsARelationshipWithAge() {
    let ava = FamilyDate(kind: .birthday(name: "Ava", relationship: "daughter"), month: 3, day: 14, year: 2021)
    // Thursday 12 March 2026; Ava's birthday is Saturday.
    let scored = RelationshipScorer().score(sam([ava]), now: day(2026, 3, 12), calendar: utc)
    #expect(scored.headline == "Sam's daughter Ava turns 5 on Saturday")
}

@Test
func birthdayWithoutAYearStillReminds() {
    let ava = FamilyDate(kind: .birthday(name: "Ava", relationship: "daughter"), month: 3, day: 13, year: nil)
    let scored = RelationshipScorer().score(sam([ava]), now: day(2026, 3, 12), calendar: utc)
    #expect(scored.headline == "Sam's daughter Ava has a birthday tomorrow")
}

@Test
func anniversaryNamesTheCoupleAndCountsYears() {
    let anniversary = FamilyDate(kind: .anniversary(partnerName: "Priya"), month: 11, day: 20, year: 2016)
    let scored = RelationshipScorer().score(sam([anniversary]), now: day(2026, 11, 19), calendar: utc)
    #expect(scored.headline == "Sam & Priya's 10th anniversary is tomorrow")
}

@Test
func ageIsRightAcrossTheNewYear() {
    let leo = FamilyDate(kind: .birthday(name: "Leo", relationship: "son"), month: 1, day: 2, year: 2020)
    let scored = RelationshipScorer().score(sam([leo]), now: day(2026, 12, 31), calendar: utc)
    #expect(scored.headline?.contains("turns 7") == true)
}

@Test
func familyDateOutranksOverdueAsTheHeadline() {
    let ava = FamilyDate(kind: .birthday(name: "Ava", relationship: "daughter"), month: 3, day: 14, year: nil)
    let scored = RelationshipScorer().score(sam([ava]), now: day(2026, 3, 12), calendar: utc)
    #expect(scored.reasons.contains { $0.kind == .overdue })
    #expect(scored.reasons.first { $0.kind == .familyDate }?.text == scored.headline)
}

@Test
func farOffFamilyDatesDontSurface() {
    let ava = FamilyDate(kind: .birthday(name: "Ava", relationship: "daughter"), month: 9, day: 1, year: nil)
    let scored = RelationshipScorer().score(sam([ava]), now: day(2026, 3, 12), calendar: utc)
    #expect(!scored.reasons.contains { $0.kind == .familyDate })
}

@Test
func leapDayBirthdaysFallOnTheTwentyEighth() {
    #expect(RelationshipScorer().daysUntil(month: 2, day: 29, now: day(2027, 2, 27), calendar: utc) == 1)
}

@Test
func detailsBecomeDatesForReminders() {
    let dates = FamilyCard.read(samsCard()).dates
    #expect(dates.contains(FamilyDate(kind: .birthday(name: "Ava", relationship: "daughter"), month: 3, day: 14, year: 2021)))
    #expect(dates.contains(FamilyDate(kind: .anniversary(partnerName: "Priya"), month: 11, day: 20, year: 2016)))
    #expect(dates.count == 2)   // Priya and Jo have no birthdays saved
}

@Test
func familyScopeIsCloseByDefaultWithKeptWarmOptional() {
    #expect(FamilyScope.tiers(includeKeptWarm: false) == [.innerCircle, .close])
    #expect(FamilyScope.tiers(includeKeptWarm: true) == [.innerCircle, .close, .keptWarm])
}

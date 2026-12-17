import CoreData
import Foundation
import Testing
@testable import Hearth

@MainActor
private func makeStore() -> PersonStore {
    let container = NSPersistentContainer(name: "Hearth", managedObjectModel: HearthModel.shared)
    let description = NSPersistentStoreDescription()
    description.type = NSInMemoryStoreType
    container.persistentStoreDescriptions = [description]
    container.loadPersistentStores { _, error in precondition(error == nil) }
    return PersonStore(context: container.viewContext)
}

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

@Test
func rosterHoldsRandomIDsAndSaltedHashesOnly() throws {
    let id = UUID()
    let roster = MacSyncClient.roster(for: [(id, ["4155550100", "jane@example.com", "4155550100"])], salt: "s")
    #expect(roster.people.count == 1)
    #expect(roster.people[0].id == id.uuidString)
    #expect(roster.people[0].keys == [MatchKey.hash("4155550100", salt: "s"), MatchKey.hash("jane@example.com", salt: "s")].sorted())
    let json = String(decoding: try JSONEncoder().encode(roster), as: UTF8.self)
    #expect(!json.contains("4155550100") && !json.contains("jane"))
}

@Test
func everyRosterUsesAFreshSalt() {
    let people = [(UUID(), ["4155550100"])]
    #expect(MacSyncClient.roster(for: people).salt != MacSyncClient.roster(for: people).salt)
}

@Test @MainActor
func reportUpdatesLastNotedOnlyWhenNewer() throws {
    let store = makeStore()
    let jane = try #require(store.findOrCreatePerson(named: "Jane"))
    let sam = try #require(store.findOrCreatePerson(named: "Sam"))
    let recent = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 15)))
    store.recordInteraction(with: sam, kind: .call, source: .userLogged, date: recent)

    let now = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 18)))
    let report = SyncReport(generatedAt: now, lastContact: [
        jane.id.uuidString: "2026-12-16",
        sam.id.uuidString: "2026-12-01",       // older than what Hearth knows: ignored
        UUID().uuidString: "2026-12-16",       // nobody in Hearth: ignored
    ])
    #expect(store.applyMacSync(report, now: now, calendar: utc) == 1)

    let noted = try #require(store.interactions(for: jane).first)
    #expect(noted.source == InteractionSource.macSync.rawValue)
    #expect(utc.component(.hour, from: noted.date) == 12)
    #expect(store.lastInteraction(for: sam) == recent)

    // Applying the same report again changes nothing.
    #expect(store.applyMacSync(report, now: now, calendar: utc) == 0)
}

@Test @MainActor
func aSyncedDayLaterTodayIsHeldToNow() throws {
    let store = makeStore()
    let jane = try #require(store.findOrCreatePerson(named: "Jane"))
    let morning = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 8)))
    store.applyMacSync(SyncReport(generatedAt: morning, lastContact: [jane.id.uuidString: "2026-12-17"]), now: morning, calendar: utc)
    #expect(store.lastInteraction(for: jane) == morning)
}

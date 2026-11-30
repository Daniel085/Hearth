import Testing
import Foundation
import CoreData
@testable import Hearth

/// Covers the store operations the detail view drives. The SwiftUI layer can't be
/// exercised headlessly, but these are the parts that can actually corrupt data.
@MainActor
private func makeStore() -> PersonStore {
    let container = NSPersistentContainer(name: "Hearth", managedObjectModel: HearthModel.shared)
    let description = NSPersistentStoreDescription()
    description.type = NSInMemoryStoreType
    container.persistentStoreDescriptions = [description]
    container.loadPersistentStores { _, error in precondition(error == nil) }
    return PersonStore(context: container.viewContext)
}

@Test @MainActor
func tierChangesPersistAndDriveCadence() {
    let store = makeStore()
    let person = store.findOrCreatePerson(named: "Sam")!

    store.setTier(.innerCircle, for: person)
    #expect(store.scoringInputs()[0].tier == .innerCircle)
    // With no override, cadence follows the tier.
    #expect(store.scoringInputs()[0].cadenceDays == 7)

    store.setTier(.distant, for: person)
    #expect(store.scoringInputs()[0].cadenceDays == 365)
}

@Test @MainActor
func customCadenceOverridesTierAndClearsBackToNil() {
    let store = makeStore()
    let person = store.findOrCreatePerson(named: "Sam", tier: .distant)!

    store.setCadenceTargetDays(14, for: person)
    #expect(store.scoringInputs()[0].cadenceDays == 14)

    // Turning the toggle off must fall back to the tier default, not to zero —
    // a zero cadence would make overdueRatio undefined.
    store.setCadenceTargetDays(nil, for: person)
    #expect(store.scoringInputs()[0].cadenceTargetDays == nil)
    #expect(store.scoringInputs()[0].cadenceDays == 365)
}

@Test @MainActor
func renamingKeepsTheSamePersonAndTheirData() {
    let store = makeStore()
    let person = store.findOrCreatePerson(named: "Sara")!
    store.recordInteraction(with: person, kind: .call, source: .userLogged)

    store.setDisplayName("Sarah Chen", for: person)

    #expect(store.allPeople().count == 1)
    #expect(store.person(named: "Sarah Chen") != nil)
    #expect(store.interactions(for: person).count == 1)
}

@Test @MainActor
func renamingToBlankIsIgnored() {
    let store = makeStore()
    let person = store.findOrCreatePerson(named: "Sam")!
    store.setDisplayName("   ", for: person)
    #expect(person.displayName == "Sam")
}

@Test @MainActor
func interactionHistoryIsNewestFirst() {
    let store = makeStore()
    let person = store.findOrCreatePerson(named: "Sam")!
    let old = Date(timeIntervalSince1970: 1_000_000)
    let recent = Date(timeIntervalSince1970: 2_000_000)
    store.recordInteraction(with: person, kind: .call, source: .userLogged, date: old)
    store.recordInteraction(with: person, kind: .message, source: .userLogged, date: recent)

    let history = store.interactions(for: person)
    #expect(history.first?.date == recent)
    #expect(history.last?.date == old)
}

@Test @MainActor
func unmutingRestoresSomeoneToTheLaunchpad() {
    // Muting must not be a one-way door — the People list is the route back.
    let store = makeStore()
    let person = store.findOrCreatePerson(named: "Sam")!
    store.recordInteraction(with: person, kind: .call, source: .userLogged,
                            date: Date(timeIntervalSince1970: 1_000_000))

    store.setMuted(true, for: person)
    #expect(RelationshipScorer().rank(store.scoringInputs(), now: Date()).isEmpty)

    store.setMuted(false, for: person)
    #expect(!RelationshipScorer().rank(store.scoringInputs(), now: Date()).isEmpty)
}

import Foundation
import Testing
@testable import HearthSparkCore

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}
private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 9) -> Date {
    utc.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
}

// MARK: - Encryption

@Test
func sealedFilesOpenOnlyWithTheSameKey() throws {
    let key = HearthSync.newKey()
    let roster = SyncRoster(salt: "s", people: [.init(id: "A", keys: ["k1"])])
    let sealed = try HearthSync.seal(roster, key: key)

    #expect(try HearthSync.open(SyncRoster.self, from: sealed, key: key) == roster)
    // Ciphertext, not JSON: nothing readable in iCloud Drive.
    #expect(!String(decoding: sealed, as: UTF8.self).contains("people"))

    #expect(throws: SyncError.wrongKey) { try HearthSync.open(SyncRoster.self, from: sealed, key: HearthSync.newKey()) }

    var tampered = sealed
    tampered[tampered.count / 2] ^= 0xFF
    #expect(throws: SyncError.wrongKey) { try HearthSync.open(SyncRoster.self, from: tampered, key: key) }

    #expect(throws: SyncError.unreadable) { try HearthSync.open(SyncRoster.self, from: Data([1, 2, 3]), key: key) }
    #expect(throws: SyncError.badKey) { try HearthSync.seal(roster, key: "not-a-key") }
}

@Test
func eachKeyIsFresh() {
    #expect(HearthSync.newKey() != HearthSync.newKey())
    #expect(Data(base64Encoded: HearthSync.newKey())?.count == 32)
}

// MARK: - The report

private func stats(last: Date?) -> HandleStats {
    var s = HandleStats()
    s.last = last
    return s
}

@Test
func reportCoversOnlyRosterPeopleWithTheirLatestDay() {
    let salt = "salt"
    let roster = SyncRoster(salt: salt, people: [
        .init(id: "jane-id", keys: [MatchKey.hash("4155550100", salt: salt), MatchKey.hash("jane@example.com", salt: salt)]),
        .init(id: "quiet-id", keys: [MatchKey.hash("2125550123", salt: salt)]),
    ])
    let now = day(2026, 12, 17, hour: 15)
    let report = SyncReport.build(roster: roster, interactions: [
        "4155550100": stats(last: day(2026, 12, 10)),
        "jane@example.com": stats(last: day(2026, 12, 16)),   // newer: wins
        "9995550000": stats(last: day(2026, 12, 17)),        // not on the roster: never reported
    ], now: now, calendar: utc)

    #expect(report.lastContact == ["jane-id": "2026-12-16"])   // quiet-id: nothing seen, left out
    #expect(report.generatedAt == now)
}

@Test
func reportNeverClaimsAFutureDay() {
    let roster = SyncRoster(salt: "s", people: [.init(id: "x", keys: [MatchKey.hash("4155550100", salt: "s")])])
    let report = SyncReport.build(roster: roster, interactions: ["4155550100": stats(last: day(2027, 1, 5))],
                                  now: day(2026, 12, 17), calendar: utc)
    #expect(report.lastContact["x"] == "2026-12-17")
}

@Test
func reportCarriesNothingButIDsAndDays() throws {
    let roster = SyncRoster(salt: "s", people: [.init(id: "x", keys: [MatchKey.hash("4155550100", salt: "s")])])
    var calls = HandleStats()
    calls.callsLastYear = 12
    calls.sentLastYear = 400
    calls.last = day(2026, 12, 1)
    let report = SyncReport.build(roster: roster, interactions: ["4155550100": calls], now: day(2026, 12, 17), calendar: utc)
    let json = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
    for leak in ["4155550100", "400", "calls", "sent"] {
        #expect(!json.contains(leak), "report leaked \(leak)")
    }
    #expect(report.lastContact == ["x": "2026-12-01"])
}

@Test
func daysRoundTripAtNoon() {
    #expect(HearthSync.day(day(2026, 3, 9), calendar: utc) == "2026-03-09")
    let noon = HearthSync.date(fromDay: "2026-03-09", calendar: utc)
    #expect(noon.map { utc.component(.hour, from: $0) } == 12)
    #expect(HearthSync.date(fromDay: "soon", calendar: utc) == nil)
}

// MARK: - Pairing

@Test
func sparkFilesCarryTheKeyOnlyWhenSyncIsOn() throws {
    var file = SparkFile(createdMonth: "2026-12", salt: "s", people: [])
    #expect(try SparkFile.decode(file.encoded()).syncKey == nil)   // older files still open
    file.syncKey = HearthSync.newKey()
    #expect(try SparkFile.decode(file.encoded()).syncKey == file.syncKey)
}

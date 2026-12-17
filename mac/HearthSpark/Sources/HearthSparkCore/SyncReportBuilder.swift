import Foundation

// Mac only: needs Spark's interaction counts, which the iOS app doesn't compile.

extension SyncReport {
    /// Builds the report from Spark's counted interactions, for roster people only.
    ///
    /// Spark hashes the handles it already has with the roster's salt and looks them
    /// up. Anyone not on the roster is never reported.
    public static func build(
        roster: SyncRoster,
        interactions: [String: HandleStats],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> SyncReport {
        var owner: [String: String] = [:]
        for person in roster.people {
            for key in person.keys { owner[key] = person.id }
        }
        var latest: [String: Date] = [:]
        for (handle, stats) in interactions {
            guard let last = stats.last,
                  let id = owner[MatchKey.hash(handle, salt: roster.salt)] else { continue }
            // Never report a future date, whatever a database's clock says.
            let date = min(last, now)
            if latest[id].map({ date > $0 }) ?? true { latest[id] = date }
        }
        return SyncReport(
            generatedAt: now,
            lastContact: latest.mapValues { HearthSync.day($0, calendar: calendar) }
        )
    }
}

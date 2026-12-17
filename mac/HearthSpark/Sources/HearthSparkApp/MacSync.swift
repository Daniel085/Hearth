import Foundation
import HearthSparkCore
import ServiceManagement

/// "Keep Hearth up to date": the opt-in background sync on the Mac.
///
/// Off by default. While on, a LaunchAgent reruns this app with `--sync` every few
/// hours. Each run reads Hearth's encrypted roster from iCloud Drive, counts who and
/// when for those people only, writes the encrypted report, and exits. Nothing else is
/// written; the run keeps no log.
enum MacSync {
    static let agentPlist = "com.danielororke.HearthSpark.sync.plist"
    private static let enabledKey = "sync.enabled"
    private static let sourcesKey = "sync.sources"
    private static let lastRunKey = "sync.lastRun"

    static var agent: SMAppService { .agent(plistName: agentPlist) }

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// When the background job last wrote a report — shown to the user, nothing more.
    static var lastRun: Date? { UserDefaults.standard.object(forKey: lastRunKey) as? Date }

    /// The sources the background job may read, as the user last chose in the app.
    static var sources: Set<SparkSource> {
        get {
            // Only who-and-when sources; a LinkedIn export is a one-off file, not
            // something to re-read in the background.
            let raw = UserDefaults.standard.stringArray(forKey: sourcesKey) ?? SparkSource.handleSources.map(\.rawValue)
            return Set(raw.compactMap(SparkSource.init(rawValue:))).intersection(SparkSource.handleSources)
        }
        set {
            let kept = newValue.intersection(SparkSource.handleSources)
            UserDefaults.standard.set(kept.map(\.rawValue).sorted(), forKey: sourcesKey)
        }
    }

    /// Turns sync on: makes a key if there isn't one, creates the iCloud Drive folder,
    /// and registers the background job. Returns the key to hand to the iPhone.
    static func enable(sources: Set<SparkSource>) throws -> String {
        let key = SyncKeychain.read() ?? {
            let fresh = HearthSync.newKey()
            SyncKeychain.save(fresh)
            return fresh
        }()
        try FileManager.default.createDirectory(at: HearthSync.macFolder, withIntermediateDirectories: true)
        self.sources = sources
        UserDefaults.standard.set(true, forKey: enabledKey)
        if agent.status != .enabled { try agent.register() }
        return key
    }

    /// Turns sync off and removes what it kept: the background job, the key, Spark's
    /// report in iCloud Drive and the settings. Hearth's roster is Hearth's to remove.
    static func disable() {
        try? agent.unregister()
        SyncKeychain.delete()
        try? FileManager.default.removeItem(at: HearthSync.macFolder.appendingPathComponent(HearthSync.reportFile))
        for key in [enabledKey, sourcesKey, lastRunKey] { UserDefaults.standard.removeObject(forKey: key) }
    }

    enum RunResult: Equatable {
        case wrote(people: Int)
        case notEnabled
        case noRosterYet
        case failed(String)
    }

    /// One background run. Headless; never prompts.
    @discardableResult
    static func run(now: Date = Date()) -> RunResult {
        guard isEnabled, let key = SyncKeychain.read() else { return .notEnabled }
        let folder = HearthSync.macFolder
        guard let sealed = try? Data(contentsOf: folder.appendingPathComponent(HearthSync.rosterFile)) else {
            return .noRosterYet
        }
        do {
            let roster = try HearthSync.open(SyncRoster.self, from: sealed, key: key)
            let (interactions, _) = SparkScan.gather(sources) { try $0.read(now: now) }
            let report = SyncReport.build(roster: roster, interactions: interactions, now: now)
            try HearthSync.seal(report, key: key)
                .write(to: folder.appendingPathComponent(HearthSync.reportFile), options: .atomic)
            UserDefaults.standard.set(now, forKey: lastRunKey)
            return .wrote(people: report.lastContact.count)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}

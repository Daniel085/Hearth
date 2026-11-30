import Foundation

/// Evidence, from the rest of a LinkedIn export, that a connection is more than a click.
///
/// LinkedIn doesn't export messages, so this is the best closeness signal on offer:
/// who endorsed or recommended whom, who wrote a note with their invitation, and who
/// works where the user worked. Most connections have none of it — on a real 860-person
/// export, 81% had no signal at all — which is exactly what makes it useful for
/// floating the few that matter to the top of a long list.
struct LinkedInSignals: Sendable {
    var endorsedYou: [String: Int] = [:]        // keyed by profile slug
    var youEndorsed: [String: Int] = [:]
    var recommendedYou: Set<String> = []        // keyed by lowercased full name
    var youRecommended: Set<String> = []
    var personalInvites: Set<String> = []       // profile slug
    var positions: [Position] = []

    struct Position: Sendable, Equatable {
        let company: String
        let start: Date
        /// Nil while the user still works there.
        let end: Date?
    }

    var isEmpty: Bool {
        endorsedYou.isEmpty && youEndorsed.isEmpty && recommendedYou.isEmpty
            && youRecommended.isEmpty && personalInvites.isEmpty && positions.isEmpty
    }
}

/// Why a connection is suggested, strongest reason first.
public struct LinkedInSuggestion: Sendable, Equatable {
    public let score: Double
    public let reasons: [String]
    /// A recommendation, endorsement or note — something one of you did for the other.
    public var personal: Bool = false
    /// The user's employer this person works at now, as the user's own history names it.
    public var employer: String?
    /// They connected while the user worked there: likely colleagues, not just namesakes.
    public var overlapped: Bool = false

    public init(score: Double, reasons: [String], personal: Bool = false, employer: String? = nil, overlapped: Bool = false) {
        self.score = score
        self.reasons = reasons
        self.personal = personal
        self.employer = employer
        self.overlapped = overlapped
    }
}

/// One continuous time at an employer. Promotions are separate rows in the export;
/// a stay merges them, so one employer appears once, spanning all of them.
public struct EmployerStay: Sendable, Equatable, Hashable {
    public let company: String
    public let start: Date
    /// Nil while the user still works there.
    public let end: Date?
}

extension LinkedInSignals {

    /// Reads every signal file present in an export. Missing files are skipped: users
    /// may hand over a partial archive, and LinkedIn's file list changes over time.
    static func read(fromExportFolder folder: URL) -> LinkedInSignals {
        func text(_ name: String) -> String? {
            guard let url = LinkedInExport.find(name, in: folder),
                  let data = try? Data(contentsOf: url)
            else { return nil }
            return try? LinkedInConnectionsParser.decode(data)
        }
        return parse(
            endorsementsReceived: text("Endorsement_Received_Info.csv"),
            endorsementsGiven: text("Endorsement_Given_Info.csv"),
            recommendationsReceived: text("Recommendations_Received.csv"),
            recommendationsGiven: text("Recommendations_Given.csv"),
            invitations: text("Invitations.csv"),
            positions: text("Positions.csv")
        )
    }

    static func parse(
        endorsementsReceived: String? = nil,
        endorsementsGiven: String? = nil,
        recommendationsReceived: String? = nil,
        recommendationsGiven: String? = nil,
        invitations: String? = nil,
        positions: String? = nil
    ) -> LinkedInSignals {
        typealias P = LinkedInConnectionsParser
        var signals = LinkedInSignals()

        for record in endorsementsReceived.flatMap({ P.records($0, requiring: ["endorser public url"]) }) ?? [] {
            if let slug = profileSlug(record["endorser public url"]) {
                signals.endorsedYou[slug, default: 0] += 1
            }
        }
        for record in endorsementsGiven.flatMap({ P.records($0, requiring: ["endorsee public url"]) }) ?? [] {
            if let slug = profileSlug(record["endorsee public url"]) {
                signals.youEndorsed[slug, default: 0] += 1
            }
        }
        // Recommendations carry names but no profile link, so they match by name.
        for record in recommendationsReceived.flatMap({ P.records($0, requiring: ["first name", "last name"]) }) ?? [] {
            signals.recommendedYou.insert(nameKey(record["first name"], record["last name"]))
        }
        for record in recommendationsGiven.flatMap({ P.records($0, requiring: ["first name", "last name"]) }) ?? [] {
            signals.youRecommended.insert(nameKey(record["first name"], record["last name"]))
        }
        // An invitation with a written note, in either direction. Most are sent blank;
        // taking the time to write one says something.
        for record in invitations.flatMap({ P.records($0, requiring: ["direction"]) }) ?? []
        where record["message"] != nil {
            let url = record["direction"]?.uppercased() == "OUTGOING"
                ? record["inviteeprofileurl"] : record["inviterprofileurl"]
            if let slug = profileSlug(url) { signals.personalInvites.insert(slug) }
        }
        for record in positions.flatMap({ P.records($0, requiring: ["company name", "started on"]) }) ?? [] {
            guard let company = record["company name"],
                  let start = record["started on"].flatMap(P.parseDate)
            else { continue }
            signals.positions.append(Position(
                company: company,
                start: start,
                end: record["finished on"].flatMap(P.parseDate)
            ))
        }
        return signals
    }

    // MARK: - Ranking

    /// Scores a connection, or nil if nothing links them to the user.
    ///
    /// Weights favour effort: a written recommendation outweighs any number of
    /// one-tap endorsements, and endorsement counts are capped so a prolific endorser
    /// can't outrank a recommendation on volume alone.
    func suggestion(for connection: LinkedInConnection, now: Date = Date()) -> LinkedInSuggestion? {
        var score = 0.0
        var reasons: [(weight: Double, text: String)] = []
        func add(_ weight: Double, _ text: String) {
            score += weight
            reasons.append((weight, text))
        }

        let name = Self.nameKey(connection.firstName, connection.lastName)
        let slug = Self.profileSlug(connection.profileURL?.absoluteString)

        if recommendedYou.contains(name) { add(5, "Recommended you") }
        if youRecommended.contains(name) { add(5, "You recommended them") }
        if let slug {
            if let n = endorsedYou[slug] { add(Double(min(n, 5)), n == 1 ? "Endorsed you" : "Endorsed you \(n)×") }
            if let n = youEndorsed[slug] { add(Double(min(n, 5)), "You endorsed them") }
            if personalInvites.contains(slug) { add(2, "Wrote a note when connecting") }
        }

        let personal = score > 0
        var employer: String?
        var overlapped = false
        if let company = connection.company {
            // One employer often spans several positions (promotions are separate
            // rows), so check every stint, not just the first.
            let stints = positions.filter { Self.sameCompany($0.company, company) }
            // Connecting while the user worked there is the best available hint they
            // overlapped: the export only has each connection's *current* company,
            // with no history or dates, so true overlap can't be computed.
            if let connected = connection.connectedOn,
               let stint = stints.first(where: { connected >= $0.start && connected <= ($0.end ?? now) }) {
                add(3, "Colleague at \(stint.company)")
                employer = stay(for: stint.company)?.company ?? stint.company
                overlapped = true
            } else if let stint = stints.first {
                add(1, "Works at \(stint.company)")
                employer = stay(for: stint.company)?.company ?? stint.company
            }
        }

        guard score > 0 else { return nil }
        return LinkedInSuggestion(
            score: score,
            reasons: reasons.sorted { $0.weight > $1.weight }.map(\.text),
            personal: personal,
            employer: employer,
            overlapped: overlapped
        )
    }

    // MARK: - Employer history

    /// The user's time at each employer, newest first, with back-to-back roles at the
    /// same company merged into one stay.
    public var stays: [EmployerStay] {
        var merged: [EmployerStay] = []
        for position in positions.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, Self.sameCompany(last.company, position.company) {
                let end: Date? = (last.end == nil || position.end == nil) ? nil : max(last.end!, position.end!)
                merged[merged.count - 1] = EmployerStay(company: last.company, start: last.start, end: end)
            } else {
                merged.append(EmployerStay(company: position.company, start: position.start, end: position.end))
            }
        }
        return merged.reversed()
    }

    /// Where the user worked on a given date — the newest stay covering it.
    public func stay(at date: Date, now: Date = Date()) -> EmployerStay? {
        stays.first { date >= $0.start && date <= ($0.end ?? now) }
    }

    /// The most recent stay at a company, matched the same way connections are.
    public func stay(for company: String) -> EmployerStay? {
        stays.first { Self.sameCompany($0.company, company) }
    }

    // MARK: - Matching

    /// The `in/<slug>` part of a profile URL, which is stable across http/https,
    /// "www.", trailing slashes and query strings.
    static func profileSlug(_ url: String?) -> String? {
        guard let url = url?.lowercased(),
              let range = url.range(of: "linkedin.com/in/")
        else { return nil }
        let slug = url[range.upperBound...].prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        return slug.isEmpty ? nil : String(slug).removingPercentEncoding ?? String(slug)
    }

    static func nameKey(_ first: String?, _ last: String?) -> String {
        [first, last].compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ").lowercased()
    }

    /// Whether two company names are the same employer.
    ///
    /// One name's words must *begin* the other's — so "Northwind" matches "NORTHWIND
    /// Traders, Inc." and "Tailspin Labs" matches "Tailspin!", but "Springfield" does
    /// not match "UC Springfield". Slash-separated histories like "Litware/Fabrikam/Adatum"
    /// match on any part.
    static func sameCompany(_ a: String, _ b: String) -> Bool {
        let aParts = a.split(separator: "/").map(companyWords)
        let bParts = b.split(separator: "/").map(companyWords)
        for x in aParts where !x.isEmpty {
            for y in bParts where !y.isEmpty {
                let (short, long) = x.count <= y.count ? (x, y) : (y, x)
                if Array(long.prefix(short.count)) == short { return true }
            }
        }
        return false
    }

    private static let legalSuffixes: Set<String> = ["inc", "llc", "ltd", "corp", "corporation", "co", "plc", "gmbh"]

    private static func companyWords(_ name: Substring) -> [String] {
        name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !legalSuffixes.contains($0) }
    }
}

/// Locating files inside an unzipped LinkedIn export.
enum LinkedInExport {
    /// Finds a file by name, case-insensitively, up to two folders deep — the Files
    /// app sometimes unzips into an extra enclosing folder.
    static func find(_ name: String, in folder: URL) -> URL? {
        let target = name.lowercased()
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return nil }
        for case let url as URL in enumerator {
            if enumerator.level > 3 { enumerator.skipDescendants(); continue }
            if url.lastPathComponent.lowercased() == target { return url }
        }
        return nil
    }
}

// MARK: - List order

/// One section of the LinkedIn picker, in the order the user sees them.
struct LinkedInListSection: Identifiable, Sendable {
    enum Kind: Hashable, Sendable {
        /// Recommended, endorsed, or wrote a note — strongest first.
        case personal
        /// Works at one of the user's employers now.
        case worksAt(EmployerStay)
        /// No other signal; connected while the user was at this employer. The
        /// export only has *current* companies, so this is how former colleagues
        /// who've moved on can still be found.
        case connectedDuring(EmployerStay)
        /// Connected before, between or after the user's recorded jobs.
        case otherTimes
        /// No job history to group by (Connections.csv on its own).
        case all
    }

    let kind: Kind
    let connections: [LinkedInConnection]

    var id: String {
        switch kind {
        case .personal: "personal"
        case let .worksAt(stay): "works-\(stay.company)-\(stay.start.timeIntervalSince1970)"
        case let .connectedDuring(stay): "during-\(stay.company)-\(stay.start.timeIntervalSince1970)"
        case .otherTimes: "other"
        case .all: "all"
        }
    }
}

extension LinkedInSignals {

    /// Groups connections so the order explains itself: why someone is suggested,
    /// then where the user worked when they connected.
    func sections(
        for connections: [LinkedInConnection],
        suggestions: [String: LinkedInSuggestion],
        now: Date = Date()
    ) -> [LinkedInListSection] {
        let byName: (LinkedInConnection, LinkedInConnection) -> Bool = {
            $0.fullName.localizedCaseInsensitiveCompare($1.fullName) == .orderedAscending
        }
        // Newest connection first; undated ones last, alphabetically.
        let byConnected: (LinkedInConnection, LinkedInConnection) -> Bool = { a, b in
            switch (a.connectedOn, b.connectedOn) {
            case let (x?, y?): x != y ? x > y : byName(a, b)
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): byName(a, b)
            }
        }

        let stays = self.stays
        guard !stays.isEmpty || !suggestions.isEmpty else {
            return [LinkedInListSection(kind: .all, connections: connections.sorted(by: byName))]
        }

        var personal: [LinkedInConnection] = []
        var worksAt: [EmployerStay: [LinkedInConnection]] = [:]
        var during: [EmployerStay: [LinkedInConnection]] = [:]
        var other: [LinkedInConnection] = []

        for connection in connections {
            if let suggestion = suggestions[connection.id] {
                if suggestion.personal {
                    personal.append(connection)
                    continue
                }
                if let employer = suggestion.employer, let stay = stay(for: employer) {
                    worksAt[stay, default: []].append(connection)
                    continue
                }
            }
            if let date = connection.connectedOn, let stay = stay(at: date, now: now) {
                during[stay, default: []].append(connection)
            } else {
                other.append(connection)
            }
        }

        var sections: [LinkedInListSection] = []
        if !personal.isEmpty {
            sections.append(.init(kind: .personal, connections: personal.sorted {
                let (a, b) = (suggestions[$0.id]?.score ?? 0, suggestions[$1.id]?.score ?? 0)
                return a != b ? a > b : byName($0, $1)
            }))
        }
        for stay in stays {
            if let people = worksAt[stay] {
                // People who connected while the user was there first: likely colleagues.
                sections.append(.init(kind: .worksAt(stay), connections: people.sorted {
                    let (a, b) = (suggestions[$0.id]?.overlapped == true, suggestions[$1.id]?.overlapped == true)
                    return a != b ? a : byName($0, $1)
                }))
            }
        }
        for stay in stays {
            if let people = during[stay] {
                sections.append(.init(kind: .connectedDuring(stay), connections: people.sorted(by: byConnected)))
            }
        }
        if !other.isEmpty {
            sections.append(.init(kind: .otherTimes, connections: other.sorted(by: byConnected)))
        }
        return sections
    }
}

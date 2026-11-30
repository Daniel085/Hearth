import SwiftUI
import UniformTypeIdentifiers

/// Picks people out of a LinkedIn `Connections.csv` export.
///
/// A picker, not a bulk import. A LinkedIn network is hundreds of loose ties; Hearth is
/// for the few dozen people worth keeping up with. Importing everyone would bury them
/// and make the Launchpad nag about acquaintances, so nothing is selected by default.
struct LinkedInImportView: View {
    @StateObject private var store = PersonStore()

    @State private var connections: [LinkedInConnection] = []
    @State private var suggestions: [LinkedInConnection.ID: LinkedInSuggestion] = [:]
    @State private var signals = LinkedInSignals()
    @State private var existing: Set<String> = []
    @State private var selected: Set<LinkedInConnection.ID> = []
    @State private var search = ""
    @State private var tier: RelationshipTier = .keptWarm
    @State private var showingFilePicker = false
    @State private var errorMessage: String?

    var onImported: () -> Void

    var body: some View {
        Group {
            if connections.isEmpty {
                instructions
            } else {
                picker
            }
        }
        .navigationTitle("From LinkedIn")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showingFilePicker,
            allowedContentTypes: [.folder, .commaSeparatedText, .plainText]
        ) { result in
            load(result)
        }
    }

    // MARK: - Before a file is chosen

    private var instructions: some View {
        Form {
            Section {
                Label("On LinkedIn, open Settings → Data privacy → Get a copy of your data.", systemImage: "1.circle")
                Label("Request the larger data archive. It includes the endorsements and job history Hearth uses for suggestions.", systemImage: "2.circle")
                Label("LinkedIn emails a download link, usually within minutes. Save the archive to Files and tap it to unzip.", systemImage: "3.circle")
            } header: {
                Text("Get your connections")
            } footer: {
                Text("Hearth reads the export on your phone and never signs in to LinkedIn. You choose who to add.")
            }

            Section {
                Button {
                    showingFilePicker = true
                } label: {
                    Label("Choose export folder", systemImage: "folder")
                }
            } footer: {
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                } else {
                    Text("Choosing the whole folder lets Hearth suggest people from endorsements, recommendations and shared employers. Connections.csv on its own works too.")
                }
            }
        }
    }

    // MARK: - After

    private var picker: some View {
        List {
            Section {
                Picker("Add as", selection: $tier) {
                    ForEach(RelationshipTier.allCases, id: \.self) { tier in
                        Text(tier.label).tag(tier)
                    }
                }
            } footer: {
                Text("People already in Hearth keep their closeness.")
            }

            let sections = signals.sections(for: filtered, suggestions: suggestions)
            let firstDuring = sections.first { if case .connectedDuring = $0.kind { return true } else { return false } }?.id
            ForEach(sections) { section in
                Section {
                    ForEach(section.connections) { row($0) }
                } header: {
                    Text("\(title(for: section.kind)) (\(section.connections.count))")
                } footer: {
                    if case .personal = section.kind {
                        Text("Strongest first. LinkedIn doesn't export messages, so people you only talk to there won't show up as suggestions.")
                    } else if section.id == firstDuring {
                        Text("LinkedIn only shares each person's current company, so colleagues who've since moved on can't be matched. They're grouped here by where you worked when you connected, newest first.")
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Search name or company")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(selected.isEmpty ? "Add" : "Add \(selected.count)") {
                    importSelected()
                }
                .disabled(selected.isEmpty)
            }
        }
    }

    private func row(_ connection: LinkedInConnection) -> some View {
        let isSelected = selected.contains(connection.id)
        let alreadyIn = existing.contains(connection.fullName.lowercased())
        return Button {
            if isSelected { selected.remove(connection.id) } else { selected.insert(connection.id) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(connection.fullName)
                        .foregroundStyle(.primary)
                    if let detail = detailLine(connection) {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let reasons = suggestions[connection.id]?.reasons, !reasons.isEmpty {
                        Text(reasons.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.tint)
                            .lineLimit(2)
                    }
                }
                Spacer()
                if alreadyIn {
                    Text("In Hearth")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // Whole row is the hit target, not just the text and icon.
            .contentShape(Rectangle())
        }
        // Default list button styling tints every label the accent colour.
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var filtered: [LinkedInConnection] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return connections }
        return connections.filter {
            $0.fullName.localizedCaseInsensitiveContains(query)
                || ($0.company?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    /// "Designer at Acme · connected Mar 2021"
    private func detailLine(_ connection: LinkedInConnection) -> String? {
        let connected = connection.connectedOn.map {
            "connected " + $0.formatted(.dateTime.month(.abbreviated).year())
        }
        let parts = [connection.workSummary, connected].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func title(for kind: LinkedInListSection.Kind) -> String {
        switch kind {
        case .personal: "Recommended or endorsed you"
        case let .worksAt(stay): "At \(stay.company) now · you were there \(span(stay))"
        case let .connectedDuring(stay): "Connected while you were at \(stay.company) · \(span(stay))"
        case .otherTimes: "Connected at other times"
        case .all: "Connections"
        }
    }

    /// "2020–2025", "2025–now", or a single year.
    private func span(_ stay: EmployerStay) -> String {
        let calendar = Calendar.current
        let start = calendar.component(.year, from: stay.start)
        guard let end = stay.end else { return "\(start)–now" }
        let endYear = calendar.component(.year, from: end)
        return start == endYear ? "\(start)" : "\(start)–\(endYear)"
    }

    // MARK: - Actions

    private func load(_ result: Result<URL, Error>) {
        errorMessage = nil
        do {
            let url = try result.get()
            // Files from the document picker live outside the sandbox.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            // A folder is the unzipped export: read connections plus the signal files.
            // A lone CSV gives connections only, with no suggestions.
            let csv: URL
            var signals = LinkedInSignals()
            defer { self.signals = signals }
            if url.hasDirectoryPath {
                guard let found = LinkedInExport.find("Connections.csv", in: url) else {
                    errorMessage = "That folder has no Connections.csv. Choose the unzipped LinkedIn export."
                    return
                }
                csv = found
                signals = LinkedInSignals.read(fromExportFolder: url)
            } else {
                csv = url
            }

            let parsed = try LinkedInConnectionsParser.parse(data: Data(contentsOf: csv))
            guard !parsed.isEmpty else {
                errorMessage = "That file has no connections in it."
                return
            }
            existing = store.existingNames()
            let now = Date()
            suggestions = Dictionary(uniqueKeysWithValues: parsed.compactMap { connection in
                signals.suggestion(for: connection, now: now).map { (connection.id, $0) }
            })
            connections = parsed.sorted {
                $0.fullName.localizedCaseInsensitiveCompare($1.fullName) == .orderedAscending
            }
        } catch let error as LinkedInImportError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = LinkedInImportError.unreadable.errorDescription
        }
    }

    private func importSelected() {
        let chosen = connections.filter { selected.contains($0.id) }
        store.importLinkedInConnections(chosen, tier: tier)
        onImported()
    }
}

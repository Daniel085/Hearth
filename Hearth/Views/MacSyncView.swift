import SwiftUI
import UniformTypeIdentifiers

/// Setting up, checking and turning off "Keep Hearth up to date" on the iPhone.
struct MacSyncView: View {
    @StateObject private var store = PersonStore()
    @State private var paired = MacSyncClient.isPaired
    @State private var hasFolder = MacSyncClient.hasFolder
    @State private var choosingFolder = false
    @State private var confirmingOff = false
    @State private var message: String?
    @State private var syncing = false

    var body: some View {
        Form {
            Section {
                Text("When it's on, Hearth Spark on your Mac checks every few hours when you were last in touch with the people in Hearth, and Hearth uses that date to suggest who to reach out to.")
                Label("Only the date of your last contact is shared — no messages, calls or emails.", systemImage: "calendar")
                Label("It travels through iCloud Drive, encrypted with a key only your Mac and iPhone hold. Hearth's makers and Apple can't read it.", systemImage: "lock")
            } header: {
                Text("How it works")
            }
            .font(.callout)

            Section {
                step(done: paired, title: "Pair with your Mac",
                     detail: paired ? "Paired." : "In Hearth Spark, turn on “Keep Hearth up to date”, then send Hearth a Spark file by AirDrop and import it.")
                step(done: hasFolder, title: "Choose the Hearth Sync folder",
                     detail: hasFolder ? "Chosen." : "In iCloud Drive. Hearth Spark creates it when you turn updates on.")
                if !hasFolder {
                    Button("Choose Folder…") { choosingFolder = true }
                        .disabled(!paired)
                }
            } header: {
                Text("Setup")
            }

            if paired && hasFolder {
                Section {
                    LabeledContent("Last checked", value: MacSyncClient.lastSync.map { $0.formatted(.relative(presentation: .named)) } ?? "Not yet")
                    Button(syncing ? "Checking…" : "Check Now") { Task { await syncNow() } }
                        .disabled(syncing)
                } footer: {
                    Text("Hearth also checks each time you open it. New dates show as “Last noted · from your Mac”.")
                }
            }

            if paired || hasFolder {
                Section {
                    Button("Turn Off Updates", role: .destructive) { confirmingOff = true }
                } footer: {
                    Text("Removes Hearth's list from iCloud Drive and deletes the key from this iPhone. Turn it off in Hearth Spark on your Mac too.")
                }
            }

            if let message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Updates from Your Mac")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do {
                let url = try result.get()
                guard url.lastPathComponent == HearthSync.folderName else {
                    message = "Choose the folder named “\(HearthSync.folderName)” in iCloud Drive."
                    return
                }
                try MacSyncClient.setFolder(url)
                hasFolder = true
                Task { await syncNow() }
            } catch {
                message = "Couldn't use that folder: \(error.localizedDescription)"
            }
        }
        .confirmationDialog("Turn off updates from your Mac?", isPresented: $confirmingOff, titleVisibility: .visible) {
            Button("Turn Off", role: .destructive) {
                MacSyncClient.turnOff()
                paired = false
                hasFolder = false
                message = "Updates are off on this iPhone. Dates already noted stay in Hearth."
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func step(done: Bool, title: String, detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
        }
    }

    private func syncNow() async {
        syncing = true
        defer { syncing = false }
        switch await MacSyncClient.sync(store: store) {
        case .inactive:
            message = nil
        case .updated(let count):
            message = count == 0
                ? "Up to date. If your Mac hasn't run yet, new dates appear after its next check."
                : "\(count) \(count == 1 ? "person" : "people") updated from your Mac."
        case .failed(let reason):
            message = reason
        }
    }
}

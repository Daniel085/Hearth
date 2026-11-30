import CoreData
import Foundation

/// The Core Data schema from `docs/data-model.md`, defined in code.
///
/// Built programmatically rather than as an `.xcdatamodeld` bundle so the schema is
/// reviewable in a diff. The editor format is binary-ish XML that reviews poorly and
/// merges worse.
enum HearthModel {

    /// `NSManagedObjectModel` is not `Sendable`, but this instance is built once and only
    /// read afterwards. Confined to the main actor so Swift 6 can verify that, rather
    /// than left as an unchecked global.
    @MainActor
    static let shared: NSManagedObjectModel = make(version: currentVersion)

    /// Bump when the schema changes, and gate the new properties on the version in
    /// `make(version:)` so every earlier schema can still be rebuilt for migration.
    static let currentVersion = 3

    /// Every schema this app has shipped, oldest first.
    ///
    /// Because the model is built in code there is no `.xcdatamodeld` bundle for Core
    /// Data to find old versions in, so automatic lightweight migration can't work: it
    /// would fail to locate the source model and the store would refuse to open. Keeping
    /// each version reconstructible lets `PersistenceController` migrate explicitly.
    @MainActor
    static let history: [NSManagedObjectModel] =
        (1..<currentVersion).map { make(version: $0) } + [shared]

    /// Version history:
    /// 1. Initial schema.
    /// 2. Person gains work details and LinkedIn link, from the Connections import.
    /// 3. Photos removed: face groups and photo appearances are dropped. Upgrading
    ///    deletes any faceprint data an earlier version stored.
    static func make(version: Int) -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        model.versionIdentifiers = ["\(version)"]
        // Only the live model maps to the `CD…` subclasses. If past versions did too,
        // `CDPerson.entity()` would find several matches and inserts could pick the
        // wrong one. Class names aren't part of the version hash, so migration still
        // matches past stores.
        let isCurrent = version == currentVersion

        let person = NSEntityDescription()
        person.name = "CDPerson"
        if isCurrent { person.managedObjectClassName = "CDPerson" }

        let interaction = NSEntityDescription()
        interaction.name = "CDInteraction"
        if isCurrent { interaction.managedObjectClassName = "CDInteraction" }

        // Versions 1–2 only: photo appearances and face groups, from the removed Photos
        // feature. Still described so older stores can be migrated (and their face
        // data dropped); never mapped to classes, since only the current model is.
        let appearance = NSEntityDescription()
        appearance.name = "CDPhotoAppearance"

        let signal = NSEntityDescription()
        signal.name = "CDSignal"
        if isCurrent { signal.managedObjectClassName = "CDSignal" }

        let faceGroup = NSEntityDescription()
        faceGroup.name = "CDFaceGroup"
        let hasPhotos = version <= 2

        person.properties = [
            attr("id", .UUIDAttributeType),
            attr("displayName", .stringAttributeType, optional: true),
            attr("contactIdentifier", .stringAttributeType, optional: true),
            attr("birthday", .dateAttributeType, optional: true),
            attr("tier", .integer16AttributeType, default: 1),
            attr("cadenceTargetDays", .integer32AttributeType, optional: true),
            attr("isMuted", .booleanAttributeType, default: false),
            attr("createdAt", .dateAttributeType),
            attr("updatedAt", .dateAttributeType),
        ]
        if version >= 2 {
            person.properties += [
                attr("organization", .stringAttributeType, optional: true),
                attr("jobTitle", .stringAttributeType, optional: true),
                attr("linkedInURL", .stringAttributeType, optional: true),
                // When the user connected with them on LinkedIn — "known since" context.
                attr("connectedOn", .dateAttributeType, optional: true),
            ]
        }

        interaction.properties = [
            attr("id", .UUIDAttributeType),
            attr("date", .dateAttributeType),
            attr("kind", .integer16AttributeType, default: 0),
            attr("direction", .integer16AttributeType, default: 0),
            attr("source", .integer16AttributeType, default: 0),
            attr("confidence", .doubleAttributeType, default: 1.0),
        ]

        appearance.properties = [
            attr("id", .UUIDAttributeType),
            // PHAsset.localIdentifier — we store the reference, never the pixels.
            attr("localIdentifier", .stringAttributeType),
            attr("captureDate", .dateAttributeType, optional: true),
            attr("clusterID", .UUIDAttributeType, optional: true),
            attr("detectionConfidence", .floatAttributeType, default: 0.0),
            attr("captureQuality", .floatAttributeType, optional: true),
            attr("relativeSize", .doubleAttributeType, default: 0.0),
            attr("yawDegrees", .doubleAttributeType, default: 0.0),
            attr("rollDegrees", .doubleAttributeType, default: 0.0),
            attr("embedding", .binaryDataAttributeType, optional: true),
            attr("latitude", .doubleAttributeType, optional: true),
            attr("longitude", .doubleAttributeType, optional: true),
        ]

        signal.properties = [
            attr("id", .UUIDAttributeType),
            attr("kind", .integer16AttributeType, default: 0),
            attr("score", .doubleAttributeType, default: 0.0),
            attr("reasonText", .stringAttributeType, default: ""),
            attr("validUntil", .dateAttributeType),
            attr("dismissedAt", .dateAttributeType, optional: true),
        ]

        faceGroup.properties = [
            attr("id", .UUIDAttributeType),
            // Cluster identity from the last scan, so groups survive a rescan.
            attr("clusterID", .UUIDAttributeType),
            attr("createdAt", .dateAttributeType),
            // Optional user note, e.g. "as a baby" — the reason a person has more than
            // one group is usually meaningful to them.
            attr("label", .stringAttributeType, optional: true),
            // Date span of the member photos, for ordering groups chronologically.
            attr("earliestCapture", .dateAttributeType, optional: true),
            attr("latestCapture", .dateAttributeType, optional: true),
        ]

        // Relationships. Each pair must be wired as inverses or Core Data warns and
        // delete propagation misbehaves.
        link(
            from: person, name: "interactions", to: interaction, toMany: true,
            inverseName: "person", deleteRule: .cascadeDeleteRule
        )
        if hasPhotos {
            link(
                from: person, name: "appearances", to: appearance, toMany: true,
                inverseName: "person", deleteRule: .nullifyDeleteRule
            )
            link(
                from: person, name: "faceGroups", to: faceGroup, toMany: true,
                inverseName: "person", deleteRule: .cascadeDeleteRule
            )
            link(
                from: faceGroup, name: "appearances", to: appearance, toMany: true,
                inverseName: "faceGroup", deleteRule: .nullifyDeleteRule
            )
        }
        link(
            from: person, name: "signals", to: signal, toMany: true,
            inverseName: "person", deleteRule: .cascadeDeleteRule
        )

        model.entities = hasPhotos
            ? [person, interaction, appearance, signal, faceGroup]
            : [person, interaction, signal]
        return model
    }

    private static func attr(
        _ name: String,
        _ type: NSAttributeType,
        optional: Bool = false,
        default defaultValue: Any? = nil
    ) -> NSAttributeDescription {
        let a = NSAttributeDescription()
        a.name = name
        a.attributeType = type
        a.isOptional = optional
        a.defaultValue = defaultValue
        return a
    }

    /// Creates a relationship and its inverse in one step.
    private static func link(
        from: NSEntityDescription,
        name: String,
        to: NSEntityDescription,
        toMany: Bool,
        inverseName: String,
        deleteRule: NSDeleteRule
    ) {
        let forward = NSRelationshipDescription()
        forward.name = name
        forward.destinationEntity = to
        forward.minCount = 0
        forward.maxCount = toMany ? 0 : 1
        forward.deleteRule = deleteRule

        let inverse = NSRelationshipDescription()
        inverse.name = inverseName
        inverse.destinationEntity = from
        inverse.minCount = 0
        inverse.maxCount = 1
        inverse.isOptional = true
        inverse.deleteRule = .nullifyDeleteRule

        forward.inverseRelationship = inverse
        inverse.inverseRelationship = forward

        from.properties.append(forward)
        to.properties.append(inverse)
    }
}

// MARK: - Managed object subclasses

@objc(CDPerson)
final class CDPerson: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var displayName: String?
    @NSManaged var contactIdentifier: String?
    @NSManaged var birthday: Date?
    @NSManaged var tier: Int16
    @NSManaged var cadenceTargetDays: NSNumber?
    @NSManaged var isMuted: Bool
    @NSManaged var createdAt: Date
    @NSManaged var updatedAt: Date
    @NSManaged var organization: String?
    @NSManaged var jobTitle: String?
    @NSManaged var linkedInURL: String?
    @NSManaged var connectedOn: Date?
    @NSManaged var interactions: NSSet?
    @NSManaged var signals: NSSet?
}

@objc(CDInteraction)
final class CDInteraction: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var date: Date
    @NSManaged var kind: Int16
    @NSManaged var direction: Int16
    @NSManaged var source: Int16
    @NSManaged var confidence: Double
    @NSManaged var person: CDPerson?
}

@objc(CDSignal)
final class CDSignal: NSManagedObject {
    @NSManaged var id: UUID
    @NSManaged var kind: Int16
    @NSManaged var score: Double
    @NSManaged var reasonText: String
    @NSManaged var validUntil: Date
    @NSManaged var dismissedAt: Date?
    @NSManaged var person: CDPerson?
}

// MARK: - Stack

@MainActor
final class PersistenceController {
    static let shared = PersistenceController()

    let container: NSPersistentContainer

    init(inMemory: Bool = false) {
        container = NSPersistentContainer(name: "Hearth", managedObjectModel: HearthModel.shared)

        if inMemory {
            container.persistentStoreDescriptions.first?.url = URL(fileURLWithPath: "/dev/null")
        } else if let url = container.persistentStoreDescriptions.first?.url {
            do {
                try Self.migrateIfNeeded(storeAt: url)
            } catch {
                // Left to the load below, which fails loudly with the store's real error.
                print("Hearth store migration failed: \(error)")
            }
        }

        container.loadPersistentStores { _, error in
            if let error {
                // Fatal during development so schema mistakes surface immediately rather
                // than silently degrading to an app with no storage.
                fatalError("Core Data failed to load: \(error)")
            }
        }
        container.viewContext.automaticallyMergesChangesFromParent = true
    }

    /// Upgrades an on-disk store written by an earlier schema to the current one.
    ///
    /// Lightweight (inferred) mapping is enough while changes stay additive. The
    /// migration writes to a side file and only replaces the original once it succeeds,
    /// so a failure leaves the user's data as it was.
    static func migrateIfNeeded(storeAt url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            type: .sqlite, at: url
        )
        let current = HearthModel.shared
        if current.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata) { return }

        guard let source = HearthModel.history.last(where: {
            $0.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata)
        }) else { return }

        let mapping = try NSMappingModel.inferredMappingModel(
            forSourceModel: source, destinationModel: current
        )
        let staging = url.deletingLastPathComponent()
            .appendingPathComponent("Hearth-migrating.sqlite")
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: current)
        removeStoreFiles(at: staging)

        let manager = NSMigrationManager(sourceModel: source, destinationModel: current)
        try manager.migrateStore(
            from: url, type: .sqlite, mapping: mapping, to: staging, type: .sqlite
        )
        try coordinator.replacePersistentStore(
            at: url, withPersistentStoreFrom: staging, type: .sqlite
        )
        removeStoreFiles(at: staging)
    }

    /// Deletes a SQLite store and its sidecars. `destroyPersistentStore` leaves an
    /// empty database file behind, which would block the next migration attempt.
    private static func removeStoreFiles(at url: URL) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + suffix))
        }
    }
}

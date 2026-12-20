#if DEBUG
import CoreData
import Foundation
import OSLog
import SwiftData

/// `-LiftlyInitializeCloudKitSchema` creates every record type and field the models define
/// in the iCloud container's Development environment, including fields the app has never
/// saved a value for. Deploy them to Production in the CloudKit Console before shipping:
/// a field missing from Production makes every record that sets it fail to sync.
///
/// This follows Apple's SwiftData recipe for initializing the schema, but on a temporary
/// store, so the app's own store is never opened or changed. It runs at most once per
/// launch, before the CloudKit store opens, and needs an iCloud account on the device.
enum DebugCloudKitSchema {
    private static let containerIdentifier = "iCloud.com.matthewstone.liftly"
    private static let logger = Logger(subsystem: "com.matthewstone.liftly", category: "Persistence")
    private static var hasRun = false

    private enum SchemaError: Error {
        case modelUnavailable
    }

    static func initializeIfRequested() {
        guard !hasRun, ProcessInfo.processInfo.arguments.contains("-LiftlyInitializeCloudKitSchema") else { return }
        hasRun = true

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "LiftlyCloudKitSchema-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Releases the Core Data container before the app's SwiftData container opens.
            try autoreleasepool {
                try initializeSchema(storeURL: directory.appending(path: "Schema.store"))
            }
            logger.notice("Initialized the CloudKit development schema.")
        } catch {
            logger.error("Couldn't initialize the CloudKit schema: \(String(describing: error), privacy: .public)")
        }
    }

    private static func initializeSchema(storeURL: URL) throws {
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: AppDataStore.modelTypes) else {
            throw SchemaError.modelUnavailable
        }
        let description = NSPersistentStoreDescription(url: storeURL)
        description.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(
            containerIdentifier: containerIdentifier
        )
        // Loads synchronously, so the store is ready before the schema is initialized.
        description.shouldAddStoreAsynchronously = false

        let container = NSPersistentCloudKitContainer(name: "LiftlySchema", managedObjectModel: model)
        container.persistentStoreDescriptions = [description]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }

        try container.initializeCloudKitSchema()
        for store in container.persistentStoreCoordinator.persistentStores {
            try container.persistentStoreCoordinator.remove(store)
        }
    }
}
#endif

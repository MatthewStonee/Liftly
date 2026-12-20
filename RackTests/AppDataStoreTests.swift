import Foundation
import SwiftData
import Testing
@testable import Rack

struct StoreOpeningFailure: Error {}

/// Records store-opening attempts and fails the configured kinds.
@MainActor
final class StoreOpeningRecorder {
    var failingKinds: Set<PersistentStoreKind>
    let container: ModelContainer
    private(set) var attempts: [PersistentStoreKind] = []
    private(set) var preparedContainers: [ModelContainer] = []

    init(failingKinds: Set<PersistentStoreKind> = []) throws {
        self.failingKinds = failingKinds
        container = try TestStore.makeInMemoryContainer()
    }

    func makeDataStore() -> AppDataStore {
        AppDataStore(
            openContainer: { [self] kind in
                attempts.append(kind)
                if failingKinds.contains(kind) {
                    throw StoreOpeningFailure()
                }
                return container
            },
            prepareContainer: { [self] container in
                preparedContainers.append(container)
            }
        )
    }
}

@MainActor
struct AppDataStoreTests {
    @Test func opensTheCloudKitStoreFirst() async throws {
        let recorder = try StoreOpeningRecorder()
        let dataStore = recorder.makeDataStore()

        await dataStore.open()

        #expect(recorder.attempts == [.cloudKit])
        #expect(dataStore.container === recorder.container)
        #expect(!dataStore.isCloudSyncUnavailable)
        #expect(recorder.preparedContainers.count == 1)
    }

    @Test func fallsBackToTheLocalStoreWhenCloudKitFails() async throws {
        let recorder = try StoreOpeningRecorder(failingKinds: [.cloudKit])
        let dataStore = recorder.makeDataStore()

        await dataStore.open()

        #expect(recorder.attempts == [.cloudKit, .localOnly])
        #expect(dataStore.container === recorder.container)
        #expect(dataStore.isCloudSyncUnavailable)
        #expect(recorder.preparedContainers.count == 1)
    }

    @Test func failsWithoutPreparingAnythingWhenBothStoresFail() async throws {
        let recorder = try StoreOpeningRecorder(failingKinds: [.cloudKit, .localOnly])
        let dataStore = recorder.makeDataStore()

        await dataStore.open()

        #expect(recorder.attempts == [.cloudKit, .localOnly])
        #expect(dataStore.phase.isFailed)
        #expect(dataStore.container == nil)
        #expect(!dataStore.isOpening)
        #expect(recorder.preparedContainers.isEmpty)
    }

    @Test func retryOpensTheStoreAfterAFailure() async throws {
        let recorder = try StoreOpeningRecorder(failingKinds: [.cloudKit, .localOnly])
        let dataStore = recorder.makeDataStore()
        await dataStore.open()
        #expect(dataStore.phase.isFailed)

        recorder.failingKinds = []
        await dataStore.open()

        #expect(recorder.attempts == [.cloudKit, .localOnly, .cloudKit])
        #expect(dataStore.container === recorder.container)
        #expect(!dataStore.isCloudSyncUnavailable)
        #expect(recorder.preparedContainers.count == 1)
    }

    @Test func ignoresOpenRequestsWhileOpeningAndOnceReady() async throws {
        let recorder = try StoreOpeningRecorder()
        let dataStore = recorder.makeDataStore()

        async let first: Void = dataStore.open()
        async let second: Void = dataStore.open()
        _ = await (first, second)
        await dataStore.open()

        #expect(recorder.attempts == [.cloudKit])
        #expect(recorder.preparedContainers.count == 1)
    }

    @Test func failedOpeningLeavesStoreFilesAndMaintenanceFlagsIntact() async throws {
        let directory = try TestStore.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appending(path: "default.store")
        let unreadableStore = Data("not a SQLite database".utf8)
        try unreadableStore.write(to: storeURL)

        let defaults = UserDefaults.standard
        let flagKeys = ["exerciseLibrarySeeded", "prBackfillComplete"]
        let originalFlags = flagKeys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(flagKeys, originalFlags) {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }
        for key in flagKeys {
            defaults.set(true, forKey: key)
        }

        // Both attempts hit the unreadable store, as a damaged real store would.
        let dataStore = AppDataStore(openContainer: { _ in
            try TestStore.makeOnDiskContainer(at: storeURL)
        })
        await dataStore.open()
        await dataStore.open()

        #expect(dataStore.phase.isFailed)
        #expect(try Data(contentsOf: storeURL) == unreadableStore)
        #expect(flagKeys.allSatisfy { defaults.bool(forKey: $0) })
    }
}

/// Startup maintenance changes the user's data on every launch: it merges and deletes
/// duplicate library exercises, restores missing ones, repairs rep targets, and backfills
/// PR flags. Each test records its flags in its own `UserDefaults` suite, so it can't
/// race `failedOpeningLeavesStoreFilesAndMaintenanceFlagsIntact` or the host app's
/// own launch maintenance.
@MainActor
final class StartupMaintenanceTests {
    private let container: ModelContainer
    private let defaultsSuiteName: String
    private let defaults: UserDefaults

    private var context: ModelContext {
        container.mainContext
    }

    init() throws {
        let suiteName = "LiftlyTests-\(UUID().uuidString)"
        defaultsSuiteName = suiteName
        defaults = UserDefaults(suiteName: suiteName)!
        container = try TestStore.makeInMemoryContainer()
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: defaultsSuiteName)
    }

    // MARK: Exercise library

    @Test func duplicatesMergeIntoTheOldestExercise() async throws {
        // Two copies of the library's Bench Press, as a second iCloud device can create.
        // The newer copy is used more on this device, but the oldest copy is kept.
        let original = insertedExercise("bench press ", .chest, .barbell, createdAt: Date(timeIntervalSince1970: 1_000))
        let newerCopy = insertedExercise("Bench Press", .chest, .barbell, createdAt: Date(timeIntervalSince1970: 2_000))
        insertedSet(original, reps: 5, weight: 100, isRecord: true)
        insertedSet(newerCopy, reps: 5, weight: 90, isRecord: true)
        let heaviest = insertedSet(newerCopy, reps: 5, weight: 110, isRecord: false)
        context.insert(PlannedExercise(exercise: newerCopy))
        try context.save()

        let succeeded = await ExerciseLibraryMaintenanceActor(modelContainer: container)
            .performMaintenance(defaults: defaults)

        #expect(succeeded)
        let benchPresses = try TestStore.savedModels(Exercise.self, in: container)
            .filter { ExerciseLibrary.normalizedName($0.name) == "bench press" }
        #expect(benchPresses.map(\.id) == [original.id])
        #expect(benchPresses.first?.name == "Bench Press")
        let sets = try TestStore.savedModels(LoggedSet.self, in: container)
        #expect(sets.count == 3)
        #expect(sets.allSatisfy { $0.exercise?.id == original.id })
        #expect(Set(sets.filter(\.isPersonalRecord).map(\.id)) == [heaviest.id])
        let planned = try TestStore.savedModels(PlannedExercise.self, in: container)
        #expect(planned.map(\.exercise?.id) == [original.id])
    }

    @Test func everyDeviceKeepsTheSameCopyWhateverItHasSynced() async throws {
        // Two devices hold the same two copies, but each has synced a different share of
        // their sets, so each sees a different copy as the more used one.
        let originalID = UUID()
        let copyID = UUID()
        let otherDevice = try TestStore.makeInMemoryContainer()
        for (store, busierID) in [(container, copyID), (otherDevice, originalID)] {
            let storeContext = store.mainContext
            let original = Exercise(name: "Bench Press", muscleGroup: .chest, equipment: .barbell)
            original.id = originalID
            original.createdAt = Date(timeIntervalSince1970: 1_000)
            let copy = Exercise(name: "Bench Press", muscleGroup: .chest, equipment: .barbell)
            copy.id = copyID
            copy.createdAt = Date(timeIntervalSince1970: 2_000)
            storeContext.insert(original)
            storeContext.insert(copy)
            let busier = busierID == originalID ? original : copy
            for weight in [100.0, 105, 110] {
                storeContext.insert(LoggedSet(exercise: busier, reps: 5, weight: weight))
            }
            try storeContext.save()
        }

        for store in [container, otherDevice] {
            let succeeded = await ExerciseLibraryMaintenanceActor(modelContainer: store)
                .performMaintenance(defaults: defaults)
            #expect(succeeded)
            let survivors = try TestStore.savedModels(Exercise.self, in: store)
                .filter { ExerciseLibrary.normalizedName($0.name) == "bench press" }
            #expect(survivors.map(\.id) == [originalID])
        }
    }

    @Test func missingLibraryExercisesAreRestoredAndCustomOnesKept() async throws {
        let custom = insertedExercise("Landmine Press", .shoulders, .other)
        try context.save()

        let succeeded = await ExerciseLibraryMaintenanceActor(modelContainer: container)
            .performMaintenance(defaults: defaults)

        #expect(succeeded)
        let exercises = try TestStore.savedModels(Exercise.self, in: container)
        #expect(exercises.count == ExerciseLibrary.seed.count + 1)
        #expect(exercises.contains { $0.id == custom.id && $0.name == "Landmine Press" })
        #expect(exercises.contains { $0.name == "Squat" })
        #expect(defaults.bool(forKey: "exerciseLibrarySeeded"))
    }

    @Test func invalidRepTargetsAreRepaired() async throws {
        let exercise = insertedExercise("Landmine Press", .shoulders, .other)
        let planned = PlannedExercise(exercise: exercise)
        context.insert(planned)
        planned.reps = 0
        planned.repRangeLowerBound = 0
        planned.repRangeUpperBound = -3
        planned.repTargetTypeRaw = "someday"
        try context.save()

        let succeeded = await ExerciseLibraryMaintenanceActor(modelContainer: container)
            .performMaintenance(defaults: defaults)

        #expect(succeeded)
        let repaired = try #require(try TestStore.savedModels(PlannedExercise.self, in: container).first)
        #expect(repaired.reps == 1)
        #expect(repaired.repRangeLowerBound == 1)
        #expect(repaired.repRangeUpperBound == 1)
        #expect(repaired.repTargetTypeRaw == PlannedRepTargetType.exact.rawValue)
    }

    // MARK: Personal record backfill

    @Test func backfillFlagsTheBestSetPerRepCountAndSkipsBodyweight() async throws {
        let exercise = insertedExercise("Landmine Press", .shoulders, .other)
        insertedSet(exercise, reps: 5, weight: 100, isRecord: true)
        let fiveRepBest = insertedSet(exercise, reps: 5, weight: 110, isRecord: false)
        let threeRepBest = insertedSet(exercise, reps: 3, weight: 90, isRecord: false)
        insertedSet(exercise, reps: 8, weight: 0, isRecord: true)
        try context.save()

        await PersonalRecordBackfillActor(modelContainer: container).backfillIfNeeded(defaults: defaults)

        let records = try TestStore.savedModels(LoggedSet.self, in: container).filter(\.isPersonalRecord)
        #expect(Set(records.map(\.id)) == [fiveRepBest.id, threeRepBest.id])
        #expect(defaults.bool(forKey: "prBackfillComplete"))
    }

    @Test func backfillRunsOnlyOnce() async throws {
        defaults.set(true, forKey: "prBackfillComplete")
        let exercise = insertedExercise("Landmine Press", .shoulders, .other)
        insertedSet(exercise, reps: 5, weight: 100, isRecord: false)
        try context.save()

        await PersonalRecordBackfillActor(modelContainer: container).backfillIfNeeded(defaults: defaults)

        #expect(try TestStore.savedModels(LoggedSet.self, in: container).filter(\.isPersonalRecord).isEmpty)
    }

    @Test func duplicateRecordFlagsAreRepairedEachLaunch() async throws {
        // Two devices each flagged their own offline set, and iCloud merged both.
        defaults.set(true, forKey: "prBackfillComplete")
        let exercise = insertedExercise("Landmine Press", .shoulders, .other)
        insertedSet(exercise, reps: 5, weight: 100, isRecord: true)
        let heavier = insertedSet(exercise, reps: 5, weight: 110, isRecord: true)
        // Equal weights keep the earlier set.
        let earlierTie = insertedSet(exercise, reps: 3, weight: 90, isRecord: true)
        earlierTie.completedAt = Date(timeIntervalSince1970: 1_000)
        let laterTie = insertedSet(exercise, reps: 3, weight: 90, isRecord: true)
        laterTie.completedAt = Date(timeIntervalSince1970: 2_000)
        // A rep count with a single record is left alone.
        let eightRepRecord = insertedSet(exercise, reps: 8, weight: 80, isRecord: true)
        try context.save()

        let backfill = PersonalRecordBackfillActor(modelContainer: container)
        await backfill.backfillIfNeeded(defaults: defaults)
        let changed = await backfill.repairSyncedData()

        #expect(changed == [exercise.id])
        let records = try TestStore.savedModels(LoggedSet.self, in: container).filter(\.isPersonalRecord)
        #expect(Set(records.map(\.id)) == [heavier.id, earlierTie.id, eightRepRecord.id])
    }

    @Test func remoteRepairFixesMissingAndIncorrectFlagsAndThenIsIdempotent() async throws {
        let exercise = insertedExercise("Landmine Press", .shoulders, .other)
        insertedSet(exercise, reps: 5, weight: 90, isRecord: true)
        let best = insertedSet(exercise, reps: 5, weight: 95, isRecord: false)
        let missing = insertedSet(exercise, reps: 8, weight: 80, isRecord: false)
        insertedSet(exercise, reps: 10, weight: 0, isRecord: true)
        try context.save()

        let repair = PersonalRecordBackfillActor(modelContainer: container)
        let changed = await repair.repairSyncedData()
        #expect(changed == [exercise.id])
        let records = try TestStore.savedModels(LoggedSet.self, in: container).filter(\.isPersonalRecord)
        #expect(Set(records.map(\.id)) == [best.id, missing.id])
        let second = await repair.repairSyncedData()
        #expect(second == [])

        let other = ModelContext(container)
        let imported = LoggedSet(exercise: try #require(try other.existingModel(exercise)), reps: 5, weight: 110)
        other.insert(imported)
        try other.save()
        await AppDataStore.repairAfterImport(repair)
        let updated = try TestStore.savedModels(LoggedSet.self, in: container).filter(\.isPersonalRecord)
        #expect(Set(updated.map(\.id)) == [imported.id, missing.id])
    }

    // MARK: Exercise picker

    @Test func pickerShowsOneCopyOfEachLibraryExercise() throws {
        // After a reinstall, iCloud delivers the original library beside this launch's
        // fresh seed, until the next launch merges them.
        let freshCopy = insertedExercise("Bench Press", .chest, .barbell, createdAt: Date(timeIntervalSince1970: 2_000))
        let original = insertedExercise("bench press ", .chest, .barbell, createdAt: Date(timeIntervalSince1970: 1_000))
        let squat = insertedExercise("Squat", .quads, .barbell)
        // Maintenance never merges custom exercises, so both copies stay listed.
        let custom = insertedExercise("Landmine Press", .shoulders, .other)
        let customCopy = insertedExercise("Landmine Press", .shoulders, .other)
        try context.save()

        let listed = ExerciseLibrary.pickerExercises([freshCopy, original, squat, custom, customCopy])

        #expect(listed.map(\.id) == [original.id, squat.id, custom.id, customCopy.id])
        #expect(ExerciseLibrary.isLibraryExercise(original))
        #expect(!ExerciseLibrary.isLibraryExercise(custom))
    }

    // MARK: Helpers

    private func insertedExercise(
        _ name: String,
        _ muscleGroup: MuscleGroup,
        _ equipment: Equipment,
        createdAt: Date? = nil
    ) -> Exercise {
        let exercise = Exercise(name: name, muscleGroup: muscleGroup, equipment: equipment)
        if let createdAt {
            exercise.createdAt = createdAt
        }
        context.insert(exercise)
        return exercise
    }

    @discardableResult
    private func insertedSet(_ exercise: Exercise, reps: Int, weight: Double, isRecord: Bool) -> LoggedSet {
        let set = LoggedSet(exercise: exercise, reps: reps, weight: weight)
        set.isPersonalRecord = isRecord
        context.insert(set)
        return set
    }
}

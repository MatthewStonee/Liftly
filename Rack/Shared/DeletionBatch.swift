import Foundation
import SwiftData

/// Applies the expired Undo batch inside the coordinator's single save command.
/// Only directly deleted children need sibling normalization. Parents cascade.
enum DeletionBatch {
    typealias Identity = DeletionCoordinator.Identity
    typealias FetchKind = DeletionCoordinator.FetchKind

    static func commit(
        _ batch: [Identity],
        in context: ModelContext,
        onFetch: (FetchKind) -> Void
    ) throws -> Set<UUID> {
        let programIDs = Set(batch.compactMap { if case .program(let id) = $0 { return id }; return nil })
        let workoutIDs = Set(batch.compactMap { if case .workout(let id, _) = $0 { return id }; return nil })
        let plannedIDs = Set(batch.compactMap { if case .planned(let id, _, _) = $0 { return id }; return nil })
        let setIDs = Set(batch.compactMap { if case .loggedSet(let id, _) = $0 { return id }; return nil })
        let exerciseIDs = Set(batch.compactMap { if case .exercise(let id) = $0 { return id }; return nil })

        func fetch<Model: PersistentModel>(
            _ ids: Set<UUID>, _ kind: FetchKind, matching predicate: ([UUID]) -> Predicate<Model>
        ) throws -> [Model] {
            guard !ids.isEmpty else { return [] }
            onFetch(kind)
            return try context.fetch(FetchDescriptor(predicate: predicate(Array(ids))))
        }

        let programs = try fetch(programIDs, .requestedPrograms) { ids in
            #Predicate<Program> { ids.contains($0.id) }
        }
        let workouts = try fetch(workoutIDs, .requestedWorkouts) { ids in
            #Predicate<WorkoutTemplate> { ids.contains($0.id) }
        }
        let planned = try fetch(plannedIDs, .requestedPlanned) { ids in
            #Predicate<PlannedExercise> { ids.contains($0.id) }
        }
        let loggedSets = try fetch(setIDs, .requestedLoggedSets) { ids in
            #Predicate<LoggedSet> { ids.contains($0.id) }
        }
        let exercises = try fetch(exerciseIDs, .requestedExercises) { ids in
            #Predicate<Exercise> { ids.contains($0.id) }
        }

        let deletedProgramIDs = Set(programs.map(\.id))
        let deletedWorkouts = workouts.filter { workout in
            !(workout.program.map { deletedProgramIDs.contains($0.id) } ?? false)
        }
        let deletedWorkoutIDs = Set(deletedWorkouts.map(\.id))
        let deletedPlanned = planned.filter { item in
            guard let workout = item.workoutTemplate else { return true }
            return !deletedWorkoutIDs.contains(workout.id)
                && !(workout.program.map { deletedProgramIDs.contains($0.id) } ?? false)
        }
        let affectedPrograms = Set(deletedWorkouts.compactMap { $0.program?.id })
        let affectedWorkouts = Set(deletedPlanned.compactMap { $0.workoutTemplate?.id })

        var workoutSiblings: [WorkoutTemplate] = []
        for programID in affectedPrograms where !deletedProgramIDs.contains(programID) {
            onFetch(.workoutSiblings)
            workoutSiblings += try context.fetch(FetchDescriptor<WorkoutTemplate>(
                predicate: #Predicate<WorkoutTemplate> { $0.program?.id == programID }
            ))
        }
        var plannedSiblings: [PlannedExercise] = []
        for workoutID in affectedWorkouts where !deletedWorkoutIDs.contains(workoutID) {
            onFetch(.plannedSiblings)
            plannedSiblings += try context.fetch(FetchDescriptor<PlannedExercise>(
                predicate: #Predicate<PlannedExercise> { $0.workoutTemplate?.id == workoutID }
            ))
        }

        let changedExerciseIDs = try ProgressViewModel.deleteSetsInCommand(loggedSets, context: context)
        for item in deletedPlanned { item.workoutTemplate = nil; context.delete(item) }
        for item in deletedWorkouts { item.program = nil; context.delete(item) }
        try ProgramActivation.replaceDeletedActive(programs, in: context)
        for item in programs { context.delete(item) }
        try CustomExercisesViewModel.deleteExercisesInCommand(exercises, context: context)

        for programID in affectedPrograms {
            SiblingOrder.normalize(workoutSiblings.filter {
                $0.program?.id == programID && !deletedWorkoutIDs.contains($0.id)
            })
        }
        for workoutID in affectedWorkouts {
            SiblingOrder.normalize(plannedSiblings.filter {
                $0.workoutTemplate?.id == workoutID && !plannedIDs.contains($0.id)
            })
        }
        return changedExerciseIDs
    }
}

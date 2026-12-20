import Foundation
import SwiftData

@Observable
final class CreateExerciseViewModel {
    @ObservationIgnored private let commandRunner: PersistenceCommandRunner

    init(commandRunner: PersistenceCommandRunner = PersistenceCommandRunner()) {
        self.commandRunner = commandRunner
    }

    /// Whether `name` matches another exercise's name, ignoring case and surrounding spaces.
    /// - Parameter excludedID: The exercise being edited, which may keep its own name.
    func isDuplicateName(_ name: String, among exercises: [Exercise], excluding excludedID: UUID? = nil) -> Bool {
        let normalized = ExerciseLibrary.normalizedName(name)
        guard !normalized.isEmpty else { return false }
        return exercises.contains { exercise in
            exercise.id != excludedID && ExerciseLibrary.normalizedName(exercise.name) == normalized
        }
    }

    func createExercise(
        name: String,
        muscleGroup: MuscleGroup,
        equipment: Equipment,
        context: ModelContext
    ) -> Result<Exercise, PersistenceCommandError> {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return .failure(.invalidInput) }

        return commandRunner.perform(in: context) { context in
            // The form flags a taken name before this runs; the command keeps the rule too.
            guard !isDuplicateName(trimmedName, among: try context.fetch(FetchDescriptor<Exercise>())) else {
                throw PersistenceCommandError.invalidInput
            }
            let exercise = Exercise(name: trimmedName, muscleGroup: muscleGroup, equipment: equipment)
            context.insert(exercise)
            return exercise
        }
    }

    /// Renames a custom exercise or changes its muscle group or equipment. Library
    /// exercises can't change: startup maintenance would restore them.
    func updateExercise(
        _ exercise: Exercise,
        name: String,
        muscleGroup: MuscleGroup,
        equipment: Equipment,
        context: ModelContext
    ) -> Result<Void, PersistenceCommandError> {
        guard !exercise.isDeleted else { return .failure(.unavailable) }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !ExerciseLibrary.isLibraryExercise(exercise) else {
            return .failure(.invalidInput)
        }

        return commandRunner.perform(in: context) { context in
            let exercises = try context.fetch(FetchDescriptor<Exercise>())
            guard !isDuplicateName(trimmedName, among: exercises, excluding: exercise.id) else {
                throw PersistenceCommandError.invalidInput
            }
            if exercise.name != trimmedName {
                exercise.name = trimmedName
            }
            if exercise.muscleGroup != muscleGroup {
                exercise.muscleGroup = muscleGroup
            }
            if exercise.equipment != equipment {
                exercise.equipment = equipment
            }
        }
    }
}

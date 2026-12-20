import SwiftUI
import SwiftData

struct WorkoutTemplateDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let workout: WorkoutTemplate
    var onDeleteWorkout: (() -> Void)?
    @AppStorage("plannedRepTargetDefault") private var plannedRepTargetDefault: PlannedRepTargetType = .exact
    @State private var showingExercisePicker = false
    @State private var showingRenameSheet = false
    private let viewModel = WorkoutTemplateDetailViewModel()
    @State private var persistenceAlert: PersistenceAlert?
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?

    var body: some View {
        let visibleExercises = SiblingOrder.sorted(workout.visibleExercises(hiding: deletionCoordinator))
        let canReorder = deletionCoordinator?.hasPendingExercises(in: workout) != true
            && !showingExercisePicker
            && visibleExercises.count > 1

        ScrollView {
            VStack(spacing: 12) {
                WorkoutActivityControl(workout: workout, visibleExercises: visibleExercises)

                if visibleExercises.isEmpty {
                    ProgramEmptyState(
                        icon: "dumbbell", title: "No exercises yet",
                        message: "Add exercises to define this workout."
                    )
                } else {
                    ReorderableForEach(
                        items: visibleExercises,
                        isEnabled: canReorder,
                        onCommitOrder: { orderedIDs in
                            commitExerciseOrder(orderedIDs)
                        }
                    ) { planned in
                        PlannedExerciseRow(planned: planned) {
                            deletePlannedExercise(planned)
                        }
                    }
                }

                PrimaryButton("Add Exercise", icon: "plus.circle") {
                    PerformanceSignposts.event("Add Exercise tapped")
                    showingExercisePicker = true
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .navigationTitle(workout.name)
        .navigationBarTitleDisplayMode(.large)
        .appBackground()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ProgramOptionsMenu(
                    title: "Workout Options", editTitle: "Rename", deleteTitle: "Delete Workout Day",
                    edit: { showingRenameSheet = true }, delete: deleteWorkout
                )
            }
        }
        .sheet(isPresented: $showingRenameSheet) {
            RenameWorkoutDaySheet(workout: workout).deletionUndoToast(deletionCoordinator)
        }
        .sheet(isPresented: $showingExercisePicker) {
            ExercisePickerView { exercise in
                addExercise(exercise)
            }.deletionUndoToast(deletionCoordinator)
        }
        .persistenceAlert($persistenceAlert)
    }

    /// Adds the picked exercise. The picker shows failures and stays open for another try.
    private func addExercise(_ exercise: Exercise) -> Result<Void, PersistenceCommandError> {
        viewModel.addExercise(exercise, to: workout, repTargetType: plannedRepTargetDefault, context: context)
            .map { _ in }
    }

    private func commitExerciseOrder(_ orderedIDs: [UUID]) {
        guard deletionCoordinator?.hasPendingExercises(in: workout) != true else { return }
        if case .failure(let error) = viewModel.reorderExercises(in: workout, orderedIDs: orderedIDs, context: context) {
            persistenceAlert = PersistenceAlert(title: "Couldn't Save Order", error: error)
        }
    }

    private func deletePlannedExercise(_ planned: PlannedExercise) {
        deletionCoordinator?.request(planned)
    }

    private func deleteWorkout() {
        onDeleteWorkout?()
        dismiss()
    }
}

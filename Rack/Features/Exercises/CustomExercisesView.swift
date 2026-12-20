import Combine
import SwiftData
import SwiftUI

/// Settings ▸ My Exercises: the exercises people created, to edit or delete. Library
/// exercises aren't listed, since startup maintenance restores and renames them.
struct CustomExercisesView: View {
    @Environment(\.modelContext) private var context
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?
    @Query(sort: \Exercise.name) private var exercises: [Exercise]
    @State private var viewModel = CustomExercisesViewModel()
    @State private var exerciseToEdit: Exercise?
    @State private var showingCreate = false

    var body: some View {
        let customExercises = viewModel.customExercises(exercises, hiding: deletionCoordinator)

        Group {
            if customExercises.isEmpty {
                ContentUnavailableView {
                    Label("No Custom Exercises", systemImage: "dumbbell")
                } description: {
                    Text("Exercises you create appear here. Tap + to add one.")
                }
            } else {
                List {
                    Section {
                        ForEach(customExercises) { exercise in
                            row(for: exercise)
                        }
                    } footer: {
                        Text("Tap an exercise to edit it. You can delete one once it has no logged sets and isn't in any workout.")
                    }
                    .listRowBackground(Color.white.opacity(0.06))
                }
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .appBackground()
        .navigationTitle("My Exercises")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingCreate = true
                } label: {
                    Image(systemName: "plus")
                        .fontWeight(.semibold)
                }
                .accessibilityLabel("Create Exercise")
            }
        }
        .sheet(isPresented: $showingCreate) {
            CreateExerciseView().deletionUndoToast(deletionCoordinator)
        }
        .sheet(item: $exerciseToEdit) { exercise in
            CreateExerciseView(existingExercise: exercise).deletionUndoToast(deletionCoordinator)
        }
        .onAppear { refreshUsage() }
        .onChange(of: customExercises.map(\.id)) { _, _ in refreshUsage() }
        // Saves elsewhere and iCloud imports can change what's in use.
        .onReceive(
            NotificationCenter.default.publisher(for: ModelContext.didSave)
                .merge(with: NotificationCenter.default.publisher(for: .persistentStoreRemoteChange))
                .receive(on: DispatchQueue.main)
        ) { _ in
            refreshUsage()
        }
    }

    private func row(for exercise: Exercise) -> some View {
        let usage = viewModel.usageByExerciseID[exercise.id]
        // Usage still loading counts as in use.
        let canDelete = usage?.isUnused == true
        let spokenDetails = [exercise.muscleGroup.rawValue, exercise.equipment.rawValue] + [usage?.summary].compactMap { $0 }

        return Button {
            exerciseToEdit = exercise
        } label: {
            ExerciseRow(exercise: exercise, detail: usage?.summary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(([exercise.name] + spokenDetails).joined(separator: ", "))
        .accessibilityHint("Edits this exercise")
        .accessibilityIdentifier("customExercise.row.\(exercise.name)")
        .swipeActions(edge: .trailing) {
            if canDelete {
                Button(role: .destructive) {
                    deletionCoordinator?.request(exercise)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                // Swipe actions take the app's blue tint, which would hide that this deletes.
                .tint(.red)
            }
        }
        .contextMenu {
            Button {
                exerciseToEdit = exercise
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            Button(role: .destructive) {
                deletionCoordinator?.request(exercise)
            } label: {
                Label("Delete", systemImage: "trash")
                if !canDelete {
                    Text("Has logged sets or is in a workout")
                }
            }
            .disabled(!canDelete)
        }
    }

    private func refreshUsage() {
        viewModel.refreshUsage(
            for: viewModel.customExercises(exercises, hiding: deletionCoordinator),
            context: context
        )
    }
}

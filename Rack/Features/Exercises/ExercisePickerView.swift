import SwiftUI
import SwiftData

struct ExercisePickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?

    /// Adds the chosen exercise. The picker closes on success and stays open on failure.
    let onSelect: (Exercise) -> Result<Void, PersistenceCommandError>

    @State private var searchText = ""
    @State private var debouncedSearchText = ""
    @State private var selectedMuscle: MuscleGroup? = nil
    @State private var showingCreate = false
    @State private var selectionAlert: PersistenceAlert?
    @State private var showingSelectionAlert = false
    @State private var didSelect = false

    init(onSelect: @escaping (Exercise) -> Result<Void, PersistenceCommandError>) {
        self.onSelect = onSelect
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                muscleFilter
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)

                ExercisePickerResultsView(
                    selectedMuscle: selectedMuscle,
                    searchText: debouncedSearchText,
                    hasActiveFilter: selectedMuscle != nil || !debouncedSearchText.isEmpty,
                    onSelect: select
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .appBackground()
            .onAppear {
                PerformanceSignposts.event("Exercise picker appeared")
            }
            .navigationTitle("Choose Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search exercises")
            .task(id: searchText) {
                // Each keystroke cancels the previous wait, so the query only changes
                // once typing pauses.
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                debouncedSearchText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(.secondary)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingCreate = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .symbolRenderingMode(.hierarchical)
                    }
                    .accessibilityLabel("Create Exercise")
                }
            }
            .sheet(isPresented: $showingCreate) {
                CreateExerciseView().deletionUndoToast(deletionCoordinator)
            }
            .persistenceAlert(isPresented: $showingSelectionAlert, alert: selectionAlert)
        }
    }

    private func select(_ exercise: Exercise) {
        // Ignore extra taps while the picker closes after adding an exercise.
        guard !didSelect else { return }

        switch onSelect(exercise) {
        case .success:
            didSelect = true
            dismiss()
        case .failure(let error):
            selectionAlert = PersistenceAlert(title: "Couldn't Add Exercise", error: error)
            showingSelectionAlert = true
        }
    }


    private var muscleFilter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "All", isSelected: selectedMuscle == nil) {
                    selectedMuscle = nil
                }
                ForEach(MuscleGroup.allCases, id: \.self) { muscle in
                    FilterChip(title: muscle.rawValue, isSelected: selectedMuscle == muscle) {
                        selectedMuscle = selectedMuscle == muscle ? nil : muscle
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }

}

private struct ExercisePickerResultsView: View {
    @Query(sort: \Exercise.name) private var exercises: [Exercise]
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?

    let hasActiveFilter: Bool
    let onSelect: (Exercise) -> Void

    init(
        selectedMuscle: MuscleGroup?,
        searchText: String,
        hasActiveFilter: Bool,
        onSelect: @escaping (Exercise) -> Void
    ) {
        self.hasActiveFilter = hasActiveFilter
        self.onSelect = onSelect

        if let selectedMuscle, !searchText.isEmpty {
            _exercises = Query(
                filter: #Predicate<Exercise> { exercise in
                    exercise.muscleGroup == selectedMuscle &&
                    exercise.name.localizedStandardContains(searchText)
                },
                sort: \Exercise.name
            )
        } else if let selectedMuscle {
            _exercises = Query(
                filter: #Predicate<Exercise> { exercise in
                    exercise.muscleGroup == selectedMuscle
                },
                sort: \Exercise.name
            )
        } else if !searchText.isEmpty {
            _exercises = Query(
                filter: #Predicate<Exercise> { exercise in
                    exercise.name.localizedStandardContains(searchText)
                },
                sort: \Exercise.name
            )
        } else {
            _exercises = Query(sort: \Exercise.name)
        }
    }

    var body: some View {
        // One row per library exercise, even before startup maintenance merges iCloud copies,
        // and none waiting out its Undo window.
        let listedExercises = ExerciseLibrary.pickerExercises(exercises)
            .filter { deletionCoordinator?.isPending($0) != true }
        if listedExercises.isEmpty {
            emptyState
        } else {
            List {
                ForEach(listedExercises) { exercise in
                    Button {
                        onSelect(exercise)
                    } label: {
                        ExerciseRow(exercise: exercise)
                    }
                    .accessibilityLabel("\(exercise.name), \(exercise.muscleGroup.rawValue), \(exercise.equipment.rawValue)")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 48))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(hasActiveFilter ? "No results" : "No exercises yet")
                .font(.headline)
            Text(hasActiveFilter ? "Try a different search or filter" : "Tap + to add your first exercise")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxHeight: .infinity)
    }
}

struct ExerciseRow: View {
    let exercise: Exercise
    /// A line under the muscle group and equipment, such as how much the exercise is used.
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 2)
                .fill(exercise.muscleGroup.color)
                .frame(width: 4, height: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text(exercise.name)
                    .font(.subheadline.bold())
                HStack(spacing: 4) {
                    Text(exercise.muscleGroup.rawValue)
                    Text("·")
                    Text(exercise.equipment.rawValue)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()
        }
        .padding(.vertical, 6)
    }
}

struct FilterChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.bold())
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                .background(
                    isSelected ? Color.blue : Color.white.opacity(0.08),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? .white : .secondary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Creates a custom exercise, or edits one passed as `existingExercise`. Library exercises
/// can't be edited, so Settings ▸ My Exercises offers only custom ones.
struct CreateExerciseView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Exercise.name) private var exercises: [Exercise]

    let existingExercise: Exercise?

    private let viewModel = CreateExerciseViewModel()
    @State private var name: String
    @State private var muscleGroup: MuscleGroup
    @State private var equipment: Equipment
    @State private var saveAlert: PersistenceAlert?
    @State private var showingSaveAlert = false
    @State private var didSave = false

    init(existingExercise: Exercise? = nil) {
        self.existingExercise = existingExercise
        _name = State(initialValue: existingExercise?.name ?? "")
        _muscleGroup = State(initialValue: existingExercise?.muscleGroup ?? .chest)
        _equipment = State(initialValue: existingExercise?.equipment ?? .barbell)
    }

    private var isEditing: Bool { existingExercise != nil }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isDuplicateName: Bool {
        // After a save, the list already holds this name while the sheet animates away.
        !didSave && viewModel.isDuplicateName(trimmedName, among: exercises, excluding: existingExercise?.id)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && !isDuplicateName
    }

    private var hasChanges: Bool {
        name != (existingExercise?.name ?? "")
            || muscleGroup != (existingExercise?.muscleGroup ?? .chest)
            || equipment != (existingExercise?.equipment ?? .barbell)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Exercise Name") {
                    TextField("e.g. Bench Press", text: $name)
                        // Exercise names such as "Zercher Squat" aren't dictionary words.
                        .autocorrectionDisabled()
                    if isDuplicateName {
                        Text("An exercise with this name already exists.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .listRowBackground(Color.white.opacity(0.06))

                Section("Muscle Group") {
                    Picker("Muscle Group", selection: $muscleGroup) {
                        ForEach(MuscleGroup.allCases, id: \.self) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.menu)
                }
                .listRowBackground(Color.white.opacity(0.06))

                Section("Equipment") {
                    Picker("Equipment", selection: $equipment) {
                        ForEach(Equipment.allCases, id: \.self) { e in
                            Text(e.rawValue).tag(e)
                        }
                    }
                    .pickerStyle(.menu)
                }
                .listRowBackground(Color.white.opacity(0.06))
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .navigationTitle(isEditing ? "Edit Exercise" : "New Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(.secondary)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(isEditing ? "Save" : "Add") { save() }
                        .fontWeight(.bold)
                        .disabled(!canSave)
                }
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .persistenceAlert(isPresented: $showingSaveAlert, alert: saveAlert)
    }

    private func save() {
        // Ignore extra taps while the sheet closes after a successful save.
        guard !didSave, canSave else { return }

        let result: Result<Void, PersistenceCommandError>
        if let existingExercise {
            result = viewModel.updateExercise(
                existingExercise, name: name, muscleGroup: muscleGroup, equipment: equipment, context: context
            )
        } else {
            result = viewModel.createExercise(
                name: name, muscleGroup: muscleGroup, equipment: equipment, context: context
            ).map { _ in }
        }

        switch result {
        case .success:
            didSave = true
            dismiss()
        case .failure(let error):
            saveAlert = PersistenceAlert(
                title: isEditing ? "Couldn't Save Exercise" : "Couldn't Create Exercise",
                error: error
            )
            showingSaveAlert = true
        }
    }
}

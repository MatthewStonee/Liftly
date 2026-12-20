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

struct PlannedExerciseRow: View {
    let planned: PlannedExercise
    let onDelete: () -> Void
    @State private var showingEdit = false
    @AppStorage("weightUnit") private var weightUnit: WeightUnit = .lbs
    @Environment(\.locale) private var locale
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    if let muscle = planned.exercise?.muscleGroup {
                        Text(muscle.rawValue.uppercased())
                            .font(.caption2.bold())
                            .tracking(1)
                            .foregroundStyle(muscle.color.opacity(0.8))
                    }
                    Text(planned.exercise?.name ?? "Exercise")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .tracking(-0.3)
                    if let equip = planned.exercise?.equipment {
                        Text(equip.rawValue)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                ProgramOptionsMenu(
                    title: "Exercise Options", editTitle: "Edit", deleteTitle: "Delete", isInline: true,
                    edit: { showingEdit = true }, delete: onDelete
                )
            }

            HStack(spacing: 8) {
                SetRepsBadge(value: "\(planned.sets)", label: planned.sets == 1 ? "set" : "sets")
                SetRepsBadge(value: planned.formattedRepTarget, label: "target")
                if let weight = planned.targetWeight {
                    SetRepsBadge(value: weight.formattedWeight(unit: weightUnit), label: weightUnit.symbol)
                }
            }
            // One element that reads the plan in words, instead of "135, lbs".
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(planned.spokenPrescription(unit: weightUnit))
        }
        .padding(16)
        .glassBackground()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(planned.exercise?.name ?? "Exercise")
        .accessibilityIdentifier("exercise.row.\(planned.exercise?.name ?? "Exercise")")
        .sheet(isPresented: $showingEdit) {
            EditPlannedExerciseView(
                planned: planned,
                weightInput: WeightInput(unit: weightUnit, locale: locale)
            ).deletionUndoToast(deletionCoordinator)
        }
    }
}

struct RenameWorkoutDaySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let workout: WorkoutTemplate
    private let viewModel = WorkoutTemplateDetailViewModel()
    @State private var name: String
    @State private var submission = FormSubmission()
    @FocusState private var isFocused: Bool

    init(workout: WorkoutTemplate) {
        self.workout = workout
        _name = State(initialValue: workout.name)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Workout Day Name")
                        .font(.subheadline.bold())
                        .foregroundStyle(.secondary)
                    TextField("Name", text: $name)
                        .font(.title3)
                        .padding(14)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(.white.opacity(0.1), lineWidth: 0.5)
                        )
                        .autocorrectionDisabled()
                        .focused($isFocused)
                        .submitLabel(.done)
                        .onSubmit {
                            if canSave { save() }
                        }
                }
                Spacer()
                PrimaryButton("Save") { save() }
                    .disabled(!canSave)
            }
            .padding(20)
            .appBackground()
            .navigationTitle("Rename Workout Day")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(.secondary)
                }
            }
            .onAppear {
                isFocused = true
            }
        }
        .interactiveDismissDisabled(name != workout.name)
        .persistenceAlert($submission.alert)
    }

    private func save() {
        submission.submit("Couldn't Rename Workout Day", dismiss: dismiss) {
            viewModel.renameWorkout(workout, to: name, context: context)
        }
    }
}

struct EditPlannedExerciseView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let planned: PlannedExercise

    private let viewModel = WorkoutTemplateDetailViewModel()
    @State private var sets: Int
    @State private var repTargetType: PlannedRepTargetType
    @State private var exactReps: Int
    @State private var rangeLowerBound: Int
    @State private var rangeUpperBound: Int
    @State private var weightDraft: WeightDraft
    @State private var submission = FormSubmission()
    @FocusState private var isWeightFieldFocused: Bool

    /// Captures the display unit and locale when the sheet opens. An untouched target
    /// weight saves the original stored value.
    init(planned: PlannedExercise, weightInput: WeightInput) {
        self.planned = planned
        _sets = State(initialValue: planned.sets)
        _repTargetType = State(initialValue: planned.repTargetType)
        _exactReps = State(initialValue: planned.exactRepTarget)
        let repRange = planned.repRange
        _rangeLowerBound = State(initialValue: repRange.lowerBound)
        _rangeUpperBound = State(initialValue: repRange.upperBound)
        _weightDraft = State(initialValue: WeightDraft(input: weightInput, pounds: planned.targetWeight))
    }

    private var resolvedTargetWeight: Result<Double?, WeightInputError> {
        weightDraft.resolvedPounds(whenBlank: .noWeight)
    }

    private var weightMessage: String? {
        weightDraft.validationMessage(whenBlank: .noWeight)
    }

    private var hasChanges: Bool {
        let repRange = planned.repRange
        return sets != planned.sets
            || repTargetType != planned.repTargetType
            || exactReps != planned.exactRepTarget
            || rangeLowerBound != repRange.lowerBound
            || rangeUpperBound != repRange.upperBound
            || weightDraft.hasChanges
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Text(planned.exercise?.name ?? "Exercise")
                        .font(.title2.bold())
                        .frame(maxWidth: .infinity, alignment: .leading)

                    GlassCard {
                        VStack(spacing: 16) {
                            Stepper("Sets: \(sets)", value: $sets, in: 1...20)
                            Divider().background(.white.opacity(0.1))
                            Picker("Rep Target", selection: $repTargetType) {
                                ForEach(PlannedRepTargetType.allCases, id: \.self) { type in
                                    Text(type.title).tag(type)
                                }
                            }
                            .pickerStyle(.segmented)

                            repTargetEditor
                        }
                    }

                    WeightField(draft: $weightDraft, blank: .noWeight, focus: $isWeightFieldFocused,
                                identifier: "plannedExercise.weight")
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom) {
                PinnedActionBar(isFieldFocused: $isWeightFieldFocused) {
                    PrimaryButton("Save") { save() }
                        .disabled(weightMessage != nil)
                }
            }
            .appBackground()
            .navigationTitle("Edit Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundStyle(.secondary)
                }
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .persistenceAlert($submission.alert)
    }

    @ViewBuilder
    private var repTargetEditor: some View {
        switch repTargetType {
        case .exact:
            Stepper("Reps: \(exactReps)", value: $exactReps, in: 1...100)
        case .range:
            VStack(spacing: 16) {
                Stepper("Lower Reps: \(rangeLowerBound)", value: $rangeLowerBound, in: 1...rangeUpperBound)
                Divider().background(.white.opacity(0.1))
                Stepper("Upper Reps: \(rangeUpperBound)", value: $rangeUpperBound, in: rangeLowerBound...max(100, rangeLowerBound))
            }
        case .failure:
            VStack(alignment: .leading, spacing: 8) {
                Text("Target")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
                Text("This exercise will be programmed to failure.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func save() {
        guard case .success(let targetWeight) = resolvedTargetWeight else { return }

        submission.submit("Couldn't Save Exercise", dismiss: dismiss) {
            viewModel.updatePlannedExercise(
                planned, sets: sets, repTargetType: repTargetType, exactReps: exactReps,
                rangeLowerBound: rangeLowerBound, rangeUpperBound: rangeUpperBound,
                targetWeight: targetWeight, context: context
            )
        }
    }
}

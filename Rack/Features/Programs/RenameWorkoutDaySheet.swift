import SwiftUI
import SwiftData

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

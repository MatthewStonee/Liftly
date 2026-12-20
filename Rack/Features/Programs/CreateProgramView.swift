import SwiftUI
import SwiftData

struct CreateProgramView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    let existingProgram: Program?

    private let viewModel = ProgramsViewModel()
    @State private var name: String
    @State private var description: String
    @State private var submission = FormSubmission()

    init(existingProgram: Program? = nil) {
        self.existingProgram = existingProgram
        _name = State(initialValue: existingProgram?.name ?? "")
        _description = State(initialValue: existingProgram?.programDescription ?? "")
    }

    private var isEditing: Bool { existingProgram != nil }

    private var hasChanges: Bool {
        name != (existingProgram?.name ?? "") || description != (existingProgram?.programDescription ?? "")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Program Name")
                        .font(.subheadline.bold())
                        .foregroundStyle(.secondary)
                    TextField("e.g. 5-Day PPL Split", text: $name)
                        .font(.body)
                        .padding(14)
                        .glassEffect(.regular, in: .rect(cornerRadius: 14))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Description")
                        .font(.subheadline.bold())
                        .foregroundStyle(.secondary)
                    TextField("Optional notes about this program", text: $description, axis: .vertical)
                        .font(.body)
                        .lineLimit(3...5)
                        .padding(14)
                        .glassEffect(.regular, in: .rect(cornerRadius: 14))
                }

                Spacer()

                PrimaryButton(isEditing ? "Save Changes" : "Create Program", icon: isEditing ? "checkmark" : "plus") {
                    save()
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .appBackground()
            .navigationTitle(isEditing ? "Edit Program" : "New Program")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(.secondary)
                }
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .persistenceAlert($submission.alert)
    }

    private func save() {
        submission.submit(isEditing ? "Couldn't Save Program" : "Couldn't Create Program", dismiss: dismiss) {
            if let existingProgram {
                return viewModel.updateProgram(existingProgram, name: name, description: description, context: context)
            }
            return viewModel.createProgram(name: name, description: description, context: context).map { _ in }
        }
    }
}

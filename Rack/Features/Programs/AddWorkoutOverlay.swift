import SwiftUI

struct AddWorkoutOverlay: View {
    let onCancel: () -> Void
    let onSubmit: (String) -> Void

    @State private var name = ""
    @FocusState private var isNameFocused: Bool

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .onTapGesture {
                    cancel()
                }
                .accessibilityHidden(true)

            VStack(spacing: 16) {
                Text("Add Workout Day")
                    .font(.headline)
                    .foregroundStyle(.white)

                TextField("e.g. Push Day, Day 1", text: $name)
                    .focused($isNameFocused)
                    .submitLabel(.done)
                    .onSubmit { submit() }
                    .padding(14)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                HStack(spacing: 12) {
                    GlassButton("Cancel", role: .cancel) {
                        cancel()
                    }

                    PrimaryButton("Add") {
                        submit()
                    }
                    .disabled(trimmedName.isEmpty)
                }
            }
            .padding(24)
            .glassBackground(cornerRadius: 20)
            .padding(.horizontal, 32)
            .onAppear { isNameFocused = true }
        }
        // Keeps VoiceOver inside the overlay, like a system alert, and lets the
        // two-finger scrub gesture cancel it.
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { cancel() }
    }

    private func cancel() {
        isNameFocused = false
        onCancel()
    }

    private func submit() {
        guard !trimmedName.isEmpty else { return }
        isNameFocused = false
        onSubmit(trimmedName)
    }
}

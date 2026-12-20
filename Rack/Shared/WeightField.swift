import SwiftUI

/// Keeps the form's focus binding so the pinned action bar can hide the number pad.
struct WeightField: View {
    @Binding var draft: WeightDraft
    let blank: WeightDraft.BlankValue
    let focus: FocusState<Bool>.Binding
    let identifier: String

    var body: some View {
        let isTarget = blank == .noWeight
        let message = draft.validationMessage(whenBlank: blank)
        let unit = draft.input.unit
        VStack(alignment: .leading, spacing: 8) {
            Text(isTarget ? "Target Weight (\(unit.symbol))" : "Weight (\(unit.symbol))")
                .font(.subheadline.bold())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(isTarget ? "Optional" : "0", text: $draft.text)
                .accessibilityLabel(isTarget ? "Target weight in \(unit.spokenName)" : "Weight in \(unit.spokenName)")
                .accessibilityIdentifier(identifier)
                .keyboardType(.decimalPad)
                .focused(focus)
                .font(isTarget ? .body : .title2.bold())
                .multilineTextAlignment(isTarget ? .leading : .center)
                .padding(isTarget ? 14 : 16)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                .overlay {
                    if message != nil || !isTarget {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(
                                message == nil ? Color.white.opacity(0.1) : Color.red.opacity(0.7),
                                lineWidth: message == nil ? 0.5 : 1
                            )
                    }
                }
            if let message { WeightValidationMessage(message) }
        }
    }
}

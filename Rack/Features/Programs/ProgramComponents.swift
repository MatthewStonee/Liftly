import SwiftUI

struct ProgramCountBadges: View {
    let counts: ProgramCounts

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                StatBadge(value: "\(counts.days)", label: counts.days == 1 ? "Day" : "Days", style: .hero)
                StatBadge(value: "\(counts.exercises)", label: counts.exercises == 1 ? "Exercise" : "Exercises", style: .hero)
            }
        }
    }
}

struct ProgramEmptyState: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        GlassCard {
            VStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 40))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.bold())
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

struct ProgramOptionsMenu: View {
    let title: String
    let editTitle: String
    let deleteTitle: String
    var isInline = false
    let edit: () -> Void
    let delete: () -> Void

    var body: some View {
        Menu {
            Button(action: edit) { Label(editTitle, systemImage: "pencil") }
            Button(role: .destructive, action: delete) { Label(deleteTitle, systemImage: "trash") }
        } label: {
            if isInline {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
            } else {
                Image(systemName: "ellipsis.circle").fontWeight(.semibold)
            }
        }
        .accessibilityLabel(title)
    }
}

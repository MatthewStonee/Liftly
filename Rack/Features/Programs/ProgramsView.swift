import SwiftUI
import SwiftData

/// Screens pushed onto the Programs tab's navigation stack.
///
/// Like `ProgressRoute`, every push is value-based and resolved by the stack root's
/// `navigationDestination(for:)`. Destinations declared inside pushed screens can lock
/// `NavigationStack` into an update loop on iOS 27.
enum ProgramsRoute: Hashable {
    case program(Program)
    case workout(WorkoutTemplate)
}

struct ProgramsView: View {
    var workoutLink: UUID? = nil
    var onWorkoutLinkHandled: () -> Void = {}
    @Environment(\.modelContext) private var context
    @Query(sort: \Program.createdAt, order: .reverse) private var programs: [Program]
    private let viewModel = ProgramsViewModel()
    @State private var showingCreateProgram = false
    @State private var showingSettings = false
    @State private var path: [ProgramsRoute] = []
    @State private var persistenceAlert: PersistenceAlert?
    @State private var showingPersistenceAlert = false
    @State private var showingUnavailableWorkout = false
    @Environment(DeletionCoordinator.self) private var deletionCoordinator: DeletionCoordinator?

    var body: some View {
        let visiblePrograms = programs.filter { deletionCoordinator?.isPending($0) != true }

        let sections = ProgramListSections(programs: visiblePrograms)
        NavigationStack(path: $path) {
            Group {
                if visiblePrograms.isEmpty {
                    emptyState
                } else {
                    programList(sections)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .appBackground()
            .navigationTitle("Programs")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: ProgramsRoute.self) { route in
                switch route {
                case .program(let program):
                    ProgramDetailView(program: program, isActive: sections.active?.id == program.id, onDeleteProgram: {
                        deletionCoordinator?.request(program)
                    })
                case .workout(let workout):
                    WorkoutTemplateDetailView(workout: workout, onDeleteWorkout: {
                        deletionCoordinator?.request(workout)
                    })
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .fontWeight(.semibold)
                    }
                    .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingCreateProgram = true
                    } label: {
                        Image(systemName: "plus")
                            .fontWeight(.semibold)
                    }
                    .accessibilityLabel("Create Program")
                }
            }
        }
        .sheet(isPresented: $showingCreateProgram) {
            CreateProgramView().deletionUndoToast(deletionCoordinator)
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView().deletionUndoToast(deletionCoordinator)
        }
        .persistenceAlert(isPresented: $showingPersistenceAlert, alert: persistenceAlert)
        .onChange(of: workoutLink, initial: true) { _, id in
            guard let id else { return }
            defer { onWorkoutLinkHandled() }
            do {
                var descriptor = FetchDescriptor<WorkoutTemplate>(predicate: #Predicate { $0.id == id })
                descriptor.fetchLimit = 1
                guard let workout = try context.fetch(descriptor).first,
                      deletionCoordinator?.isPending(workout) != true else {
                    showingUnavailableWorkout = true
                    return
                }
                showingSettings = false
                showingCreateProgram = false
                if let program = workout.program {
                    path = [.program(program), .workout(workout)]
                } else { path = [.workout(workout)] }
            } catch { showingUnavailableWorkout = true }
        }
        .alert("Workout Unavailable", isPresented: $showingUnavailableWorkout) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This workout day couldn't be opened. Choose a day from Programs.")
        }
    }

    private func activate(_ program: Program) {
        if case .failure(let error) = viewModel.setActive(program, context: context) {
            persistenceAlert = PersistenceAlert(title: "Couldn't Set Active Program", error: error)
            showingPersistenceAlert = true
        }
    }

    private func programList(_ sections: ProgramListSections) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text("Select your path to performance")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)

                if let active = sections.active {
                    activeProgramHero(active)
                }

                if !sections.others.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        if sections.active != nil {
                            Text("Other Programs")
                                .font(.title3.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 20)
                        }

                        GlassEffectContainer(spacing: 10) {
                            LazyVStack(spacing: 10) {
                                ForEach(sections.others) { program in
                                    let counts = ProgramCounts(program, hiding: deletionCoordinator)
                                    NavigationLink(value: ProgramsRoute.program(program)) {
                                        ProgramRow(program: program, counts: counts) {
                                            activate(program)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(program.name), \(counts.spokenSummary)")
                                    .accessibilityIdentifier("program.row.\(program.name)")
                                    .padding(.horizontal, 16)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
    }

    @ViewBuilder
    private func activeProgramHero(_ program: Program) -> some View {
        let counts = ProgramCounts(program, hiding: deletionCoordinator)

        NavigationLink(value: ProgramsRoute.program(program)) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color(red: 0.08, green: 0.10, blue: 0.22))
                    .overlay(
                        LinearGradient(
                            colors: [.blue.opacity(0.18), .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                    )
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "dumbbell.fill")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [.white.opacity(0.24), .blue.opacity(0.16)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .shadow(color: .blue.opacity(0.18), radius: 10, x: 0, y: 0)
                            .shadow(color: .white.opacity(0.08), radius: 2, x: 0, y: 0)
                            .padding(.top, 22)
                            .padding(.trailing, 22)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }

                VStack(alignment: .leading, spacing: 14) {
                    Text("CURRENTLY ACTIVE")
                        .font(.caption2.bold())
                        .tracking(1.5)
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.blue.opacity(0.18), in: Capsule())
                        .overlay(Capsule().strokeBorder(.blue.opacity(0.35), lineWidth: 0.5))

                    Text(program.name)
                        .font(.largeTitle.weight(.black))
                        .foregroundStyle(.white)
                        .tracking(-0.5)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    GlassEffectContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            StatBadge(
                                value: "\(counts.days)",
                                label: counts.days == 1 ? "Day" : "Days",
                                style: .hero
                            )
                            StatBadge(
                                value: "\(counts.exercises)",
                                label: counts.exercises == 1 ? "Exercise" : "Exercises",
                                style: .hero
                            )
                        }
                    }
                }
                .padding(24)
            }
            .frame(maxWidth: .infinity, minHeight: 200)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(program.name), active program, \(counts.spokenSummary)")
        .accessibilityIdentifier("program.row.\(program.name)")
        .padding(.horizontal, 16)
    }

    private var emptyState: some View {
        VStack(spacing: 28) {
            Image(systemName: "list.bullet.clipboard")
                .font(.system(size: 72))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.blue)
                .accessibilityHidden(true)

            VStack(spacing: 10) {
                Text("Build Your First Program")
                    .font(.title2.bold())
                Text("Programs organize your workouts into a weekly structure.\nStart with one and add workout days as you go.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 20) {
                benefitHint(icon: "calendar", text: "Structure\nyour week")
                benefitHint(icon: "checkmark.circle", text: "Track\nevery set")
                benefitHint(icon: "chart.line.uptrend.xyaxis", text: "See your\nprogress")
            }

            PrimaryButton("Get Started", icon: "plus.circle") {
                showingCreateProgram = true
            }
            .padding(.horizontal, 20)
        }
        .padding(32)
    }

    private func benefitHint(icon: String, text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(.blue.opacity(0.6))
                .accessibilityHidden(true)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}

struct ProgramRow: View {
    let program: Program
    let counts: ProgramCounts
    let onSetActive: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(program.name)
                    .font(.headline.bold())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                Text("\(counts.daysText)  ·  \(counts.exercisesText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .tracking(0.5)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(16)
        .glassBackground()
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                onSetActive()
            } label: {
                Label("Set as Active", systemImage: "checkmark.circle")
            }
        }
    }
}

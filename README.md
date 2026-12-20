# Liftly

A personal iOS fitness and workout programming app built with SwiftUI. Liftly helps you build structured training programs, log sets and reps, and track your progress over time.

## Features

- **Program Builder** — Create programs made up of workout days, and give each exercise planned sets, an exact, ranged, or to-failure rep target, and an optional target weight. Your first program becomes active automatically. When you delete the active program, the newest remaining program becomes active unless you choose another during Undo.
- **Progress Tracking** — See your active program’s exercises first, followed by other exercises with saved history. Weekly volume includes all exercises over the last seven days. Filter charts by time range, check personal records by rep count, or page through an exercise’s full history.
- **Quick Log** — Log a set from any exercise in Progress without starting a workout session. Quick Log skips sets waiting for deletion.
- **Exercise Library** — Browse the built-in library by muscle group or search it, and create custom exercises while adding one to a workout. Settings ▸ My Exercises edits custom exercises and deletes ones that aren't used.
- **Undo** — Deleting a program, day, exercise, or set can be undone for a few seconds; leaving the app saves the deletion.
- **iCloud Sync** — Data syncs through CloudKit, and stays on the device if iCloud is unavailable.

## Tech Stack

- **SwiftUI** — All UI, dark mode only, with Liquid Glass surfaces
- **SwiftData** — Persistence with CloudKit sync and a local-only fallback; no third-party dependencies
- **Swift Charts** — Progress visualizations
- **MVVM** — ViewModels own the business logic; views stay presentational

## Requirements

- iOS 27.0+ (iPhone, portrait only)
- Xcode 27+

## Project Structure

```
Rack/
├── Features/
│   ├── Exercises/      # Exercise picker, and creating and managing custom exercises
│   ├── Programs/       # Program list, program detail, workout days
│   ├── Progress/       # Progress list, exercise detail, history, set sheets
│   ├── Settings/       # Units and default rep target
│   └── Startup/        # Store opening, recovery, and the app root
├── Models/             # SwiftData models and the exercise library seed
└── Shared/             # Persistence commands, deletion undo, shared UI
RackTests/              # Unit tests (Swift Testing)
RackUITests/            # UI integration tests (XCTest)
```

## Getting Started

1. Clone the repo
2. Open `Rack.xcodeproj` in Xcode
3. Select the `Rack` scheme and an iPhone simulator
4. Build and run (`Cmd+R`)

Run both test targets with **Product ▸ Test** (Cmd+U) on the iPhone 18 Pro (iOS 27) simulator. [CI](.github/workflows/ci.yml) runs all unit tests and ten UI scenarios on every pull request and push to main. Related changes also run the extended UI checks. See [test groups and fixtures](RackUITests/README.md) for local runs, larger text, and performance measurements.

No dependencies to install — the project uses only Apple frameworks.

## Releasing

Before releasing, run **Actions ▸ CI ▸ Run workflow** on the release branch with **Run only the two large-store benchmarks** unchecked. Check that all four test groups pass.

Before the first TestFlight or App Store build, and again after any model change:

1. **Initialize the CloudKit schema.** Sign in to iCloud on a simulator or device, then run a Debug build with the launch argument `-LiftlyInitializeCloudKitSchema`. It creates every record type and field in the `iCloud.com.matthewstone.liftly` Development environment, including fields the app hasn't saved yet. It uses a temporary store, so your data isn't touched.
2. **Deploy the schema to Production.** In the CloudKit Console, choose Deploy Schema Changes. Production builds can't create fields, so a field missing there makes every record that sets it fail to sync.
3. **Match the platforms.** Liftly is iPhone-only. In App Store Connect, keep Mac and Apple Vision Pro availability off, as the build settings do.
4. **Run the physical-iPhone checks** in [Documentation/WorkoutLiveActivity.md](Documentation/WorkoutLiveActivity.md).

#!/bin/bash
# One Xcode test filter per line. New tests join the regular suite automatically.
set -eu
ui=RackUITests/LiftlyUITests
extended=(
    testNineAndTenExerciseOverviewsWithoutPaging
    testLiveActivityPagesOnNotificationCenter
    testOverviewLiveActivitySwitchAndEmptyDay
    testWorkoutLinksColdLaunchAndMissingDay
)
large_text=testLiveActivityLargerTextSingleColumn

case "${1:-}" in
    core)       printf -- "-skip-testing:$ui/%s\n" "${extended[@]}" "$large_text" ;;
    extended)   printf -- "-only-testing:$ui/%s\n" "${extended[@]}" ;;
    large-text) printf -- "-only-testing:$ui/%s\n" "$large_text" ;;
    benchmarks) echo "-only-testing:LiftlyUnitTests/LargeStoreBenchmarkTests" ;;
    *) echo "Usage: $0 {core|extended|large-text|benchmarks}" >&2; exit 2 ;;
esac

import Foundation
import SwiftData
import Testing
@testable import Rack

@MainActor
struct ExerciseProgressChartTests {
    @Test func chartUsesSelectedUnitForEveryMarkAndInvalidatesEquality() {
        let point = ExerciseProgressChartPoint(date: .now, weight: 100)
        #expect(point.displayWeight(unit: .lbs) == 100)
        #expect(abs(point.displayWeight(unit: .kg) - 45.3592) < 0.0001)
        #expect(ExerciseProgressChartCard(chartPoints: [point], weightUnit: .lbs)
            != ExerciseProgressChartCard(chartPoints: [point], weightUnit: .kg))
    }

    @Test func chartFitsItsAxesToTheData() {
        // A climb from 185 to 205 fills most of the chart instead of its top tenth.
        let domain = ExerciseProgressChartCard.yDomain(for: [185, 195, 205])
        #expect(domain.lowerBound > 0 && domain.lowerBound < 185)
        #expect(domain.upperBound > 205)
        #expect((205 - 185) / (domain.upperBound - domain.lowerBound) > 0.6)
        // Flat and near-zero series keep some height and never dip below zero.
        let flat = ExerciseProgressChartCard.yDomain(for: [100, 100])
        #expect(flat.lowerBound < 100 && flat.upperBound > 100)
        #expect(ExerciseProgressChartCard.yDomain(for: [0, 2]).lowerBound == 0)

        let start = Date(timeIntervalSince1970: 1_750_000_000)
        func axis(spanningDays days: Double) -> ExerciseProgressChartCard.DateAxis {
            ExerciseProgressChartCard.dateAxis(for: [start, start.addingTimeInterval(days * 86_400)])
        }
        #expect(axis(spanningDays: 30).component == .weekOfYear)
        #expect(axis(spanningDays: 30).count == 2)
        #expect(axis(spanningDays: 90).component == .month)
        #expect(axis(spanningDays: 90).count == 1)
        #expect(axis(spanningDays: 365).count == 3)
        #expect(axis(spanningDays: 1_000).component == .year)
    }
}
